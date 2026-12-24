//! Controlled EOS R6 Mark III ISO 100 detail on the upright RGGB crop.
const std = @import("std");
const scene = @import("import_scene.zig");
const sdr = @import("sdr_profile.zig");
const Pixel = [3]u16;
const Lab = [3]f64;
const Vec = @Vector(3, f64);

// Red, green and blue sites. Each block maps one Lab neighbourhood
// difference to a Lab correction. See docs/raw-profiles.md for the fit.
const weights = [3][21][3]f64{
    .{
        .{ 0.4430, -0.7548, -0.2160 },
        .{ -0.2660, 0.5994, -0.2702 },
        .{ -0.1090, -0.3133, 0.5335 },
        .{ -0.1170, 0.4017, -0.4370 },
        .{ 0.0110, -0.4904, 0.0542 },
        .{ 0.0390, -0.3208, 0.3095 },
        .{ -0.1090, 0.0307, 0.2261 },
        .{ -0.1510, 0.0948, -0.0425 },
        .{ -0.0720, 0.2297, -0.2229 },
        .{ 0, 0, 0 },
        .{ 0, 0, 0 },
        .{ 0, 0, 0 },
        .{ 0, 0, 0 },
        .{ 0, 0, 0 },
        .{ 0, 0, 0 },
        .{ 0.0100, 0, 0 },
        .{ 0.1010, 0, 0 },
        .{ 0.0620, 0, 0 },
        .{ 0.0280, 0, 0 },
        .{ 0.0320, 0, 0 },
        .{ -0.0270, 0, 0 },
    },
    .{
        .{ 0.0370, 1.1243, -0.9107 },
        .{ 0.1960, 0.5964, 0.0026 },
        .{ -0.0190, 0.2604, 0.5188 },
        .{ 0.0080, -0.4640, 0.3814 },
        .{ -0.0520, -0.0323, 0.0917 },
        .{ 0.0840, -0.0757, 0.0719 },
        .{ -0.2480, -0.0325, 0.0171 },
        .{ 0.0630, -0.0543, -0.0179 },
        .{ -0.0340, -0.0025, -0.1443 },
        .{ -0.1590, -0.1767, -0.9585 },
        .{ -0.1100, -0.9000, -0.3568 },
        .{ 0.0170, -1.0554, 0.5414 },
        .{ -0.0400, -0.0559, -0.2309 },
        .{ -0.0160, -0.1005, -0.0099 },
        .{ -0.0330, -0.1665, 0.0141 },
        .{ 0.2570, 0, 0 },
        .{ -0.1080, 0, 0 },
        .{ 0.0170, 0, 0 },
        .{ -0.0400, 0, 0 },
        .{ 0.0580, 0, 0 },
        .{ -0.0340, 0, 0 },
    },
    .{
        .{ 0.7140, -0.2803, 1.0310 },
        .{ -0.1010, 0.1921, 0.0445 },
        .{ 0.0080, -0.5623, 0.6492 },
        .{ -0.0570, 0.3499, -0.1383 },
        .{ 0.1320, 0.6577, 0.2263 },
        .{ 0.1520, 0.8528, -0.2197 },
        .{ -0.0780, -0.0934, -0.2018 },
        .{ -0.0290, -0.1596, -0.0487 },
        .{ 0.0810, -0.1776, -0.1202 },
        .{ 0, 0, 0 },
        .{ 0, 0, 0 },
        .{ 0, 0, 0 },
        .{ 0, 0, 0 },
        .{ 0, 0, 0 },
        .{ 0, 0, 0 },
        .{ -0.1490, 0, 0 },
        .{ -0.0260, 0, 0 },
        .{ 0.0220, 0, 0 },
        .{ 0.0690, 0, 0 },
        .{ 0.0500, 0, 0 },
        .{ -0.0920, 0, 0 },
    },
};

fn pair(a: Lab, b: Lab) Vec {
    return (@as(Vec, a) + @as(Vec, b)) * @as(Vec, @splat(0.5));
}

fn square(x: f64) f64 {
    return x * x;
}

fn offset(c: [4]f64, u: f64) f64 {
    return c[0] - 1 + u * (c[1] + u * (c[2] + u * c[3]));
}

// Halve the correction when lateral CA displaces either plane by 3/8 pixel.
fn strength(planes: [3][4]f64, r2: f64, radius2: f64) f64 {
    const u = r2 / radius2;
    const shift2 = r2 * @max(square(offset(planes[0], u)), square(offset(planes[2], u)));
    return 1 / (1 + shift2 / square(0.375));
}

fn adjust(rows: [5][]const Lab, x: usize, y: usize, gain: f64, wide: bool) Lab {
    const nn, const n, const c, const s, const ss = rows;
    const i = x + 2;
    const z: Vec = c[i];
    const v = pair(s[i], n[i]);
    const h = pair(c[i + 1], c[i - 1]);
    const v2 = pair(ss[i], nn[i]);
    const h2 = pair(c[i + 2], c[i - 2]);
    const half: Vec = @splat(0.5);
    // Green on a blue row swaps axes. Red and blue have zero directional weights.
    const axis: Vec = if (y % 2 == 0) half else -half;
    const rings = [_]Vec{
        half * (v + h) - z,
        half * (pair(s[i + 1], n[i - 1]) + pair(n[i + 1], s[i - 1])) - z,
        half * (v2 + h2) - z,
        axis * (v - h),
        axis * (h2 - v2),
        @as(Vec, @splat(0.25)) * (pair(s[i + 2], n[i - 2]) + pair(n[i + 2], s[i - 2]) +
            pair(ss[i + 1], nn[i - 1]) + pair(nn[i + 1], ss[i - 1])) - z,
        half * (pair(ss[i + 2], nn[i - 2]) + pair(ss[i - 2], nn[i + 2])) - z,
    };
    const site = &weights[x % 2 + y % 2];
    var delta: Vec = @splat(0);
    inline for (rings, 0..) |ring, k| {
        inline for (0..3) |j| delta += @as(Vec, @splat(ring[j])) * @as(Vec, site[3 * k + j]);
    }
    if (wide) {
        // RF20mm contrast attenuation uses the four direct neighbours in L*.
        const energy = (square(z[0] - n[i][0]) + square(z[0] - s[i][0]) +
            square(z[0] - c[i - 1][0]) + square(z[0] - c[i + 1][0])) / 4;
        delta *= @as(Vec, @splat(0.75 / @sqrt(1 + energy / 4)));
    }
    delta *= @as(Vec, @splat(gain));

    // Bound lightness separately from chroma so a colour edge cannot
    // suppress fine texture. Reduce the lightness gain in shadows.
    const l = delta[0];
    const a = delta[1] * 1.0625;
    const b = delta[2] * 1.0625;
    const bound = @sqrt(1 + (square(a) + square(b)) / 100);
    return .{
        z[0] + std.math.clamp(z[0] / 60, 0.25, 0.75) * l / @sqrt(1 + square(l / 0.5)),
        z[1] + a / bound,
        z[2] + b / bound,
    };
}

// Index into the unpadded image, reflecting without repeating edge pixels.
fn reflect(padded: usize, size: usize) usize {
    if (size == 1) return 0;
    const period = 2 * (size - 1);
    const i = (padded + period - 2) % period;
    return @min(i, period - i);
}

fn encode(lab: Lab, original: Pixel) Pixel {
    var result: Pixel = undefined;
    for (scene.fromLab(lab), original, &result) |linear, src, *dst| {
        dst.* = sdr.proPhoto(linear);
        if (src == 0 or src == 65535 or dst.* == 0 or dst.* == 65535) return original;
    }
    return result;
}

/// Correct one ProPhoto RGB16 frame in place. Retain five unmodified Lab
/// rows so both sides of every neighbourhood use the original samples.
pub fn apply(allocator: std.mem.Allocator, frame: []Pixel, width: usize, planes: [3][4]f64, radius: f64, wide: bool) !void {
    if (width == 0 or frame.len == 0 or frame.len % width != 0) return error.InvalidDimensions;
    if (!(radius > 0) or !std.math.isFinite(radius)) return error.InvalidRadius;
    const height = frame.len / width;
    const cx = @as(f64, @floatFromInt(width)) / 2;
    const cy = @as(f64, @floatFromInt(height)) / 2;
    const table = try allocator.create([65536]f64);
    defer allocator.destroy(table);
    sdr.decodeTable(table);
    const stride = width + 4;
    const lab = try allocator.alloc(Lab, 5 * stride);
    defer allocator.free(lab);
    for (0..height + 2) |next| {
        if (next < height) {
            const row = lab[next % 5 * stride ..][0..stride];
            for (frame[next * width ..][0..width], row[2..][0..width]) |rgb, *dst| {
                dst.* = scene.toLab(sdr.decodePixel(table, rgb));
            }
            for ([_]usize{ 0, 1, width + 2, width + 3 }) |i| row[i] = row[2 + reflect(i, width)];
        }
        if (next < 2) continue;
        const y = next - 2;
        var rows: [5][]const Lab = undefined;
        for (&rows, 0..) |*row, j| row.* = lab[reflect(y + j, height) % 5 * stride ..][0..stride];
        const dy2 = square(@as(f64, @floatFromInt(y)) - cy);
        for (frame[y * width ..][0..width], 0..) |*pixel, x| {
            const r2 = dy2 + square(@as(f64, @floatFromInt(x)) - cx);
            pixel.* = encode(adjust(rows, x, y, strength(planes, r2, square(radius)), wide), pixel.*);
        }
    }
}

test "R6 detail reflects the halo and halves gain at three eighths of a pixel" {
    for ([_]usize{ 2, 1, 0, 1, 2, 3, 2, 1 }, 0..) |expected, i| {
        try std.testing.expectEqual(expected, reflect(i, 4));
    }
    for ([_]usize{ 0, 2 }) |channel| {
        var planes: [3][4]f64 = @splat(.{ 1, 0, 0, 0 });
        planes[channel][1] = 0.5;
        try std.testing.expectEqual(1.0, strength(planes, 0, 36));
        try std.testing.expectEqual(0.5, strength(planes, 9, 36));
    }
}

test "R6 green sites swap axes and the RF20mm suppresses high contrast" {
    const flat = Lab{ 60, 0, 0 };
    const line: [7]Lab = @splat(flat);
    var neighbour = line;
    var rows: [5][]const Lab = @splat(&line);
    rows[2] = &neighbour;
    neighbour[4][0] += 4;
    // One horizontal impulse of four L* gives a unit ring and minus
    // one directional term at the green site on the red row.
    const near = adjust(rows, 1, 0, 1, false);
    const lift = 0.037 + 0.159;
    try std.testing.expectApproxEqAbs(60 + 0.75 * lift / @sqrt(1 + square(lift / 0.5)), near[0], 1e-12);

    neighbour[4] = flat;
    rows[2] = &line;
    rows[3] = &neighbour;
    neighbour[2][0] += 4;
    try std.testing.expectEqual(near, adjust(rows, 0, 1, 1, false));
    const wide = adjust(rows, 0, 1, 1, true);
    const reduced = lift * 0.75 / @sqrt(2.0);
    try std.testing.expectApproxEqAbs(60 + 0.75 * reduced / @sqrt(1 + square(reduced / 0.5)), wide[0], 1e-12);
}

test "R6 in-place rows match a transpose across all phases and both borders" {
    const w = 8;
    const h = 13;
    const planes = [3][4]f64{ .{ 1, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0.04, -0.01, 0 } };
    var frame: [w * h]Pixel = undefined;
    var transposed: [w * h]Pixel = undefined;
    for (&frame, 0..) |*pixel, i| {
        const step: u16 = @intCast(i * i % 37);
        pixel.* = .{ 18000 + 17 * step, 21000 - 11 * step, 19000 + 8 * step };
        transposed[i % w * h + i / w] = pixel.*;
    }
    const original = frame;
    try apply(std.testing.allocator, &frame, w, planes, 8, true);
    try apply(std.testing.allocator, &transposed, h, planes, 8, true);
    try std.testing.expect(!std.meta.eql(frame, original));
    for (frame, 0..) |pixel, i| try std.testing.expectEqual(pixel, transposed[i % w * h + i / w]);
}

test "R6 detail preserves a whole RGB16 pixel at original or new channel endpoints" {
    const inside = Pixel{ 18000, 20000, 21000 };
    const middle = Lab{ 50, 0, 0 };
    for ([_]Pixel{ .{ 0, 20000, 21000 }, .{ 18000, 65535, 21000 } }) |src| {
        try std.testing.expectEqual(src, encode(middle, src));
    }
    try std.testing.expectEqual(inside, encode(scene.toLab(.{ 0.2, 0.3, 0 }), inside));
    try std.testing.expectEqual(inside, encode(scene.toLab(.{ 1, 0.3, 0.4 }), inside));
}

test "R6 matches the RGB16 reference at corners, all Bayer sites and a hard step" {
    // Independent NumPy strip implementation at 253c271, radius 8.
    const planes = [3][4]f64{ .{ 1, 0.04, -0.01, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0.02, 0, 0 } };
    var input: [90]Pixel = undefined;
    for (&input, 0..) |*pixel, i| {
        const lift: usize = if (i >= 50) 18000 else 0;
        pixel.* = .{
            @intCast(lift + 18000 + i * 73 % 777),
            @intCast(lift + 21000 - i * 113 % 813),
            @intCast(lift + 19000 + i * 83 % 953),
        };
    }
    input[23][1] = 65535;
    var frame = input;
    try apply(std.testing.allocator, &frame, 10, planes, 8, false);
    try std.testing.expectEqual(Pixel{ 18130, 20754, 19472 }, frame[0]);
    try std.testing.expectEqual(Pixel{ 18583, 20798, 19782 }, frame[9]);
    try std.testing.expectEqual(Pixel{ 18658, 20603, 19873 }, frame[10]);
    try std.testing.expectEqual(Pixel{ 18166, 20532, 19691 }, frame[11]);
    try std.testing.expectEqual(input[23], frame[23]);
    try std.testing.expectEqual(Pixel{ 18039, 20721, 21649 }, frame[44]);
    try std.testing.expectEqual(Pixel{ 35127, 38476, 39170 }, frame[55]);
    frame = input;
    try apply(std.testing.allocator, &frame, 10, planes, 8, true);
    try std.testing.expectEqual(Pixel{ 18091, 20875, 20042 }, frame[44]);
    try std.testing.expectEqual(Pixel{ 35908, 38380, 37838 }, frame[55]);
    try std.testing.expectEqual(Pixel{ 36138, 38798, 37533 }, frame[80]);
    try std.testing.expectEqual(Pixel{ 36191, 38600, 37891 }, frame[89]);
}
