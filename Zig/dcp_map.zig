// DNG 1.7.1, pp. 63–65 and 103. SDR HueSatMap and LookTable use the
// same lookup in linear ProPhoto RGB. Table dimensions are validated on load.
const std = @import("std");
const dcp = @import("dcp.zig");

fn unit(x: f64) f64 {
    return @min(1, @max(0, x));
}

pub fn encode(v: f64) f64 {
    return if (v <= 0.0031308) 12.92 * v else 1.055 * std.math.pow(f64, v, 1.0 / 2.4) - 0.055;
}

pub fn decode(v: f64) f64 {
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
}

const Axis = struct {
    lo: usize,
    hi: usize,
    t: f64,

    fn index(x: f64, count: usize, comptime circular: bool) Axis {
        const position = x * @as(f64, @floatFromInt(if (circular) count else count - 1));
        const lo = @min(@as(usize, @intFromFloat(position)), count - 1);
        const hi = if (lo + 1 < count) lo + 1 else if (circular) 0 else lo;
        return .{ .lo = lo, .hi = hi, .t = position - @as(f64, @floatFromInt(lo)) };
    }
};

fn mix(a: [3]f64, b: [3]f64, t: f64) [3]f64 {
    var out: [3]f64 = undefined;
    inline for (0..3) |i| out[i] = a[i] + t * (b[i] - a[i]);
    return out;
}

const Lookup = struct {
    h: Axis,
    s: Axis,
    v: Axis,

    fn slice(self: Lookup, table: anytype, v: usize) [3]f64 {
        const h = self.h;
        const s = self.s;
        const left = table.saturationPair(h.lo, s.lo, v);
        const right = table.saturationPair(h.hi, s.lo, v);
        const a = mix(left[0], left[1], s.t);
        const b = mix(right[0], right[1], s.t);
        return mix(a, b, h.t);
    }

    fn sample(self: Lookup, table: anytype) [3]f64 {
        const a = self.slice(table, self.v.lo);
        if (self.v.lo == self.v.hi) return a;
        return mix(a, self.slice(table, self.v.hi), self.v.t);
    }
};

pub const PhoneLook = [16][36][8][3]f32;

/// Compose the controlled iPhone SDR Looks on the camera grid once per render.
/// Both inputs are parsed linear tables. The result borrows storage.
pub fn composePhoneLook(camera: dcp.Table, enhanced: dcp.Table, storage: *PhoneLook) ?dcp.Table {
    if (camera.srgb or camera.hues != 36 or camera.sats != 8 or camera.vals != 16 or
        enhanced.srgb or enhanced.hues != 36 or enhanced.sats != 16 or enhanced.vals != 16) return null;

    for (storage, 0..) |*plane, v| {
        for (plane, 0..) |*row, h| {
            for (1..row.len) |s| {
                const shift, const scale, const gain = camera.at(h, s, v);
                // Unit camera value gains leave each enhanced value plane intact.
                if (gain != 1 or scale < 0) return null;
                const hue = @mod(@as(f64, @floatFromInt(10 * h)) + shift, 360);
                const sat = unit(@as(f64, @floatFromInt(s)) / 7 * scale);
                const lookup = Lookup{
                    .h = Axis.index(hue / 360, enhanced.hues, true),
                    .s = Axis.index(sat, enhanced.sats, false),
                    .v = .{ .lo = v, .hi = v, .t = 0 },
                };
                const dh, const ds, const dv = lookup.sample(enhanced);
                if (scale * ds > std.math.floatMax(f32)) return null;
                row[s] = .{ @floatCast(shift + dh), @floatCast(scale * ds), @floatCast(dv) };
            }
            // Extend the first chromatic knot to grey, except at black
            // where the enhanced Look supplies its own hue and saturation.
            if (v == 0) {
                const dh, const ds, _ = enhanced.at(h, 0, 0);
                row[0] = .{ @floatCast(dh), @floatCast(ds), 1 };
            } else {
                row[0] = .{ row[1][0], row[1][1], 1 };
            }
        }
    }
    var result = camera;
    result.bytes = std.mem.asBytes(storage);
    result.endian = @import("builtin").cpu.arch.endian();
    return result;
}

fn hueSector(r: f64, g: f64, b: f64, peak: f64, chroma: f64) f64 {
    const sector = if (peak == r) (g - b) / chroma else if (peak == g) 2 + (b - r) / chroma else 4 + (r - g) / chroma;
    return if (sector < 0) sector + 6 else sector;
}

pub fn grayByHue(rgb: [3]f64, weights: *const [72]f64) f64 {
    const r, const g, const b = rgb;
    const peak = @max(r, g, b);
    const low = @min(r, g, b);
    const chroma = peak - low;
    if (chroma == 0) return low;
    const h = Axis.index(hueSector(r, g, b, peak, chroma) / 6, weights.len, true);
    const w = weights[h.lo] + (weights[h.hi] - weights[h.lo]) * h.t;
    return low + chroma * w;
}

// Fit to a synthetic 72-hue Lightroom sweep. Interpolate the position
// between the minimum and maximum channel before either tone curve.
pub fn chartGray(rgb: [3]f64) f64 {
    const low = @min(rgb[0], rgb[1], rgb[2]);
    const span = @max(rgb[0], rgb[1], rgb[2]) - low;
    if (span == 0) return low;
    const r = (rgb[0] - low) / span;
    const g = (rgb[1] - low) / span;
    const b = (rgb[2] - low) / span;

    // One normalised channel is zero and another is one. Only the
    // middle channel has a nonzero curvature term. Each hue sector
    // is monotone and all six boundary values lie in (0,1).
    const base = 12 + 25 * r + 87 * g - b * (7 * r + 27 * g);
    const red = r * (1 - r) * (11 - 34 * r + 8 * (b - g));
    const green = g * (1 - g) * (14 * g - 13 + 15 * (r - b));
    const blue = b * (1 - b) * (16 + 10 * (g - r));
    return low + span * ((base + red + green + blue) / 128);
}

test "Monochrome chart projection preserves greys and hue sector boundaries" {
    try std.testing.expectEqual(0.25, chartGray(@splat(0.25)));
    const colors = [_][3]f64{ .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 1 }, .{ 0, 0, 1 }, .{ 1, 0, 1 } };
    for (colors, [_]f64{ 37, 124, 99, 72, 12, 30 }) |rgb, factor|
        try std.testing.expectEqual(factor / 128, chartGray(rgb));
}

test "hue projection preserves neutrals, spans channel extrema and wraps red" {
    var w: [72]f64 = @splat(0);
    w[0] = 1;
    w[24] = 0.25;
    try std.testing.expectEqual(0.37, grayByHue(.{ 0.37, 0.37, 0.37 }, &w));
    try std.testing.expectEqual(0.75, grayByHue(.{ 0.75, 0.25, 0.25 }, &w));
    try std.testing.expectEqual(0.375, grayByHue(.{ 0.25, 0.75, 0.25 }, &w));
    try std.testing.expectEqual(0.125, grayByHue(.{ 0.125, 0.125, 1 }, &w));
    try std.testing.expectApproxEqAbs(0.5, grayByHue(.{ 1, 0, 1.0 / 24.0 }, &w), 1e-12);
}

pub fn apply(table: anytype, rgb: [3]f64) [3]f64 {
    return applyDual(table, table, 1, rgb);
}

pub fn applyDual(first: anytype, second: @TypeOf(first), weightFirst: f64, rgb: [3]f64) [3]f64 {
    return applyMap(first, second, weightFirst, rgb, .standard);
}

pub const LookMode = enum { standard, iphone, iphone_plus_one, zr, zr_plus_one };

pub fn applyLook(table: anytype, rgb: [3]f64, mode: LookMode) [3]f64 {
    return applyMap(table, table, 1, rgb, mode);
}

fn fade(x: f64) f64 {
    const t = unit(x);
    return t * t * (3 - 2 * t);
}

fn applyMap(first: anytype, second: @TypeOf(first), weightFirst: f64, rgb: [3]f64, mode: LookMode) [3]f64 {
    const r = unit(rgb[0]);
    const g = unit(rgb[1]);
    const b = unit(rgb[2]);
    const peak = @max(r, g, b);
    const chroma = peak - @min(r, g, b);
    // DNG requires unit value scale at zero saturation.
    if (chroma == 0) return .{ r, g, b };
    const hue = hueSector(r, g, b, peak, chroma);
    const sat = chroma / peak;
    const encoded = first.vals > 1 and first.srgb;
    const value = if (encoded) encode(peak) else peak;
    const lookup = Lookup{
        .h = Axis.index(hue / 6, first.hues, true),
        .s = Axis.index(sat, first.sats, false),
        .v = Axis.index(value, first.vals, false),
    };
    var adjustment = if (weightFirst >= 1)
        lookup.sample(first)
    else if (weightFirst <= 0)
        lookup.sample(second)
    else
        mix(lookup.sample(second), lookup.sample(first), weightFirst);

    if (mode != .standard and value > 0.01 and value < 1.0 / 15.0 and sat < 2.0 / 15.0) {
        // Near black, the hue and saturation of the first node influence
        // a wider range than the linear grid predicts. Blend its weight
        // towards the saturation measured in gamma 1.8 ProPhoto. Keep the
        // ordinary trilinear result outside the shadow intervals.
        const encoded_sat = 1 - std.math.pow(f64, 1 - sat, 1.0 / 1.8);
        const extra = @max(0, 1 - 15 * encoded_sat) - @max(0, 1 - 15 * sat);
        if (extra > 0) {
            const h = lookup.h;
            const axis = mix(first.at(h.lo, 0, 0), first.at(h.hi, 0, 0), h.t);
            const adjacent = mix(first.at(h.lo, 1, 0), first.at(h.hi, 1, 0), h.t);
            // Attenuate both corrections near black. The Adobe Color
            // axis switches from -180 to +170 degrees between 180 and
            // 190. Fade the extra rotation across that steep transition.
            var weight = (11.0 / 16.0) * fade((value - 0.01) / 0.015) * (1 - 15 * value) * extra;
            // The ZR controls lose weak colour edges close to black and
            // grey. Ramp up over one saturation cell and half a value cell.
            const zr = mode == .zr or mode == .zr_plus_one;
            if (zr) weight *= @min(1, 15 * sat) * @min(1, 30 * value);
            // At +1 EV a given value comes from half the sensor signal.
            // Delay the correction so lifted near-black colours stay stable.
            if (mode == .zr_plus_one) weight *= fade((value - 0.025) / 0.025);
            const delta = @abs(hue * 60 - 185);
            var distance = @min(delta, 360 - delta) / 12.5;
            if (mode == .iphone_plus_one) {
                // After a one-stop lift, halve the correction. Hue is less
                // reliable at low chroma. Scale the distance in units of
                // one saturation interval at the midpoint of the value cell.
                const signal = @sqrt(30 * value);
                weight *= 0.5 * @min(1, signal);
                distance *= 15 * sat * signal;
            }
            adjustment[0] += weight * fade(distance) * (axis[0] - adjacent[0]);
            const before = unit(sat * adjustment[1]);
            adjustment[1] += weight * (axis[1] - adjacent[1]);
            if (zr) {
                // Reducing saturation at fixed peak brightens these shadows.
                // Preserve the midpoint of the RGB range, V * (2 - S) / 2.
                adjustment[2] *= (2 - before) / (2 - unit(sat * adjustment[1]));
            }
        }
    }

    // Hue is in sixths of a turn, profile offsets are degrees.
    const shifted = hue + adjustment[0] / 60;
    const h = shifted - 6 * @floor(shifted / 6);
    const s = unit(sat * adjustment[1]);
    const scaled = unit(value * adjustment[2]);
    const v = if (encoded) decode(scaled) else scaled;
    return .{
        v * (1 - s * unit(2 - @abs(h - 3))),
        v * (1 - s * unit(@abs(h - 2) - 1)),
        v * (1 - s * unit(@abs(h - 4) - 1)),
    };
}

const Table = struct {
    hues: usize = 1,
    sats: usize = 2,
    vals: usize = 1,
    srgb: bool = false,
    entries: []const [3]f64,

    fn at(self: Table, h: usize, s: usize, v: usize) [3]f64 {
        return self.entries[(v * self.hues + h) * self.sats + s];
    }

    fn saturationPair(self: Table, h: usize, s: usize, v: usize) [2][3]f64 {
        return .{ self.at(h, s, v), self.at(h, @min(s + 1, self.sats - 1), v) };
    }
};

const identity = [3]f64{ 0, 1, 1 };

fn expectRGB(expected: [3]f64, actual: [3]f64) !void {
    for (expected, actual) |x, y| try std.testing.expectApproxEqAbs(x, y, 1e-12);
}

test "iPhone Color extends only the dark neutral node of the linear Look" {
    var entries: [16 * 16][3]f64 = @splat(identity);
    entries[0] = .{ 120, 0, 1 };
    const table = Table{ .sats = 16, .vals = 16, .entries = &entries };
    const pixel = [3]f64{ 0.04, 0.0368, 0.0368 };
    try expectRGB(pixel, apply(table, pixel));
    const weight = (11.0 / 16.0) * 0.4 * (1 - 15 * (1 - std.math.pow(f64, 0.92, 1.0 / 1.8)));
    const span = 0.0032 * (1 - weight);
    try expectRGB(.{ 0.04, 0.04 - span * (1 - 2 * weight), 0.04 - span }, applyLook(table, pixel, .iphone));
    // The extra hue shift vanishes at the centre of the axis wrap.
    const cyan = [3]f64{ 0.0368, 0.04 - 0.0032 / 12.0, 0.04 };
    try expectRGB(.{ 0.04 - span, 0.04 - span / 12.0, 0.04 }, applyLook(table, cyan, .iphone));
    // Just below the first saturation knot, subtract the weight that
    // ordinary interpolation already gives this node.
    const dim = [3]f64{ 0.04, 0.038, 0.039 };
    const delta = (11.0 / 16.0) * 0.4 * 15 * (std.math.pow(f64, 0.95, 1.0 / 1.8) - 0.95);
    const share = 0.1 + delta;
    const rise = 0.002 * (1 - share);
    try expectRGB(.{ 0.04, 0.04 - rise, 0.04 - rise * (0.5 + 2 * share) }, applyLook(table, dim, .iphone));
    for ([_][3]f64{ @splat(0), @splat(0.02), .{ 0.01, 0.0095, 0.0095 }, .{ 0.1, 0.095, 0.095 }, .{ 0.02, 0.04, 0.02 }, .{ 0.04, 0.035, 0.035 } }) |rgb|
        for ([_]LookMode{ .iphone, .iphone_plus_one, .zr, .zr_plus_one }) |mode| try expectRGB(apply(table, rgb), applyLook(table, rgb, mode));
}

test "iPhone Color at +1 EV limits the extra rotation in dim weak chroma" {
    var entries: [16 * 16][3]f64 = @splat(identity);
    entries[0] = .{ 120, 0, 1 };
    const table = Table{ .sats = 16, .vals = 16, .entries = &entries };
    // 195 degrees, 8% saturation and a peak of 1/40.
    const pixel = [3]f64{ 0.023, 0.0245, 0.025 };
    try expectRGB(pixel, applyLook(table, pixel, .standard));
    const signal = @sqrt(@as(f64, 0.75));
    const weight = (11.0 / 32.0) * signal * 0.625 * (1 - 15 * (1 - std.math.pow(f64, 0.92, 1.0 / 1.8)));
    const span = 0.002 * (1 - weight);
    const distance = 0.8 * 1.2 * signal;
    const rotation = 2 * weight * distance * distance * (3 - 2 * distance);
    try expectRGB(.{ 0.025 - span, 0.025 - span * (0.25 + rotation), 0.025 }, applyLook(table, pixel, .iphone_plus_one));

    // In weak chroma the fade can reach red from both sides of the wrap.
    const left = applyLook(table, .{ 0.025, 0.024925, 0.02492500000001 }, .iphone_plus_one);
    const right = applyLook(table, .{ 0.025, 0.02492500000001, 0.024925 }, .iphone_plus_one);
    try expectRGB(left, right);
}

test "identity preserves all hue sectors and neutral pixels" {
    const table = Table{ .entries = &.{ identity, identity } };
    for ([_][3]f64{
        .{ 0, 0, 0 },     .{ 1, 1, 1 },
        .{ 1, 0.4, 0.2 }, .{ 0.4, 1, 0.2 },
        .{ 0.2, 1, 0.4 }, .{ 0.2, 0.4, 1 },
        .{ 0.4, 0.2, 1 }, .{ 1, 0.2, 0.4 },
    }) |rgb| {
        try expectRGB(rgb, apply(table, rgb));
    }
    const color = Table{ .entries = &.{ .{ 45, 2, 1 }, .{ 90, 2, 0.5 } } };
    try expectRGB(.{ 0.3, 0.3, 0.3 }, apply(color, .{ 0.3, 0.3, 0.3 }));
}

test "2.5D wraps hue at red and interpolates saturation without sRGB encoding" {
    const table = Table{ .hues = 3, .srgb = true, .entries = &.{
        identity, .{ -60, 1, 0.5 },
        identity, identity,
        identity, .{ 180, 1, 0.5 },
    } };
    try expectRGB(.{ 0.5, 0, 0 }, apply(table, .{ 1, 0, 1 }));
    try expectRGB(.{ 0.5, 0, 0.5 }, apply(table, .{ 1, 0, 0 }));
    try expectRGB(.{ 0.75, 0.375, 0.5625 }, apply(table, .{ 1, 0.5, 0.5 }));
}

test "3D interpolates all eight neighbours" {
    var entries: [12][3]f64 = @splat(identity);
    entries[9] = .{ 120, 3, 1 };
    const table = Table{ .hues = 3, .vals = 2, .entries = &entries };
    // At the cell centre the one changed corner contributes 15 degrees and +0.25 saturation scale.
    try expectRGB(.{ 0.421875, 0.5, 0.1875 }, apply(table, .{ 0.5, 0.5, 0.25 }));
}

test "3D indexes and scales encoded value only" {
    var table = Table{ .vals = 2, .entries = &.{ identity, identity, identity, .{ 120, 1, 0.5 } } };
    try expectRGB(.{ 0.375, 0.375, 0 }, apply(table, .{ 0.5, 0, 0 }));
    table.srgb = true;
    // sRGB 0.5 indexes halfway. Scaling to 0.375 precedes decoding.
    const mid: f64 = 0.21404114048223255;
    try expectRGB(.{ 0.11601613423276605, 0.11601613423276605, 0 }, apply(table, .{ mid, 0, 0 }));
    const scaled = 0.16068267771848727;
    try expectRGB(.{ scaled, scaled * 0.75, scaled * 0.5 }, apply(table, .{ mid, mid / 2, mid / 2 }));
}

test "dual illuminants blend adjustments before clipping and conversion" {
    const first = Table{ .entries = &.{ identity, .{ 120, 1, 2 } } };
    const second = Table{ .entries = &.{ identity, identity } };
    try expectRGB(.{ 1, 0.5, 0 }, applyDual(first, second, 0.25, .{ 0.8, 0, 0 }));
    try expectRGB(.{ 0.8, 0, 0 }, applyDual(first, second, 0, .{ 0.8, 0, 0 }));
}

test "dual sRGB map agrees with SDK reference at the hue seam and gamut limits" {
    // RefBaselineHueSatMap, SDR, DNG SDK de700ad4 dng_reference.cpp:1508.
    // The reference blends f32 entries first and uses 4096-step gamma tables.
    // These inputs cover wraparound, interior interpolation and both rails.
    const first = Table{ .hues = 3, .vals = 2, .srgb = true, .entries = &.{
        identity, .{ -18, 1.2, 0.75 },
        identity, .{ 24, 0.9, 1.12 },
        identity, .{ 12, 0.85, 1.25 },
        identity, .{ 16, 1.12, 1.2 },
        identity, .{ 26, 0.6, 0.8 },
        identity, .{ -22, 1.25, 0.65 },
    } };
    const offset = [3]f64{ 13, 1.15, 0.88 };
    var second = first;
    second.entries = &.{
        identity, offset, identity, offset, identity, offset,
        identity, offset, identity, offset, identity, offset,
    };
    const cases = [_][2][3]f64{
        .{ .{ 0.75, 0.25, 0.375 }, .{ 0.705583513, 0.189492211, 0.254266709 } },
        .{ .{ 0.0625, 0.5, 0.25 }, .{ 0.045156620, 0.387015998, 0.264380366 } },
        .{ .{ 0, 0.375, 0.625 }, .{ 0, 0.209037870, 0.431115806 } },
        .{ .{ 1, 0, 0 }, .{ 1, 0.235416651, 0 } },
    };
    for (cases) |pair| {
        const actual = applyDual(first, second, 0.375, pair[0]);
        for (pair[1], actual) |expected, channel| try std.testing.expectApproxEqAbs(expected, channel, 1e-6);
    }
}

test "ZR weak colour correction preserves the RGB midpoint through the first shadow interval" {
    var entries: [16 * 16][3]f64 = @splat(identity);
    entries[0] = .{ 120, 0, 1 };
    const table = Table{ .sats = 16, .vals = 16, .entries = &entries };
    // At V=0.02 and S=0.03 both ramps apply. The extra weight is
    // 0.01908722 on top of the ordinary neutral-node weight of 0.385.
    try expectRGB(.{ 0.019994222187064186, 0.01992565522184778, 0.019636777812935814 }, applyLook(table, .{ 0.02, 0.0194, 0.0194 }, .zr));
    for ([_]f64{ 0.02, 0.025, 0.04, 0.05 }) |value| {
        for ([_]f64{ 0.03, 0.08 }) |sat| {
            const rgb = [3]f64{ value, value * (1 - sat), value * (1 - sat) };
            const plain = apply(table, rgb);
            const corrected = applyLook(table, rgb, .zr);
            const a: @Vector(3, f64) = plain;
            const b: @Vector(3, f64) = corrected;
            const lifted = applyLook(table, rgb, .zr_plus_one);
            if (value <= 0.025) {
                try expectRGB(plain, lifted);
            } else if (value >= 0.05) {
                try expectRGB(corrected, lifted);
            } else {
                const v: @Vector(3, f64) = lifted;
                try std.testing.expect(@reduce(.Max, v) < @reduce(.Max, a) and @reduce(.Max, v) > @reduce(.Max, b));
            }
            try std.testing.expect(@reduce(.Max, b) < @reduce(.Max, a));
            try std.testing.expectApproxEqAbs(@reduce(.Max, a) + @reduce(.Min, a), @reduce(.Max, b) + @reduce(.Min, b), 1e-12);
        }
    }
    for ([_]f64{ 0.01, 1.0 / 15.0 }) |v| {
        const rgb = [3]f64{ v, v * 0.92, v * 0.92 };
        try expectRGB(apply(table, rgb), applyLook(table, rgb, .zr));
    }
}

test "iPhone combined Look wraps hue, samples the shifted knot and preserves the neutral axis" {
    const one = [3]f32{ 0, 1, 1 };
    var base: PhoneLook = @splat(@splat(@splat(one)));
    var color: [16][36][16][3]f32 = @splat(@splat(@splat(one)));
    const camera = dcp.Table{
        .hues = 36,
        .sats = 8,
        .vals = 16,
        .srgb = false,
        .bytes = std.mem.asBytes(&base),
        .endian = @import("builtin").cpu.arch.endian(),
    };
    var enhanced = camera;
    enhanced.sats = 16;
    enhanced.bytes = std.mem.asBytes(&color);

    // 355 degrees and saturation 1/8 give the red knot at 2/15 weight 7/16.
    base[11][35][1] = .{ 5, 0.875, 1 };
    color[11][0][2] = .{ 16, 2, 0.5 };
    color[0][35][0] = .{ -9, 0.5, 1 };
    base[15][0][7] = .{ -10, 2, 1 };
    color[15][35][15] = .{ 2, 0.25, 1 };
    var storage: PhoneLook = undefined;
    const merged = composePhoneLook(camera, enhanced, &storage).?;
    try expectRGB(.{ 12, 1.2578125, 0.78125 }, merged.at(35, 1, 11));
    try expectRGB(.{ 12, 1.2578125, 1 }, merged.at(35, 0, 11));
    try expectRGB(.{ -9, 0.5, 1 }, merged.at(35, 0, 0));
    try expectRGB(.{ -8, 0.5, 1 }, merged.at(0, 7, 15));

    base[15][0][7][2] = 0.5;
    try std.testing.expect(composePhoneLook(camera, enhanced, &storage) == null);
    base[15][0][7] = .{ -10, std.math.floatMax(f32), 1 };
    color[15][35][15][1] = 2;
    try std.testing.expect(composePhoneLook(camera, enhanced, &storage) == null);
    base[15][0][7] = one;
    try std.testing.expect(composePhoneLook(camera, camera, &storage) == null);
    enhanced.srgb = true;
    try std.testing.expect(composePhoneLook(camera, enhanced, &storage) == null);
}
