//! Offline high-ISO 5D Mark IV Adobe Color probe, after the RGB16 Look.
const std = @import("std");
const window = @import("canon_color_window.zig");
const phase = @import("canon_color_phase.zig");
const scene = @import("import_scene.zig");
const quantize = @import("warp_probe.zig").quantize;
const Pixel = [3]u16;
const Lab = [3]f64;
const Table = [65536]f64;
const strip = 64;

const Frame = struct {
    width: usize,
    height: usize,
    rotated: bool,
    perturbed: bool,
    table: *const Table,

    // The CFA phase and the sampling grid are both in sensor coordinates.
    fn index(f: Frame, x: usize, y: usize) usize {
        return if (f.rotated) (f.width - 1 - x) * f.height + y else y * f.width + x;
    }

    fn read(f: Frame, input: anytype, x: usize, y: usize) Lab {
        const p = input[f.index(x, y)];
        return scene.toLab(.{ f.table[p[0]], f.table[p[1]], f.table[p[2]] });
    }

    fn blackLevel(f: Frame, allocator: std.mem.Allocator, input: anytype) !f64 {
        // Odd spacing samples all four phases. Limit the shift on flat fields.
        const nx = (f.width + 8) / 17;
        const ny = (f.height + 8) / 17;
        if (nx * ny < 2) return 0;
        const samples = try allocator.alloc(f64, nx * ny);
        defer allocator.free(samples);
        for (0..ny) |y| {
            for (0..nx) |x| samples[y * nx + x] = f.read(input, 8 + 17 * x, 8 + 17 * y)[0];
        }
        std.mem.sortUnstable(f64, samples, {}, std.sort.asc(f64));
        const lower = percentile(samples, 0.005);
        return @min(3, lower, 4 * (percentile(samples, 0.01) - lower));
    }

    fn readStrip(f: Frame, input: anytype, src: []Lab, first: usize, count: usize, in_place: bool) void {
        const stride = f.width + 12;
        for (0..count + 12) |y| {
            const sy = reflect(first + y, f.height);
            const row = src[y * stride ..][0..stride];
            if (in_place and sy < first) {
                // The previous strip still holds the original six Lab rows.
                // A short final strip can reflect back into them at both ends.
                const previous = strip + 6 - (first - sy);
                @memcpy(row, src[previous * stride ..][0..stride]);
            } else {
                for (row, 0..) |*p, x| p.* = f.read(input, reflect(x, f.width), sy);
            }
        }
    }

    fn run(f: Frame, allocator: std.mem.Allocator, input: anytype, output: anytype) !void {
        const black = try f.blackLevel(allocator, input);
        const in_place = input.ptr == output.ptr;
        // Six reflected pixels leave a two-pixel halo after the 9x9 surround.
        // Read both derivatives from that same unmodified correction.
        const stride = f.width + 12;
        const pitch = f.width + 4;
        const src = try allocator.alloc(Lab, stride * (strip + 12));
        defer allocator.free(src);
        const stats = try allocator.alloc(window.Stats, pitch * (strip + 4));
        defer allocator.free(stats);
        const corrected = try allocator.alloc(Lab, stats.len);
        defer allocator.free(corrected);
        var first: usize = 0;
        while (first < f.height) : (first += strip) {
            const count = @min(strip, f.height - first);
            f.readStrip(input, src, first, count, in_place);
            const band = stats[0 .. pitch * (count + 4)];
            try window.measure(allocator, src[0 .. stride * (count + 12)], stride, band, f.perturbed);
            for (0..count + 4) |y| {
                for (0..pitch) |x| {
                    const i = y * pitch + x;
                    const j = (y + 4) * stride + x + 4;
                    const delta = phase.predict(src, stride, j, y & 1, x & 1, band[i].mean);
                    for (0..3) |c| corrected[i][c] = src[j][c] + band[i].amount * delta[c] / (1 + sq(delta[c] / 16));
                }
            }
            for (0..count) |y| {
                for (0..f.width) |x| {
                    const i = (y + 2) * pitch + x + 2;
                    const dst = f.index(x, first + y);
                    const result = adjust(corrected, i, pitch, band[i], black, f.perturbed);
                    const original = input[dst][0..3].*;
                    output[dst][0..3].* = encode(result, original);
                }
            }
        }
    }

    // Work from the rounded Color detail result. Each pass reads an
    // immutable neighbourhood, including rows that cross a strip boundary.
    fn refine(f: Frame, allocator: std.mem.Allocator, pixels: anytype) !void {
        const stride = f.width + 12;
        const pitch = f.width + 4;
        const src = try allocator.alloc(Lab, stride * (strip + 12));
        defer allocator.free(src);
        const field = try allocator.alloc(Lab, pitch * (strip + 4));
        defer allocator.free(field);
        var first: usize = 0;
        while (first < f.height) : (first += strip) {
            const count = @min(strip, f.height - first);
            f.readStrip(pixels, src, first, count, true);
            for (0..count + 4) |y| {
                for (0..pitch) |x| {
                    const i = (y + 4) * stride + x + 4;
                    const weight = residualWeight(src, stride, i, f.perturbed);
                    const delta = @import("canon_color_residual.zig").predict(src, stride, i, y & 1, x & 1, f.perturbed);
                    field[y * pitch + x] = .{
                        src[i][0] + weight * 0.75 * delta[0],
                        src[i][1] + weight * 0.625 * delta[1],
                        src[i][2] + weight * 0.625 * delta[2],
                    };
                }
            }
            for (0..count) |y| {
                for (0..f.width) |x| {
                    const dst = &pixels[f.index(x, first + y)];
                    const i = (y + 2) * pitch + x + 2;
                    const weight = if (f.perturbed) 1 else residualWeight(src, stride, (y + 6) * stride + x + 6, false);
                    dst[0..3].* = encode(restore(field, i, pitch, weight, f.perturbed), dst[0..3].*);
                }
            }
        }

        if (!f.perturbed) return;

        // Return each overlapping 2x2 change to its four sites. The
        // preceding row plus the last pair suffice for the rolling sum.
        const previous = try allocator.alloc(f64, f.width + 1);
        defer allocator.free(previous);
        first = 0;
        while (first < f.height) : (first += strip) {
            const count = @min(strip, f.height - first);
            f.readStrip(pixels, src, first, count, true);
            for (0..count + 1) |y| {
                var left: f64 = 0;
                for (previous, 0..) |*above, x| {
                    const i = (y + 5) * stride + x + 5;
                    const delta = cellChange(src, i, stride);
                    const pair = if (y == 0) delta else above.* + delta;
                    above.* = delta;
                    if (x > 0 and y > 0) {
                        const dst = &pixels[f.index(x - 1, first + y - 1)];
                        const result = balance(src, i, stride, (left + pair) / 4);
                        dst[0..3].* = encode(result, dst[0..3].*);
                    }
                    left = pair;
                }
            }
        }
    }
};

fn reflect(i: usize, n: usize) usize {
    if (i < 6) return 6 - i;
    const x = i - 6;
    return if (x < n) x else 2 * (n - 1) - x;
}

fn percentile(sorted: []const f64, fraction: f64) f64 {
    const position = @as(f64, @floatFromInt(sorted.len - 1)) * fraction;
    const i: usize = @intFromFloat(position);
    const t = position - @as(f64, @floatFromInt(i));
    const a = sorted[i];
    const b = sorted[i + 1];
    return if (t < 0.5) a + (b - a) * t else b - (b - a) * (1 - t);
}

fn sq(x: f64) f64 {
    return x * x;
}

fn unit(x: f64) f64 {
    return std.math.clamp(x, 0, 1);
}

fn flux(a: Lab, b: Lab, perturbed: bool) [2]f64 {
    const u = b[1] - a[1];
    const v = b[2] - a[2];
    // With the wider +1 EV filter, taper the chroma correction more
    // steeply on opposite sides of the measured weak-step threshold.
    const ratio = (sq(u) + sq(v)) / sq(0.27);
    const limit = 1 + (if (perturbed) sq(ratio) else ratio);
    return .{ u / limit, v / limit };
}

fn weakChroma(p: Lab, q: Lab) [2]f64 {
    const a = p[1] - q[1];
    const b = p[2] - q[2];
    const ratio = (sq(a) + sq(b)) / sq(0.30);
    const limit = 1 + sq(sq(ratio));
    return .{ a / limit, b / limit };
}

// Fade across isolated high-contrast steps. At zero exposure also
// preserve even-lightness colour boundaries and smooth gradients.
fn residualWeight(src: []const Lab, stride: usize, i: usize, perturbed: bool) f64 {
    const l = src[i][0];
    const step = @max(@abs(l - src[i - 1][0]), @abs(l - src[i + 1][0]), @abs(l - src[i - stride][0]), @abs(l - src[i + stride][0]));
    const limit = unit((48 - step) / 24);
    return if (perturbed) limit else limit * unit((step - 0.25) * 4);
}

fn restore(src: []const Lab, i: usize, pitch: usize, weight: f64, perturbed: bool) Lab {
    const center = src[i];
    var lab = center;
    // Suppress small colour reversals near black at zero exposure.
    // Taper the damping from L* 8 to 20, retaining strong boundaries.
    const shadow = if (perturbed) 0 else (3.0 / 64.0) * unit((20 - lab[0]) / 12);
    for ([_]usize{ i - pitch, i + pitch, i - 1, i + 1 }) |j| {
        const other = src[j];
        const v = weakChroma(center, other);
        const a = center[1] - other[1];
        const b = center[2] - other[2];
        const damp = shadow / (1 + sq((sq(a) + sq(b)) / 16));
        lab[1] += weight * (v[0] - damp * a);
        lab[2] += weight * (v[1] - damp * b);
    }
    return lab;
}

fn linearY(lightness: f64) f64 {
    if (lightness <= 8) return lightness * (3 * sq(6.0 / 29.0) / 116);
    const f = (lightness + 16) / 116;
    return f * f * f;
}

fn weakStep(d: f64) f64 {
    return d / (1 + sq(sq(d / 0.0005)));
}

fn cell(src: []const Lab, i: usize, pitch: usize) f64 {
    const a = linearY(src[i][0]) + linearY(src[i + pitch][0]);
    const b = linearY(src[i + 1][0]) + linearY(src[i + pitch + 1][0]);
    return (a + b) / 4;
}

fn cellChange(src: []const Lab, i: usize, pitch: usize) f64 {
    const y = cell(src, i, pitch);
    var change: f64 = 0;
    for ([_]usize{ i - 2 * pitch, i + 2 * pitch, i - 2, i + 2 }) |j| {
        change += weakStep(y - cell(src, j, pitch));
    }
    return change;
}

// Preserve weak linear-light steps in brighter regions while damping
// chroma fluctuations in shadows. Fade both corrections continuously.
fn balance(src: []const Lab, i: usize, pitch: usize, pooled: f64) Lab {
    var lab = src[i];
    const y = linearY(lab[0]);
    var light: f64 = 0;
    var colour: [2]f64 = @splat(0);
    for ([_]usize{ i - pitch, i + pitch, i - 1, i + 1 }) |j| {
        const other = src[j];
        const diff = y - linearY(other[0]);
        light += weakStep(diff);
        const a = lab[1] - other[1];
        const b = lab[2] - other[2];
        const limit = 1 + sq((sq(a) + sq(b)) / 16);
        const weak = weakChroma(lab, other);
        colour[0] += weak[0] / 2 - a / (16 * limit);
        colour[1] += weak[1] / 2 - b / (16 * limit);
    }
    if (y > 1.0 / 32.0) {
        const fine = unit(y * 32 - 1) * light / 16;
        const coarse = unit(y * 16 - 1) * pooled / 4;
        lab[0] = 116 * std.math.cbrt(y + fine + coarse) - 16;
    }
    const weight = unit((36 - lab[0]) / 20);
    lab[1] += weight * colour[0];
    lab[2] += weight * colour[1];
    return lab;
}

fn adjust(src: []const Lab, i: usize, pitch: usize, stats: window.Stats, black: f64, perturbed: bool) Lab {
    var lab = src[i];
    const amount = stats.amount;
    inline for (.{ pitch, 1 }) |step| {
        const prev = flux(src[i - step], src[i], perturbed);
        const next = flux(src[i], src[i + step], perturbed);
        for (0..2) |c| lab[c + 1] -= amount * 0.625 * (next[c] - prev[c]);
    }
    const l = lab[0];
    const s = stats.mean[0];
    const mid = 0.375 * @exp(-sq((l - 64) / 14));
    const toe = 0.5 * black * (l / 16) * @exp(-sq((l - 16) / 16)) +
        0.06 * black * (s / 10) * @exp(-sq((s - 8) / 9));
    const shoulder = 0.025 * sq(unit((s - 90) / 8));
    lab[0] += amount * (mid - toe - shoulder);
    const gain = 0.04 * (1 + black / 3);
    const ramp = unit((s - 3) / 10) * unit((64 - s) / 40);
    for (1..3) |c| lab[c] += amount * ramp * (stats.mean[c] * gain);
    return lab;
}

fn encode(lab: Lab, original: Pixel) Pixel {
    var rgb: Pixel = undefined;
    for (scene.fromLab(lab), original, &rgb) |v, old, *code| {
        if (old == 0 or old == 65535) return original;
        code.* = quantize(std.math.pow(f64, unit(v), 256.0 / 461.0) * 65535);
        if (code.* == 0 or code.* == 65535) return original;
    }
    return rgb;
}

fn process(allocator: std.mem.Allocator, input: anytype, output: anytype, width: usize, height: usize, orientation: u16, perturbed: bool, iso: u16) !void {
    if (orientation != 1 and orientation != 8) return error.InvalidOrientation;
    if (width < 7 or height < 7 or width > 6720 or height > 6720) return error.InvalidDimensions;
    const table = try allocator.create(Table);
    defer allocator.destroy(table);
    for (table, 0..) |*v, i| v.* = std.math.pow(f64, @as(f64, @floatFromInt(i)) / 65535, 461.0 / 256.0);
    const rotated = orientation == 8;
    const f: Frame = .{
        .width = if (rotated) height else width,
        .height = if (rotated) width else height,
        .rotated = rotated,
        .perturbed = perturbed,
        .table = table,
    };
    try f.run(allocator, input[0 .. width * height], output[0 .. width * height]);
    if (iso >= 6400 and iso <= 8000) try f.refine(allocator, output[0 .. width * height]);
}

/// Apply the same correction to upright ProPhoto RGBA16, leaving alpha intact.
pub fn finish(allocator: std.mem.Allocator, pixels: [][4]u16, width: usize, orientation: u16, perturbed: bool, iso: u16) !void {
    if (width == 0 or pixels.len % width != 0) return error.InvalidDimensions;
    try process(allocator, pixels.ptr, pixels.ptr, width, pixels.len / width, orientation, perturbed, iso);
}

// Disjoint, contiguous ProPhoto RGB16 buffers in upright order.
pub export fn sg_canon_color_detail(input: [*]const Pixel, output: [*]Pixel, width: usize, height: usize, orientation: u16, iso: u16) c_int {
    process(std.heap.page_allocator, input, output, width, height, orientation, false, iso) catch |err| return if (err == error.OutOfMemory) 2 else 1;
    return 0;
}

test "5D IV Color protects the whole pixel at either endpoint" {
    const a = Pixel{ 23000, 34000, 45000 };
    try std.testing.expectEqual(a, encode(.{ 50, -200, 0 }, a));
    try std.testing.expectEqual(a, encode(.{ 50, 0, -200 }, a));
    const b = Pixel{ 1, 65535, 3 };
    try std.testing.expectEqual(b, encode(.{ 50, 0, 0 }, b));
}

test "5D IV Color in-place RGBA matches disjoint RGB across strips and a one-row tail" {
    const w = 17;
    const h = 2 * strip + 1;
    var input: [w * h]Pixel = undefined;
    for (&input, 0..) |*p, i| {
        for (p, 0..) |*v, c| v.* = @intCast(14000 + i * (i + 37 * c + 1) % 5500);
    }
    input[63 * w + 5][1] = 0;
    input[64 * w + 6][2] = 65535;
    var expected: [input.len]Pixel = undefined;
    var pixels: [input.len][4]u16 = undefined;
    for ([_]u16{ 1, 8 }) |orientation| {
        for ([_]u16{ 4000, 6400, 8000 }) |iso| {
            const width: usize = if (orientation == 8) h else w;
            for (&pixels, input, 0..) |*p, rgb, i| p.* = .{ rgb[0], rgb[1], rgb[2], @intCast(i) };
            try std.testing.expectEqual(@as(c_int, 0), sg_canon_color_detail(&input, &expected, width, input.len / width, orientation, iso));
            try std.testing.expect(!std.mem.eql(Pixel, &input, &expected));
            try finish(std.testing.allocator, &pixels, width, orientation, false, iso);
            for (pixels, expected, 0..) |p, rgb, i| {
                try std.testing.expectEqual(rgb, p[0..3].*);
                try std.testing.expectEqual(@as(u16, @intCast(i)), p[3]);
            }
        }
    }
}

test "5D IV Color at one stop restores weaker chroma steps and limits stronger ones" {
    const origin: Lab = .{ 40, 0, 0 };
    const small: Lab = .{ 40, 0.135, 0 };
    const large: Lab = .{ 40, 0, 0.54 };
    try std.testing.expect(flux(origin, small, true)[0] > flux(origin, small, false)[0]);
    try std.testing.expect(flux(origin, large, true)[1] < flux(origin, large, false)[1]);
    try std.testing.expectEqual([2]f64{ 0, 0 }, flux(origin, .{ 60, 0, 0 }, true));
}

test "5D IV high ISO balance preserves non-neutral fields through the Lab toe" {
    for ([_]f64{ 0, 4, 8, 16, 50, 95 }) |l| {
        const flat: [9]Lab = @splat(.{ l, -12, 7 });
        const result = balance(&flat, 4, 3, 0);
        for (result, flat[4]) |v, expected| try std.testing.expectApproxEqAbs(expected, v, 1e-12);
    }
}

test "5D IV Color residual matches independent RGB16 across strip seams and one reflected row" {
    const w = 18;
    const h = 129;
    var input: [w * h]Pixel = undefined;
    for (&input, 0..) |*p, i| {
        for (p, 0..) |*v, c| v.* = @intCast(9000 + i * (i + 19 * c + 1) % 14000);
    }
    input[3][0] = 0;
    input[64 * w + 5][2] = 65535;
    input[22] = .{ 63000, 46000, 58700 };
    input[35] = .{ input[34][0] + 3, input[34][1] + 4, input[34][2] + 2 };
    const table = try std.testing.allocator.create(Table);
    defer std.testing.allocator.destroy(table);
    for (table, 0..) |*v, i| v.* = std.math.pow(f64, @as(f64, @floatFromInt(i)) / 65535, 461.0 / 256.0);
    const ids = [_]usize{ 0, 3, 17, 22, 34, 35, 1151, 1152, 1157, 1158, 2303, 2304, 2321 };
    const expected = [_]Pixel{
        .{ 9357, 9364, 10727 },
        .{ 0, 9069, 9126 },
        .{ 9212, 9669, 9806 },
        .{ 63000, 46000, 58700 },
        .{ 10239, 10954, 11456 },
        .{ 10133, 10717, 11273 },
        .{ 18821, 12551, 20302 },
        .{ 22380, 18540, 8625 },
        .{ 18806, 12789, 65535 },
        .{ 22638, 17373, 12083 },
        .{ 10744, 12392, 12423 },
        .{ 14111, 15817, 18687 },
        .{ 15907, 10903, 6992 },
    };
    var rgba: [w * h][4]u16 = undefined;
    for ([_]bool{ false, true }) |rotated| {
        const frame: Frame = .{ .width = w, .height = h, .rotated = rotated, .perturbed = true, .table = table };
        for (input, 0..) |pixel, i| {
            rgba[frame.index(i % w, i / w)] = .{ pixel[0], pixel[1], pixel[2], @intCast(i) };
        }
        try frame.refine(std.testing.allocator, &rgba);
        for (ids, expected) |i, value| {
            const q = rgba[frame.index(i % w, i / w)];
            try std.testing.expectEqual(value, q[0..3].*);
        }
        for (input, 0..) |pixel, i| {
            const q = rgba[frame.index(i % w, i / w)];
            try std.testing.expectEqual(@as(u16, @intCast(i)), q[3]);
            for (pixel, q[0..3]) |v, code| {
                try std.testing.expectEqual(v == 0, code == 0);
                try std.testing.expectEqual(v == 65535, code == 65535);
            }
        }
    }
}

test "a weak two-pixel colour detail step stays local and does not depend on chroma" {
    const y = 0.25;
    const step: f64 = 0.0005;
    const low = 116 * std.math.cbrt(@as(f64, y)) - 16;
    const high = 116 * std.math.cbrt(@as(f64, y + step)) - 16;
    var src: [36]Lab = @splat(.{ low, -2, 5 });
    for ([_]usize{ 14, 15, 20, 21 }) |i| src[i] = .{ high, 21, -4 };
    try std.testing.expectApproxEqAbs(2 * step, cellChange(&src, 14, 6), 1e-13);
    const still = balance(&src, 14, 6, 0);
    const moved = balance(&src, 14, 6, step);
    try std.testing.expectApproxEqAbs(step / 4, linearY(moved[0]) - linearY(still[0]), 1e-13);
    try std.testing.expectEqual(still[1..3].*, moved[1..3].*);
}
