//! Offline highlight experiments. Keep signed, extended ProPhoto RGB through both
//! tables or compress peaks before both. Both paths use the measured SDR tone response.
//! The optional green estimate can reduce colour casts at sensor white.
//! It cannot restore detail missing from all three channels.
const std = @import("std");
const dcp = @import("dcp.zig");
const probe = @import("profile_probe.zig");
const maps = @import("dcp_map.zig");
const curves = @import("dcp_curve.zig");
const matrix = @import("dcp_matrix.zig");
const RGB = probe.RGB;

// Like LightCraft's profile tables (5b3b1fd, crates/raw/src/profile.rs),
// allow over-range value and saturation to decrease but never amplify them.
// Normalise just the lookup coordinates, keeping hue and the table's own
// encoding. Restoring the range after lookup also handles a negative minimum.
fn mapped(a: dcp.Table, b: dcp.Table, share: f64, rgb: RGB) RGB {
    const high = @max(rgb[0], rgb[1], rgb[2]);
    if (high <= 0) return rgb;
    const low = @min(0, rgb[0], rgb[1], rgb[2]);
    if (low == 0 and high <= 1) return maps.applyDual(a, b, share, rgb);

    const peak = @min(high, 1);
    var bounded: RGB = undefined;
    for (&bounded, rgb) |*x, v| x.* = (v - low) / (high - low) * peak;
    var result = maps.applyDual(a, b, share, bounded);
    const top = @max(result[0], result[1], result[2]);
    // The negative part only affects channels below the mapped peak.
    for (&result) |*v| v.* = v.* * @max(1, high) + low * ((top - v.*) / peak);
    return result;
}

fn shoulder(knee: f64, x: f64) f64 {
    if (x <= knee) return x;
    const d = x - knee;
    return knee + d / (1 + d / (1 - knee));
}

// A compact fit to synthetic neutral patches only, measured at zero baseline.
// Vary the maximum channel gain via AsShotNeutral. A positive baseline changes
// both the input level and the available headroom. See docs/raw-profiles.md.
// Render status for a white balance outside the measured gains. It depends on
// the DCP, so renderers check it before they decode.
pub const unsupported_gain: c_int = 11;

pub const PatchShoulder = struct {
    knee: f64,
    width: f64,
    extended: bool = false,

    pub fn init(neutral: RGB, ramp: f64) !PatchShoulder {
        const peak = ramp / @min(neutral[0], neutral[1], neutral[2]);
        if (!(peak >= 1.5 and peak <= 4)) return error.UnsupportedGain;
        return atPeak(peak);
    }

    // Slider gain remains unbounded by the measured shoulder domain.
    pub fn atPeak(gain: f64) PatchShoulder {
        const peak = std.math.clamp(gain, 1.5, 4);
        const knots = [_][3]f64{
            .{ 1.5, 0.289, 1.222 },             .{ 2, 0.221, 0.959 }, .{ 2333.0 / 1024.0, 0.214, 0.874 },
            .{ 2600.0 / 1024.0, 0.210, 0.824 }, .{ 3, 0.213, 0.811 }, .{ 4, 0.213, 0.812 },
        };
        for (knots[1..], 0..) |upper, i| {
            if (peak > upper[0]) continue;
            const lower = knots[i];
            const t = (peak - lower[0]) / (upper[0] - lower[0]);
            return .{ .knee = lower[1] + t * (upper[1] - lower[1]), .width = lower[2] + t * (upper[2] - lower[2]) };
        }
        unreachable;
    }

    fn eval(self: PatchShoulder, x: f64) f64 {
        if (x <= self.knee) return x;
        // Extend the last gain knot with a rational tail tangent to the
        // patch fit. Keep the original slope and value at the join.
        const join = 1.25;
        if (self.extended and x > join) {
            const slope = @exp((self.knee - join) / self.width);
            const base = self.knee + self.width * (1 - slope);
            const rise = slope * (x - join);
            return @min(1, base + 0.256 * (1 - 1 / (1 + rise / 0.256)));
        }
        return @min(1, self.knee + self.width * (1 - @exp((self.knee - x) / self.width)));
    }
};

/// Estimate missing green near sensor white from excess white-balanced
/// red and blue. Add only the excess to preserve green detail. Fade in
/// before clipping and fade out for strongly coloured highlights.
pub fn recoverGreen(camera: RGB, neutral: RGB) RGB {
    if (camera[1] <= 0.5 or neutral[1] != 1) return camera;
    const red = camera[0] / neutral[0];
    const blue = camera[2] / neutral[2];
    const excess = (red + blue) / 2 - 1;
    if (excess <= 0) return camera;
    const strength = @min(1, (camera[1] - 0.5) * 2.5);
    const ratio = @min(red, blue) / @max(red, blue);
    const agreement = std.math.clamp((ratio - 0.5) * 6, 0, 1);
    return .{ camera[0], camera[1] + excess * strength * agreement, camera[2] };
}

pub fn unpack(src: [3]u16) RGB {
    var camera: RGB = undefined;
    for (&camera, src) |*v, sample| v.* = @as(f64, @floatFromInt(sample)) / 65535;
    return camera;
}

/// Smooth only the estimated lift. Sensor green itself keeps its full detail.
/// A one-row halo is needed at each interior strip boundary.
pub fn recoverAt(pixels: []const [3]u16, width: usize, i: usize, camera: RGB, neutral: RGB) RGB {
    if (camera[1] <= 0.25 or neutral[1] != 1) return camera;
    const red = camera[0] / neutral[0];
    const blue = camera[2] / neutral[2];
    // A saturated green surrounded by clipped whites must not inherit
    // their lift just because its two near-zero channels agree.
    const strongest = @max(camera[1], red, blue);
    if (@min(red, blue) <= 0.25 * strongest) return camera;
    const gate = std.math.clamp(@min(camera[1], @min(red, blue) / strongest) * 4 - 1, 0, 1);
    const lift = recoverGreen(camera, neutral)[1] - camera[1];
    const x = i % width;
    const neighbours = [_]usize{
        if (x > 0) i - 1 else i,
        if (x + 1 < width) i + 1 else i,
        if (i >= width) i - width else i,
        if (i + width < pixels.len) i + width else i,
    };
    var change: f64 = 0;
    for (neighbours) |j| {
        const other = unpack(pixels[j]);
        const delta = (recoverGreen(other, neutral)[1] - other[1]) - lift;
        change += delta / (1 + delta * delta);
    }
    return .{ camera[0], camera[1] + lift + gate * (3.0 / 32.0) * change, camera[2] };
}

/// A fully saturated camera patch can develop with a cast because green
/// recovery and the profile treat its three channels differently. Project
/// that cast onto the current pixel's colour direction, normalising both
/// by their peaks. Reduce only the aligned component, without changing
/// channel order, hue or the peak passed to the tone curve.
pub fn neutralizeWhite(sample: [3]u16, rgb: RGB, white: RGB) RGB {
    const low = @min(sample[0], sample[1], sample[2]);
    if (low < 32768) return rgb;

    const peak = @max(rgb[0], rgb[1], rgb[2]);
    const white_peak = @max(white[0], white[1], white[2]);
    const mean = (rgb[0] + rgb[1] + rgb[2]) / 3;
    const white_mean = (white[0] + white[1] + white[2]) / 3;
    var dot: f64 = 0;
    var norm: f64 = 0;
    for (rgb, white) |c, w| {
        const a = (c - mean) * white_peak;
        const b = (w - white_mean) * peak;
        dot += a * b;
        norm += a * a;
    }
    if (dot <= 0) return rgb;

    // Fade in over the last stop of the weakest camera channel.
    const strength = 2 * @as(f64, @floatFromInt(low)) / 65535 - 1;
    const weight = strength * @min(1, dot / norm);
    var result: RGB = undefined;
    for (&result, rgb) |*v, c| v.* = c + (peak - c) * weight;
    return result;
}

/// Use the caller's deferred LookTable and linear exposure multiplier.
pub fn develop(transform: probe.Transform, camera: RGB, ramp: f64, look: ?dcp.Table, patch: ?PatchShoulder, early_shoulder: bool) !RGB {
    const rgb = try exposed(transform, camera, ramp, look, patch, early_shoulder);
    if (early_shoulder) return rgb;
    if (patch) |curve| return curves.applyTone(rgb, curve, PatchShoulder.eval);
    return curves.applyTone(rgb, @as(f64, 0.5), shoulder);
}

/// Measured iPhone neutral and Adobe Color only. Use the same
/// curve for the two renders so the Look sees the corrected highlights.
pub const PhoneShoulder = struct {
    knee: f64,
    width: f64,
    join: f64,

    pub fn init(neutral: RGB, ramp: f64) PhoneShoulder {
        // Fit to the measured range of white-balanced gains without
        // limiting the exposure applied to the actual camera samples.
        const gain = std.math.clamp(ramp / @min(neutral[0], neutral[1], neutral[2]), 1.58, 40.38);
        const square = gain * gain;
        const fourth = square * square;
        const knee = 0.2 + gain / 640 + (5.0 / 16.0) / fourth;
        return .{
            .knee = knee,
            .width = 1 - knee + 0.5 / square + 3 / fourth,
            .join = gain / 2 / @sqrt(@sqrt(1 + fourth / 625)),
        };
    }

    fn eval(self: PhoneShoulder, x: f64) f64 {
        if (x <= self.knee) return x;
        if (x > self.join) {
            // Continue the inverse fifth power at the same slope and
            // approach white asymptotically instead of clipping.
            const u = 1 + (self.join - self.knee) / (5 * self.width);
            const fifth = u * u * u * u * u;
            const room = 1 - self.knee - self.width * (1 - 1 / fifth);
            const v = 1 + (x - self.join) / (fifth * u * 2 * room);
            return 1 - room / (v * v);
        }
        const t = 1 / (1 + (x - self.knee) / (5 * self.width));
        const square = t * t;
        return self.knee + self.width * (1 - square * square * t);
    }

    fn apply(self: PhoneShoulder, rgb: RGB) RGB {
        const lo = @min(rgb[0], rgb[1], rgb[2]);
        const hi = @max(rgb[0], rgb[1], rgb[2]);
        if (hi <= self.knee) return rgb;
        const span = hi - lo;
        var t: f64 = 0;
        for (rgb) |c| {
            if (c > lo and c < hi) t = (c - lo) / span;
        }
        // Lift the low channel along the interior secant. Limit the
        // inset in bright colours so they keep their saturation.
        const inset = (7.0 / 16.0) * @min(1, 0.5 / hi);
        const weight = inset * t * (1 - t);
        const left = weight * (1 - t);
        const right = weight * t;
        const a = self.eval(lo + left * span);
        const b = self.eval(hi - right * span);
        const slope = (b - a) / (1 - weight);
        const dark = @max(0, a - left * slope);
        // Extrapolating the bright end can overshoot white and then
        // darken as exposure increases. Use the curve directly here.
        const light = self.eval(hi);
        var result: RGB = undefined;
        for (&result, rgb) |*out, c| out.* = if (c == hi) light else dark + (light - dark) * ((c - lo) / span);
        return result;
    }

    pub fn render(self: PhoneShoulder, transform: probe.Transform, camera: RGB, ramp: f64, look: ?dcp.Table) !RGB {
        const raw = try beforeLook(transform, camera, ramp, null, false);
        return self.fromExposed(raw, look);
    }
    pub fn fromExposed(self: PhoneShoulder, raw: RGB, look: ?dcp.Table) !RGB {
        const mapped_rgb = try finishExposure(raw, look, false);
        var result = self.apply(mapped_rgb);
        // In the last stop before white, move the DCP LookTable after
        // compression. Use the uncompressed table output for the fade.
        const peak = @max(mapped_rgb[0], mapped_rgb[1], mapped_rgb[2]);
        if (peak <= 0.5) return result;
        const late = try finishExposure(self.apply(raw), look, true);
        const t = @min(1, (peak - 0.5) * 2);
        const weight = t * t * (3 - 2 * t);
        for (&result, late) |*v, other| v.* += weight * (other - v.*);
        return result;
    }
};

fn exposed(transform: probe.Transform, camera: RGB, ramp: f64, look: ?dcp.Table, patch: ?PatchShoulder, early_shoulder: bool) !RGB {
    const raw = try beforeLook(transform, camera, ramp, patch, early_shoulder);
    return finishExposure(raw, look, early_shoulder);
}

pub fn beforeLook(transform: probe.Transform, camera: RGB, ramp: f64, patch: ?PatchShoulder, early_shoulder: bool) !RGB {
    if (!(ramp > 0) or !std.math.isFinite(ramp)) return error.InvalidGain;
    var rgb = try matrix.applyForward(transform.forward, transform.neutral, camera);
    if (early_shoulder) {
        // The patch curve measures exposed peaks. Undo only the exposure
        // after compression so HueSatMap still sees pre-exposure values.
        const curve = patch orelse return error.MissingShoulder;
        for (&rgb) |*v| v.* *= ramp;
        // A negative minimum keeps falling as the peak compresses. Using
        // it as the dark endpoint can pull a positive middle channel below
        // black. Anchor at zero instead, retaining signed ratios for the DCP.
        const peak = @max(rgb[0], rgb[1], rgb[2]);
        if (peak > curve.knee and @min(rgb[0], rgb[1], rgb[2]) < 0) {
            const scale = curve.eval(peak) / peak;
            for (&rgb) |*v| v.* *= scale;
        } else {
            rgb = curves.applyTone(rgb, curve, PatchShoulder.eval);
        }
        for (&rgb) |*v| v.* /= ramp;
    }
    if (transform.map1) |a| rgb = mapped(a, transform.map2 orelse a, transform.share, rgb);
    for (&rgb) |*v| {
        v.* *= ramp;
        if (!std.math.isFinite(v.*)) return error.InvalidSample;
    }
    return rgb;
}

fn finishExposure(raw: RGB, look: ?dcp.Table, early_shoulder: bool) !RGB {
    var rgb = raw;
    if (look) |table| rgb = mapped(table, table, 1, rgb);
    for (&rgb) |*v| {
        if (!std.math.isFinite(v.*)) return error.InvalidSample;
        // HueSatMap can boost a compressed peak above one after exposure.
        // Keep this headroom through LookTable, then bound the SDR output.
        v.* = if (early_shoulder) std.math.clamp(v.*, 0, 1) else @max(0, v.*);
    }
    return rgb;
}

fn fixture(comptime sat: f32, comptime value: f32) dcp.Table {
    const entries = &[_]f32{ 0, 1, 1, 0, sat, value };
    return .{
        .hues = 1,
        .sats = 2,
        .vals = 1,
        .srgb = false,
        .bytes = std.mem.sliceAsBytes(entries),
        .endian = @import("builtin").cpu.arch.endian(),
    };
}

test "extended lookup retains signs, attenuates headroom and leaves SDR clipping intact" {
    const up = fixture(2, 2);
    const down = fixture(0.5, 0.5);
    const signed: RGB = .{ 2, 0.5, -1 };
    try std.testing.expectEqual(signed, mapped(up, up, 1, signed));
    try std.testing.expectEqual(RGB{ 1, 0.625, 0.25 }, mapped(down, down, 1, signed));
    const sdr: RGB = .{ 0.75, 0.25, 0 };
    try std.testing.expectEqual(maps.apply(up, sdr), mapped(up, up, 1, sdr));
    try std.testing.expectEqual(@as(f64, 1), mapped(up, up, 1, sdr)[0]);
    try std.testing.expectEqual(RGB{ 1.75, 0.21875, 0.21875 }, mapped(up, down, 0.25, .{ 2, 0, 0 }));
}

test "encoded value attenuation uses the last value slice before restoring linear headroom" {
    const entries = [_]f32{ 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 1, 0.5 };
    var lut = fixture(1, 1);
    lut.vals = 2;
    lut.srgb = true;
    lut.bytes = std.mem.sliceAsBytes(&entries);
    const result = mapped(lut, lut, 1, .{ 2, 1, 0 });
    // Half sRGB decodes to 0.21404114 before restoring the original 2x peak.
    try std.testing.expectApproxEqAbs(@as(f64, 0.4280822809644651), result[0], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.21404114048223255), result[1], 1e-12);
    try std.testing.expectEqual(@as(f64, 0), result[2]);
}

test "shoulder preserves shadows, hue and ordering above white" {
    const rgb = curves.applyTone(.{ 0, 0.5, 1 }, @as(f64, 0.5), shoulder);
    try std.testing.expectEqual(RGB{ 0, 0.375, 0.75 }, rgb);
    try std.testing.expectEqual(0.5, shoulder(0.5, 0.5));
    try std.testing.expectEqual(0.875, shoulder(0.5, 2));
}

test "camera white is not a sensor clipping threshold" {
    const identity = [9]f64{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    const p = dcp.Profile{ .model = "Test", .matrix1 = identity, .forward1 = identity };
    const t = try probe.Transform.init(p, "Test", 5000, .{ 1, 1, 0.5 });
    const lower = try develop(t, .{ 1, 1, 0.5 }, 1, null, null, false);
    const higher = try develop(t, .{ 1, 1, 1 }, 1, null, null, false);
    try std.testing.expectApproxEqAbs(@as(f64, 0.75), lower[2], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.875), higher[2], 1e-12);
    try std.testing.expectError(error.InvalidGain, develop(t, lower, 0, null, null, false));
}

test "map precedes linear exposure and deferred look precedes shoulder" {
    const forward = [9]f64{ 0.7977, 0.1352, 0.0313, 0.2880, 0.7119, 0.0001, 0, 0, 0.8249 };
    const p = dcp.Profile{ .model = "Test", .matrix1 = forward, .forward1 = forward, .map1 = fixture(1, 2) };
    const t = try probe.Transform.init(p, "Test", 5000, .{ 1, 1, 1 });
    // Blue at 0.75 reaches the table's SDR ceiling, then halves twice.
    const blue = try develop(t, .{ 0, 0, 0.75 }, 0.5, fixture(1, 0.5), null, false);
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), blue[2], 1e-12);
    const boosted = try develop(t, .{ 0, 0, 0.75 }, 4, fixture(1, 0.5), null, false);
    try std.testing.expectApproxEqAbs(@as(f64, 0.875), boosted[2], 1e-12);
}

test "early patch shoulder compresses exposed peaks before both tables" {
    const forward = [9]f64{ 0.7977, 0.1352, 0.0313, 0.2880, 0.7119, 0.0001, 0, 0, 0.8249 };
    const p = dcp.Profile{ .model = "Test", .matrix1 = forward, .forward1 = forward, .map1 = fixture(1, 0.5) };
    const t = try probe.Transform.init(p, "Test", 5000, .{ 1, 1, 1 });
    const curve = try PatchShoulder.init(t.neutral, 2);
    const blue: RGB = .{ 0, 0, 0.75 };
    const look = fixture(1, 0.5);
    const early = try develop(t, blue, 2, look, curve, true);
    const late = try develop(t, blue, 2, look, curve, false);
    try std.testing.expectApproxEqAbs(curve.eval(1.5) / 4, early[2], 1e-12);
    try std.testing.expectApproxEqAbs(curve.eval(0.375), late[2], 1e-12);
    try std.testing.expectError(error.MissingShoulder, develop(t, blue, 2, look, null, true));

    var boost = t;
    boost.map1 = fixture(1, 2);
    const recovered = try develop(boost, blue, 2, look, curve, true);
    try std.testing.expectApproxEqAbs(curve.eval(1.5), recovered[2], 1e-12);
    const clipped = try develop(boost, blue, 2, null, curve, true);
    try std.testing.expectEqual(1.0, clipped[2]);
}

test "patch shoulder varies with maximum channel gain and baseline" {
    const n: RGB = .{ 0.5, 1, 0.75 };
    const at_two = try PatchShoulder.init(n, 1);
    try std.testing.expectEqual(0.18, at_two.eval(0.18));
    try std.testing.expectApproxEqAbs(@as(f64, 0.7543), at_two.eval(1), 0.001);
    const at_three = try PatchShoulder.init(n, 1.5);
    try std.testing.expect(at_three.eval(1) < at_two.eval(1));
    try std.testing.expectEqual(at_three, try PatchShoulder.init(.{ 1, 1.0 / 3.0, 0.7 }, 1));
    try std.testing.expectEqual(1.0, at_three.eval(6));
    try std.testing.expectError(error.UnsupportedGain, PatchShoulder.init(.{ 1, 1, 1 }, 1));
    try std.testing.expectError(error.UnsupportedGain, PatchShoulder.init(n, 2.01));
}

test "recover green smoothly near sensor white with consistent red and blue" {
    const n: RGB = .{ 0.5, 1, 0.625 };
    const neutral: RGB = .{ 0.625, 1, 0.78125 };
    try std.testing.expectEqual(RGB{ 0.625, 1.25, 0.78125 }, recoverGreen(neutral, n));
    try std.testing.expectEqual(RGB{ 1, 1.8, 1 }, recoverGreen(.{ 1, 1, 1 }, n));
    try std.testing.expectEqual(neutral, recoverGreen(neutral, .{ 0.5, 0.875, 1 }));
    const near = 65534.0 / 65535.0;
    try std.testing.expectEqual(near + 0.25, recoverGreen(.{ 0.625, near, 0.78125 }, n)[1]);
    try std.testing.expectApproxEqAbs(@as(f64, 0.825), recoverGreen(.{ 0.625, 0.7, 0.78125 }, n)[1], 1e-12);
    for ([_]RGB{
        .{ 0.625, 0.5, 0.78125 },
        .{ 0.4, 1, 0.5 },
        .{ 1, 1, 0.01 },
        .{ 0, 1, 1 },
    }) |camera| try std.testing.expectEqual(camera, recoverGreen(camera, n));
}

test "green lift has bounded support and leaves dark and saturated neighbours alone" {
    const n: RGB = .{ 0.5, 1, 0.5 };
    const flat = [3]u16{ 32768, 65535, 32768 };
    const hot = [3]u16{ 49151, 65535, 49151 };
    var pixels = [_][3]u16{ flat, flat, hot, flat, flat, flat };
    const centre = unpack(flat);
    const base = recoverGreen(centre, n);
    const adjacent = recoverAt(&pixels, 3, 1, centre, n);
    const delta = recoverGreen(unpack(hot), n)[1] - base[1];
    try std.testing.expectApproxEqAbs(base[1] + (3.0 / 32.0) * delta / (1 + delta * delta), adjacent[1], 1e-14);
    try std.testing.expectEqual(centre[0], adjacent[0]);
    try std.testing.expectEqual(centre[2], adjacent[2]);
    // The first pixel of the next row must not pick up the preceding hot pixel.
    try std.testing.expectEqual(base, recoverAt(&pixels, 3, 3, centre, n));
    for ([_][3]u16{ .{ 20000, 9000, 20000 }, .{ 0, 65535, 0 }, .{ 1, 65535, 1 }, .{ 8191, 65535, 8191 }, .{ 1000, 65535, 49151 } }) |guard| {
        pixels[1] = guard;
        try std.testing.expectEqual(unpack(guard), recoverAt(&pixels, 3, 1, unpack(guard), n));
    }
}

test "saturated camera white removes only a matching cast" {
    const full: [3]u16 = @splat(65535);
    const cast = RGB{ 1, 0.9375, 0.875 };
    const opposite = RGB{ 0.875, 0.9375, 1 };
    const grey: RGB = @splat(0.875);
    try std.testing.expectEqual(@as(RGB, @splat(1)), neutralizeWhite(full, cast, cast));
    try std.testing.expectEqual(opposite, neutralizeWhite(full, opposite, cast));
    try std.testing.expectEqual(grey, neutralizeWhite(full, grey, cast));
    try std.testing.expectEqual(cast, neutralizeWhite(full, cast, grey));
    try std.testing.expectEqual(cast, neutralizeWhite(full, cast, .{ 0, 0, 0 }));
    try std.testing.expectEqual(cast, neutralizeWhite(full, .{ 1, 0.875, 0.75 }, cast));
}

test "white correction fades with the weakest camera channel and never raises the peak" {
    const cast = RGB{ 0.95, 0.98, 1.0 };
    for (0..3) |channel| {
        var previous = cast;
        for ([_]u16{ 0, 32767, 32768, 49151, 65534, 65535 }) |level| {
            var sample: [3]u16 = @splat(65535);
            sample[channel] = level;
            const rgb = neutralizeWhite(sample, cast, cast);
            try std.testing.expectEqual(cast[2], rgb[2]);
            try std.testing.expect(rgb[0] <= rgb[1] and rgb[1] <= rgb[2]);
            if (level < 32768) try std.testing.expectEqual(cast, rgb);
            for (rgb, previous) |value, old| try std.testing.expect(value >= old);
            previous = rgb;
        }
        try std.testing.expectEqual(@as(RGB, @splat(1)), previous);
    }
}

test "extended shoulder is tangent to the final patch and still reaches white" {
    const plain = try PatchShoulder.init(.{ 0.5, 1, 0.625 }, 2);
    var tail = plain;
    tail.extended = true;
    const join = 1.25;
    const h = 1e-6;
    try std.testing.expectEqual(plain.eval(join), tail.eval(join));
    const left = (plain.eval(join) - plain.eval(join - h)) / h;
    const right = (tail.eval(join + h) - tail.eval(join)) / h;
    try std.testing.expectApproxEqAbs(left, right, 1e-6);
    try std.testing.expectEqual(1.0, plain.eval(3.5));
    try std.testing.expect(tail.eval(3.5) < 1);
    var last: f64 = 0;
    for (0..513) |i| {
        const y = tail.eval(@as(f64, @floatFromInt(i)) / 100);
        try std.testing.expect(last <= y and y <= 1);
        last = y;
    }
    try std.testing.expectEqual(1.0, last);
}

test "iPhone moves the DCP LookTable after the shoulder across the last stop of its output" {
    const forward = [9]f64{
        0.7977791548308091, 0.13521341573664958, 0.03130310586210897,
        0.288,              0.7119,              0.0001,
        0,                  0,                   0.8251046025104602,
    };
    const p = dcp.Profile{ .model = "Test", .matrix1 = forward, .forward1 = forward };
    const transform = try probe.Transform.init(p, "Test", 5000, @splat(1));
    const gain = 4;
    const curve = PhoneShoulder.init(transform.neutral, gain);
    // The table halves saturated blue. A peak of 1.25 therefore gives
    // a fade coordinate of 0.25 and a smoothstep weight of 5/32.
    const table = fixture(1, 0.5);
    const peaks = [_]f64{ 0.75, 1, 1.25, 1.5, 2, 3 };
    const weights = [_]f64{ 0, 0, 5.0 / 32.0, 0.5, 1, 1 };
    for (peaks, weights) |peak, weight| {
        const pixel = RGB{ 0, 0, peak / gain };
        const early = curve.eval(peak / 2);
        const late = curve.eval(peak) / 2;
        const rgb = try curve.render(transform, pixel, gain, table);
        try std.testing.expectApproxEqAbs(early + weight * (late - early), rgb[2], 1e-12);
        const plain = try curve.render(transform, pixel, gain, null);
        try std.testing.expectApproxEqAbs(curve.eval(peak), plain[2], 1e-12);
    }
}

test "iPhone shoulder holds the toe and rolls equal channels towards white" {
    const curve = PhoneShoulder.init(.{ 0.75, 1, 0.875 }, 3);
    const shadow: RGB = .{ 0, 0.15, curve.knee };
    try std.testing.expectEqual(shadow, curve.apply(shadow));
    const mid = curve.apply(@splat(0.7));
    for (mid) |v| try std.testing.expectApproxEqAbs(0.564416710885008, v, 1e-14);

    const low = PhoneShoulder.init(@splat(1), 1.58);
    try std.testing.expectEqual(low, PhoneShoulder.init(@splat(1), 1));
    const high = PhoneShoulder.init(@splat(1), 40.38);
    try std.testing.expectEqual(high, PhoneShoulder.init(.{ 0.8, 1, 1 }, 36));
    for ([_]PhoneShoulder{ low, curve, high }) |fit| {
        var previous: f64 = 0;
        for (0..4097) |i| {
            const x = @as(f64, @floatFromInt(i)) / 64;
            const out = fit.apply(@splat(x));
            try std.testing.expectEqual(RGB{ out[0], out[0], out[0] }, out);
            try std.testing.expect(out[0] >= previous and out[0] <= 1);
            previous = out[0];
        }
        try std.testing.expect(previous > 0.99);
    }
}

test "iPhone shoulder preserves the middle channel fraction, ties and ordering" {
    const curve = PhoneShoulder.init(@splat(1), 4);
    for ([_]RGB{ .{ 0.4, 0.9, 2.4 }, .{ 0.3, 0.3, 0.85 }, .{ 0.4, 0.6, 0.6 } }) |input| {
        const out = curve.apply(input);
        const t = (input[1] - input[0]) / (input[2] - input[0]);
        try std.testing.expectApproxEqAbs(t, (out[1] - out[0]) / (out[2] - out[0]), 1e-14);
        try std.testing.expect(out[0] < out[2] and out[2] < 1);
        try std.testing.expectEqual(RGB{ out[2], out[0], out[1] }, curve.apply(.{ input[2], input[0], input[1] }));
        try std.testing.expectEqual(RGB{ out[1], out[0], out[2] }, curve.apply(.{ input[1], input[0], input[2] }));
    }
    const expected: RGB = .{ 0.3882120638166694, 0.5244881589824363, 0.9333164444797368 };
    const sample = curve.apply(.{ 0.4, 0.9, 2.4 });
    for (sample, expected) |v, ref| try std.testing.expectApproxEqAbs(ref, v, 1e-14);
}

test "iPhone shoulder joins the toe and highlight tail without a slope change" {
    const step = 1e-5;
    for ([_]f64{ 1.58, 4, 20, 40.38 }) |gain| {
        const fit = PhoneShoulder.init(@splat(1), gain);
        for ([_]f64{ fit.knee, fit.join }) |x| {
            // One-sided second-order differences avoid comparing the
            // curvature of adjacent segments at the join.
            const left = (3 * fit.eval(x) - 4 * fit.eval(x - step) + fit.eval(x - 2 * step)) / (2 * step);
            const right = (-3 * fit.eval(x) + 4 * fit.eval(x + step) - fit.eval(x + 2 * step)) / (2 * step);
            try std.testing.expect(left > 0);
            try std.testing.expectApproxEqAbs(left, right, 1e-6);
        }
        // A secant extrapolated at the bright end could exceed white
        // and reverse direction as the peak continued to increase.
        var last: f64 = 0;
        for (0..1025) |i| {
            const peak = 1 + @as(f64, @floatFromInt(i)) / 32;
            const out = fit.apply(.{ 0.05, peak / 2, peak });
            try std.testing.expect(out[2] >= last and out[2] < 1);
            try std.testing.expectEqual(fit.eval(peak), out[2]);
            last = out[2];
        }
    }
}
