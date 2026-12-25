//! Local contrast for controlled Adobe Monochrome exports.
const std = @import("std");
const scene = @import("import_scene.zig");
const detail = @import("mono_detail.zig");
const Pixel = [4]u16;

fn smooth(t: f32) f32 {
    const x = std.math.clamp(t, 0, 1);
    return x * x * (3 - 2 * x);
}

pub const Mode = enum { q3, q3_plus, gr3, gr3_plus, r6, r6_plus, canon5d4 };

fn r6Weight(light: f32, mode: Mode) f32 {
    // The same midtones sit closer to white at +1 EV.
    const upper = if (mode == .r6_plus) (100 - light) / 10 else (98 - light) / 32;
    return smooth((light - 12) / 18) * smooth(upper);
}

// Keep the Q3 light-side lift at both exposures. At +1 EV avoid
// deepening the dark side of the local contrast signal.
fn contrast(light: f32, signal: f32, mode: Mode) f32 {
    // Preserve weak shadow transitions on the R6. Only darken the
    // midtones when the local contrast signal is sufficiently strong.
    if (mode == .r6 or mode == .r6_plus) {
        const threshold: f32 = if (mode == .r6_plus) 20 else 10;
        const strength = if (signal > 0)
            0.03 * smooth(signal / 12)
        else
            0.06 * smooth((light - 30) / 20) * smooth((-signal - threshold) / 10);
        return light + signal * strength * r6Weight(light, mode);
    }
    // At +1 EV lift only moderate positive contrast on the Ricoh.
    // Roll off strong edges before the final near-white blend.
    if (mode == .gr3_plus) {
        if (signal <= 0) return light;
        const s = signal / 7;
        const lift = 0.02 * signal * @exp(-0.5 * s * s);
        return light + lift * smooth((light - 50) / 6) * smooth((102 - light) / 12);
    }
    // On the Ricoh, taper earlier to avoid over-brightening highlights.
    if (mode == .gr3) {
        const strength = 0.04 * smooth(@abs(signal) / 32);
        return light + signal * strength * smooth((light - 46) / 24) * smooth((80 - light) / 32);
    }
    const gain: f32 = if (signal > 0) 0.075 else if (mode == .q3_plus) 0 else 0.03;
    return light + signal * gain * smooth((light - 46) / 24) * smooth((99 - light) / 36);
}

fn luminance(l: f32) f32 {
    const f = (l + 16) / 116;
    return if (l > 8) f * f * f else l * (27.0 / 24389.0);
}

fn weight(square: f32, comptime width: f32) f32 {
    const d = 1 + square / (width * width);
    return 1 / (d * d);
}

// At 0 EV the R6 still loses contrast on narrow bright ridges. Require
// a drop on both sides along one axis. Limit the extra lift by the
// smallest step in either direction to protect weak transitions.
fn ridgeLift(light: []const f32, adjacent: [4]usize, c: f32, original: f32) f32 {
    if (original <= 56 or c <= original) return 0;
    const across = c - @max(light[adjacent[0]], light[adjacent[1]]);
    const down = c - @max(light[adjacent[2]], light[adjacent[3]]);
    const drop = @max(across, down);
    if (drop <= 8) return 0;

    var weakest: f32 = 100;
    var relief: f32 = 0;
    for (adjacent) |j| {
        weakest = @min(weakest, @abs(c - light[j]));
        relief += c - light[j];
    }
    if (weakest <= 1 or relief <= 0) return 0;
    const gain = smooth(weakest - 1) * @min(0.25 * (c - original), 0.125 * weakest);
    return gain * smooth((original - 56) / 10) * smooth(relief / 16) * smooth((drop - 8) / 8);
}

fn neighbours(i: usize, width: usize, len: usize) [4]usize {
    const x = i % width;
    return .{
        if (x == 0) i else i - 1,
        if (x + 1 == width) i else i + 1,
        if (i < width) i else i - width,
        if (i + width >= len) i else i + width,
    };
}

// The local contrast pass can amplify noise and obscure faint edges.
// Smooth small variations, but maintain the weakest differences in
// textured areas. Neither term crosses a strong luminance edge.
fn refine(light: []const f32, i: usize, width: usize, original: f32, mode: Mode) f32 {
    const c = light[i];
    const y = luminance(c);
    const adjacent = neighbours(i, width, light.len);
    var energy: f32 = 0;
    var correction: f32 = 0;
    var largest: f32 = 0;
    for (adjacent) |j| {
        const dy = luminance(light[j]) - y;
        const square = dy * dy;
        energy += square;
        largest = @max(largest, @abs(light[j] - c));
        correction += (light[j] - c) * (0.20 * weight(square, 0.00125) - 0.75 * weight(square, 0.00036));
    }
    const strength = energy / (energy + 4 * 0.0007 * 0.0007);
    if (mode == .r6 or mode == .r6_plus) {
        const base = c + 0.5 * r6Weight(original, mode) * strength * correction;
        return if (mode == .r6) base + ridgeLift(light, adjacent, c, original) else base;
    }
    const low: f32 = if (mode == .gr3_plus) 50 else 46;
    const adjusted = c + smooth((original - low) / 12) * strength * correction;
    // A bright sample next to a much darker one can sit well above
    // the surrounding shadows. Fade the whole adjustment at that edge.
    const guard: f32 = switch (mode) {
        .gr3 => 1,
        .gr3_plus => 1.5,
        else => 0.7,
    };
    const shoulder: f32 = if (mode == .gr3_plus) smooth((100 - original) / 4) else 1;
    const blend = smooth((original - low - guard * largest) / 8) * shoulder;
    return original + blend * (adjusted - original);
}

// Reject isolated hue corrections on steep edges. Read only the
// original projection in red so a neighbour never sees a partial edit.
fn r6Guide(pixels: []Pixel, light: []f32, table: []const f32, width: usize) void {
    for (pixels, light, 0..) |*p, *v, i| {
        const base = p[0];
        v.* = table[base];
        if (p[1] == base) continue;
        const adjacent = neighbours(i, width, pixels.len);
        var step: u32 = 0;
        for (adjacent) |j| {
            const other = pixels[j][0];
            step = @max(step, @max(base, other) - @min(base, other));
        }
        const gain: u32 = @min(4096, 8192 -| step);
        p[1] = base + @as(u16, @intCast(((p[1] - base) * gain + 2048) / 4096));
    }
    // The pyramid uses the original lightness. Refinement and encoding
    // use the recovered grey, including pixels skipped by encode.
    for (pixels) |*p| {
        if (p[1] != p[0]) p.* = .{ p[1], p[1], p[1], p[3] };
    }
}

test "R6 recovery preserves the contrast guide, row boundaries and alpha" {
    const table = try std.testing.allocator.alloc(f32, 65536);
    defer std.testing.allocator.free(table);
    for (table, 0..) |*v, i| v.* = @floatFromInt(i);
    var pixels: [6]Pixel = undefined;
    for (&pixels, [_]u16{ 10000, 16144, 20000, 10000, 18192, 20000 }) |*p, code| {
        p.* = .{ code, code + 500, code, 17 };
    }
    var light: [6]f32 = undefined;
    r6Guide(&pixels, &light, table, 3);
    try std.testing.expectEqual([6]f32{ 10000, 16144, 20000, 10000, 18192, 20000 }, light);
    for (pixels, [_]u16{ 10250, 16394, 20500, 10000, 18192, 20500 }) |p, code| {
        try std.testing.expectEqual(Pixel{ code, code, code, 17 }, p);
    }
}

pub fn finish(allocator: std.mem.Allocator, pixels: []Pixel, width: usize, mode: Mode) !void {
    return finishFrame(allocator, pixels, width, mode, pixels.len >= 256 * 1024);
}

fn finishFrame(allocator: std.mem.Allocator, pixels: []Pixel, width: usize, mode: Mode, parallel: bool) !void {
    const table = try allocator.alloc(f32, 65536);
    defer allocator.free(table);
    for (table, 0..) |*out, i| {
        const v = std.math.pow(f64, @as(f64, @floatFromInt(i)) / 65535, 461.0 / 256.0);
        out.* = @floatCast(scene.toLab(@splat(v))[0]);
    }
    const light = try allocator.alloc(f32, pixels.len);
    defer allocator.free(light);
    if (mode == .r6 or mode == .r6_plus) {
        r6Guide(pixels, light, table, width);
    } else {
        for (pixels, light) |p, *v| v.* = table[p[0]];
    }
    if (mode == .canon5d4) {
        try detail.canon5d4(light, width);
    } else {
        try detail.contrast(light, width);
        detail.runRows(pixels.len / width, parallel, adjust, .{ pixels, light, table, width, mode });
    }
    // Each strip reads neighbours from the finished lightness plane.
    detail.runRows(pixels.len / width, parallel, encode, .{ pixels, light, table, width, mode });
}

// Apply the camera weighting in disjoint strips. All strips must
// finish before refinement reads across their boundaries.
fn adjust(pixels: []const Pixel, light: []f32, table: []const f32, width: usize, mode: Mode, _: usize, first: usize, last: usize) void {
    const start = first * width;
    const end = last * width;
    for (pixels[start..end], light[start..end]) |p, *v| v.* = contrast(table[p[0]], v.*, mode);
}

fn encode(pixels: []Pixel, light: []const f32, table: []const f32, width: usize, mode: Mode, _: usize, first: usize, last: usize) void {
    for (pixels[first * width .. last * width], first * width..) |*p, i| {
        const original = table[p[0]];
        if (p[0] == 0 or p[0] == 65535) continue;
        switch (mode) {
            .canon5d4 => {},
            .r6, .r6_plus => if (original <= 12 or (mode == .r6 and original >= 98)) continue,
            else => if (original <= 46) continue,
        }
        const value = if (mode == .canon5d4) light[i] else refine(light, i, width, original, mode);
        if (value == original or value >= 100 or value <= 0) continue;
        const code = scene.proPhoto(scene.fromLab(.{ value, 0, 0 })[0]);
        if (code != 0 and code != 65535) p.* = .{ code, code, code, p[3] };
    }
}

test "5D IV Monochrome encodes the filtered lightness without further refinement" {
    const width = 67;
    var pixels: [width * 65]Pixel = undefined;
    var light: [pixels.len]f32 = undefined;
    for (&pixels, &light, 0..) |*p, *l, i| {
        const code: u16 = if (i % width < 32) @intCast(18000 + i % 57) else 60000;
        p.* = .{ code, code, code, @intCast(i) };
        const y = std.math.pow(f64, @as(f64, @floatFromInt(code)) / 65535, 461.0 / 256.0);
        l.* = @floatCast(scene.toLab(@splat(y))[0]);
    }
    try detail.canon5d4(&light, width);
    try finish(std.testing.allocator, &pixels, width, .canon5d4);
    for (pixels, light, 0..) |p, l, i| {
        const f = (@as(f64, l) + 16) / 116;
        const code = scene.proPhoto(f * f * f);
        try std.testing.expectEqual(Pixel{ code, code, code, @intCast(i) }, p);
    }
}

test "R6 ridge lift is symmetric, bounded and limited to 0 EV" {
    const horizontal = [_]f32{ 0, 52, 0, 68, 70, 73, 0, 54, 0 };
    const vertical = [_]f32{ 0, 68, 0, 52, 70, 54, 0, 73, 0 };
    // At 66 both exposures have unit weight. The two-unit step limits
    // the extra lift to 0.25 even though the existing lift is four.
    for ([_][9]f32{ horizontal, vertical }) |light| {
        const plus = refine(&light, 4, 3, 66, .r6_plus);
        try std.testing.expectApproxEqAbs(@as(f32, 70), plus, 0.0001);
        try std.testing.expectEqual(plus + 0.25, refine(&light, 4, 3, 66, .r6));
    }
}

test "R6 ridge lift preserves slopes, weak transitions and shadows" {
    const sides = [4]usize{ 0, 1, 2, 3 };
    try std.testing.expectEqual(0, ridgeLift(&.{ 50, 80, 50, 80 }, sides, 70, 66));
    try std.testing.expectEqual(0, ridgeLift(&.{ 50, 50, 69, 74 }, sides, 70, 66));
    try std.testing.expectEqual(0, ridgeLift(&.{ 60, 60, 90, 90 }, sides, 70, 66));
    try std.testing.expectEqual(0, ridgeLift(&.{ 30, 30, 40, 40 }, sides, 57, 56));
    try std.testing.expectEqual(0, ridgeLift(&.{ 50, 50, 60, 60 }, sides, 70, 70));
}

test "R6 finishes the recovered grey even when encoding skips shadows" {
    const width = 65;
    for ([_]Mode{ .r6, .r6_plus }) |mode| {
        var frame: [width * width]Pixel = @splat(.{ 1000, 1200, 1000, 17 });
        try finish(std.testing.allocator, &frame, width, mode);
        for (frame) |p| try std.testing.expectEqual(Pixel{ 1200, 1200, 1200, 17 }, p);
    }
}

test "Monochrome strip weighting and encoding match serial passes across uneven rows in every mode" {
    const width = 67;
    const height = 75; // Uneven split with a longer final strip.
    var original: [width * height]Pixel = undefined;
    for (&original, 0..) |*p, i| {
        const code: u16 = switch (i % 47) {
            0 => 0,
            1 => 65535,
            else => @intCast(28000 + 2000 * (i / width % 11) + (i * 31 % 173)),
        };
        p.* = .{ code, code, code, @intCast(i) };
    }
    for ([_]Mode{ .q3, .q3_plus, .gr3, .gr3_plus, .r6, .r6_plus, .canon5d4 }) |mode| {
        var expected = original;
        var actual = original;
        try finishFrame(std.testing.allocator, &expected, width, mode, false);
        try finishFrame(std.testing.allocator, &actual, width, mode, true);
        var changed: usize = 0;
        for (original, expected, actual) |p, serial, out| {
            try std.testing.expectEqual(serial, out);
            try std.testing.expectEqual(p[3], out[3]);
            if (p[0] != out[0]) changed += 1;
        }
        try std.testing.expect(changed > width);
    }
}

test "Q3 contrast is asymmetric and fades at shadows and highlights" {
    try std.testing.expectEqual(@as(f32, 46), contrast(46, 10, .q3));
    try std.testing.expectEqual(@as(f32, 99), contrast(99, -10, .q3));
    // Half gain at each end of the active range.
    try std.testing.expectApproxEqAbs(@as(f32, 58.375), contrast(58, 10, .q3), 0.00001);
    try std.testing.expectApproxEqAbs(@as(f32, 57.85), contrast(58, -10, .q3), 0.00001);
    try std.testing.expectApproxEqAbs(@as(f32, 81.375), contrast(81, 10, .q3), 0.00001);
}

test "Q3 at plus one retains positive contrast and drops the negative gain" {
    try std.testing.expectEqual(contrast(58, 10, .q3), contrast(58, 10, .q3_plus));
    try std.testing.expectEqual(contrast(81, 10, .q3), contrast(81, 10, .q3_plus));
    try std.testing.expectEqual(@as(f32, 58), contrast(58, -10, .q3_plus));
    try std.testing.expectEqual(@as(f32, 81), contrast(81, -10, .q3_plus));
}

test "Monochrome refinement ignores row wraps and separates weak and medium steps" {
    var light: [9]f32 = @splat(60);
    light[2] = 60.02;
    try std.testing.expectEqual(@as(f32, 60), refine(&light, 3, 3, 60, .q3));
    // An orthogonal strong edge supplies texture without pulling the centre.
    light[6] = 65;
    try std.testing.expectEqual(@as(f32, 60), refine(&light, 3, 3, 60, .q3));
    light[4] = 60.02;
    try std.testing.expect(refine(&light, 3, 3, 60, .q3) < 59.999);
    light[4] = 60.1;
    try std.testing.expect(refine(&light, 3, 3, 60, .q3) > 60.001);
    light[6] = 95;
    try std.testing.expectEqual(@as(f32, 59), refine(&light, 3, 3, 59, .q3));
}

test "Q3 Monochrome preserves constant fields" {
    for ([_]u16{ 12000, 35000, 56000, 60000, 65534 }) |code| {
        const pixel: Pixel = .{ code, code, code, 212 };
        var frame: [65 * 67]Pixel = @splat(pixel);
        try finish(std.testing.allocator, &frame, 65, .q3);
        for (frame) |p| try std.testing.expectEqual(pixel, p);
    }
}

test "Q3 Monochrome exports preserve a rising ramp from black to white" {
    const width = 257;
    var frame: [width * 65]Pixel = undefined;
    for (&frame, 0..) |*p, i| {
        const code: u16 = @intCast((i % width) * 65535 / (width - 1));
        p.* = .{ code, code, code, 65535 };
    }
    try finish(std.testing.allocator, &frame, width, .q3);
    for (frame, 0..) |p, i| {
        const x = i % width;
        if (x == 0) try std.testing.expectEqual(0, p[0]) else try std.testing.expect(p[0] > frame[i - 1][0]);
        if (x == width - 1) try std.testing.expectEqual(65535, p[0]);
    }
}

test "Monochrome adds edge contrast while preserving channels, alpha and endpoint masks" {
    const width = 65;
    var frame: [width * 65]Pixel = undefined;
    for (&frame, 0..) |*p, i| {
        const code: u16 = switch (i % width) {
            0 => 0,
            1 => 1,
            2...31 => 32000,
            32...62 => 42000,
            63 => 65534,
            else => 65535,
        };
        p.* = .{ code, code, code, @intCast(i) };
    }
    const before = frame;
    for ([_]Mode{ .q3, .q3_plus, .gr3, .gr3_plus, .r6, .r6_plus, .canon5d4 }) |mode| {
        frame = before;
        try finish(std.testing.allocator, &frame, width, mode);
        for (frame, before) |p, q| {
            try std.testing.expect(p[0] == p[1] and p[0] == p[2]);
            try std.testing.expectEqual(q[3], p[3]);
            try std.testing.expectEqual(q[0] == 0, p[0] == 0);
            try std.testing.expectEqual(q[0] == 65535, p[0] == 65535);
        }
        const edge = 32 * width + 32;
        if (mode != .q3 and mode != .canon5d4) {
            try std.testing.expectEqual(32000, frame[edge - 1][0]);
        } else {
            try std.testing.expect(frame[edge - 1][0] < 32000);
        }
        try std.testing.expect(frame[edge][0] > 42000);
    }
}

test "GR III contrast treats both sides symmetrically and fades earlier" {
    try std.testing.expectEqual(@as(f32, 46), contrast(46, 10, .gr3));
    try std.testing.expectEqual(@as(f32, 80), contrast(80, -10, .gr3));
    const lift = contrast(58, 10, .gr3) - 58;
    try std.testing.expect(lift > 0);
    try std.testing.expectEqual(lift, 58 - contrast(58, -10, .gr3));
}

test "GR III at +1 EV protects steep edges and rolls off near white" {
    try std.testing.expectEqual(@as(f32, 50), contrast(50, 7, .gr3_plus));
    try std.testing.expectEqual(@as(f32, 70), contrast(70, -7, .gr3_plus));
    try std.testing.expect(contrast(70, 7, .gr3_plus) > contrast(70, 21, .gr3_plus));
    const step = [_]f32{ 51, 58.1, 58.1 };
    try std.testing.expectEqual(@as(f32, 58), refine(&step, 1, 3, 58, .gr3_plus));
    const near_white = [_]f32{ 98.125, 98.125, 98.125 };
    try std.testing.expectEqual(@as(f32, 98.0625), refine(&near_white, 1, 3, 98, .gr3_plus));
}

test "R6 preserves weak negative contrast and fades both gains near endpoints" {
    try std.testing.expectEqual(@as(f32, 45), contrast(45, -6, .r6));
    try std.testing.expectEqual(@as(f32, 30), contrast(30, -20, .r6));
    try std.testing.expectEqual(@as(f32, 12), contrast(12, 20, .r6));
    try std.testing.expectEqual(@as(f32, 98), contrast(98, -20, .r6));
    try std.testing.expectEqual(@as(f32, 60), contrast(60, -20, .r6_plus));
    try std.testing.expect(contrast(60, -30, .r6_plus) < 60);
    try std.testing.expect(contrast(90, 12, .r6_plus) > contrast(90, 12, .r6));
    try std.testing.expectEqual(@as(f32, 100), contrast(100, 12, .r6_plus));
    try std.testing.expectApproxEqAbs(@as(f32, 60.36), contrast(60, 12, .r6), 0.00001);
    try std.testing.expectApproxEqAbs(@as(f32, 58.8), contrast(60, -20, .r6), 0.00001);
}
