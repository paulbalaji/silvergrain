//! High-ISO 5D Mark IV detail after Adobe Monochrome RGB16 encoding.
//! Keep the three separate rounding boundaries in Scripts/mono_detail.py.
const std = @import("std");
const scene = @import("import_scene.zig");
const detail = @import("mono_detail.zig");
const quantize = @import("warp_probe.zig").quantize;

fn retain(old: u16, candidate: f64) u16 {
    if (old == 0 or old == 65535) return old;
    const code = quantize(std.math.clamp(candidate, 0, 65535));
    return if (code == 0 or code == 65535) old else code;
}

// Keep the pyramid in upright order. Its sampling origin matters on rotated inputs.
fn pyramid(allocator: std.mem.Allocator, pixels: []const [4]u16, width: usize, gray: []u16) !void {
    const table = try allocator.alloc(f32, 65536);
    defer allocator.free(table);
    for (table, 0..) |*dst, i| {
        const v = std.math.pow(f64, @as(f64, @floatFromInt(i)) / 65535, 461.0 / 256.0);
        dst.* = @floatCast(scene.toLab(@splat(v))[0]);
    }
    const light = try allocator.alloc(f32, pixels.len);
    defer allocator.free(light);
    for (pixels, light) |p, *dst| {
        if (p[0] != p[1] or p[1] != p[2]) return error.ExpectedGray;
        dst.* = table[p[0]];
    }
    if (detail.sg_mono_detail(light.ptr, light.len, width, light.len / width) != 0)
        return error.MonoDetailFailed;
    for (light, pixels, gray) |l, p, *dst| {
        const v = scene.fromLab(.{ l, 0, 0 })[0];
        dst.* = retain(p[0], std.math.pow(f64, std.math.clamp(v, 0, 1), 256.0 / 461.0) * 65535);
    }
}

// Reflect around the outermost sample, excluding that sample from the halo.
fn reflect(padded: usize, extent: usize) usize {
    if (padded < 4) return 4 - padded;
    const i = padded - 4;
    return if (i < extent) i else 2 * (extent - 1) - i;
}

fn boost(gray: []const u16, w: usize, x: usize, y: usize) u16 {
    const h = gray.len / w;
    const i = y * w + x;
    const sum = @as(u32, gray[y * w + reflect(x + 3, w)]) + gray[y * w + reflect(x + 5, w)] +
        gray[reflect(y + 3, h) * w + x] + gray[reflect(y + 5, h) * w + x];
    const z: f64 = @floatFromInt(gray[i]);
    const high = z - @as(f64, @floatFromInt(sum)) / 4;
    const t = high / 2048;
    const lifted: f64 = @floatFromInt(retain(gray[i], z + high / 8 / (1 + t * t)));
    return quantize(z + (lifted - z) * @min(1, (65535 - z) / 16384));
}

// Row-major means of symmetric offsets up to radius four. Red and blue
// pool transposed groups. The second green transposes the first green.
const red = [_]f64{
    -0.3902, 0.2619,  -0.0797, -0.0156, 0.0046, 0.1026, 0.1817,
    -0.0088, -0.0893, -0.0212, -0.0780, 0.0502, 0.0045, -0.0152,
};
const green = [_]f64{
    -0.0307, -0.0915, -0.0166, -0.0228, 0.0101, 0.1246,
    0.2072,  0.0442,  0.0357,  -0.1115, 0.1063, -0.2968,
    0.0112,  -0.0423, 0.0400,  0.0377,  0.0907, 0.0119,
    0.0112,  -0.0426, 0.0253,  -0.0594, 0.0080, -0.0076,
};
const blue = [_]f64{
    -0.2080, 0.1942, 0.0088,  -0.0266, 0.1699, -0.1824, -0.0001,
    0.0487,  0.0962, -0.0915, -0.0036, 0.0024, 0.0104,  -0.0161,
};

fn mean(src: []const u16, i: usize, dy: usize, dx: usize) f64 {
    const sum = @as(u32, src[i - dy - dx]) + src[i - dy + dx] + src[i + dy - dx] + src[i + dy + dx];
    return @as(f64, @floatFromInt(sum)) / 4;
}

fn phase(src: []const u16, stride: usize, i: usize, comptime row: usize, comptime col: usize) u16 {
    const weights = if (row != col) green else if (row == 0) red else blue;
    const z: f64 = @floatFromInt(src[i]);
    var delta: f64 = 0;
    comptime var k = 0;
    inline for (0..5) |y| {
        inline for (0..5) |x| {
            if ((x == 0 and y == 0) or (row == col and y > x)) continue;
            const avg = if (row == col and x != y)
                (mean(src, i, y * stride, x) + mean(src, i, x * stride, y)) / 2
            else if (row == 1 and col == 0)
                mean(src, i, x * stride, y)
            else
                mean(src, i, y * stride, x);
            delta += weights[k] * (avg - z);
            k += 1;
        }
    }
    const t = delta / 1024;
    return retain(src[i], z + delta / (1 + t * t));
}

// Blend back to the directional estimate if either reconstruction
// approaches an endpoint. Both ramps have exact power-of-two spans.
fn blend(old: u16, corrected: u16) u16 {
    const low: f64 = @floatFromInt(@min(old, corrected));
    const high: f64 = @floatFromInt(@max(old, corrected));
    const amount = std.math.clamp((low - 1024) / 1024, 0, 1) * std.math.clamp((63488 - high) / 2048, 0, 1);
    const x: f64 = @floatFromInt(old);
    return quantize(x + (@as(f64, @floatFromInt(corrected)) - x) * amount);
}

pub fn finish(allocator: std.mem.Allocator, pixels: [][4]u16, width: usize, orientation: u16, plain: []const u16) !void {
    if (plain.len != pixels.len) return error.InvalidDimensions;
    if (orientation != 1 and orientation != 8) return error.InvalidOrientation;
    if (width < 32 or pixels.len % width != 0 or pixels.len / width < 32) return error.InvalidDimensions;
    const height = pixels.len / width;
    const w = if (orientation == 8) height else width;
    const h = if (orientation == 8) width else height;
    const stride = w + 8;
    const padded = try allocator.alloc(u16, stride * (h + 8));
    defer allocator.free(padded);
    {
        const gray = try allocator.alloc(u16, pixels.len);
        defer allocator.free(gray);
        try pyramid(allocator, pixels, width, gray);
        // Rotate the filtered gray plane clockwise back to RGGB coordinates.
        for (0..h + 8) |j| {
            const y = reflect(j, h);
            for (0..w + 8) |k| {
                const x = reflect(k, w);
                padded[j * stride + k] = if (orientation == 8)
                    boost(gray, width, y, w - 1 - x)
                else
                    boost(gray, width, x, y);
            }
        }
    }
    inline for (0..2) |row| {
        inline for (0..2) |col| {
            var y: usize = row;
            while (y < h) : (y += 2) {
                var x: usize = col;
                while (x < w) : (x += 2) {
                    const detail_code = phase(padded, stride, (y + 4) * stride + x + 4, row, col);
                    const i = if (orientation == 8) (w - 1 - x) * width + y else y * width + x;
                    const code = blend(plain[i], detail_code);
                    pixels[i] = .{ code, code, code, pixels[i][3] };
                }
            }
        }
    }
}

test "Canon monochrome phase distinguishes horizontal neighbours on the two greens" {
    var grid: [81]u16 = @splat(20000);
    grid[41] += 400;
    try std.testing.expectEqual(19961, phase(&grid, 9, 40, 0, 0));
    try std.testing.expectEqual(19994, phase(&grid, 9, 40, 0, 1));
    try std.testing.expectEqual(20002, phase(&grid, 9, 40, 1, 0));
    try std.testing.expectEqual(19979, phase(&grid, 9, 40, 1, 1));
}

test "Canon monochrome keeps flat gray, endpoints and alpha in either orientation" {
    const flat = [4]u16{ 23000, 23000, 23000, 65535 };
    var pixels: [33 * 32][4]u16 = @splat(flat);
    var plain: [pixels.len]u16 = @splat(23000);
    for ([_]u16{ 1, 8 }) |orientation| {
        try finish(std.testing.allocator, &pixels, 33, orientation, &plain);
        for (pixels) |pixel| try std.testing.expectEqual(flat, pixel);
    }
    plain[0] = 0;
    plain[1] = 65535;
    pixels[0] = .{ 0, 0, 0, 65535 };
    pixels[1] = @splat(65535);
    try finish(std.testing.allocator, &pixels, 33, 8, &plain);
    try std.testing.expectEqual(@as(u16, 0), pixels[0][0]);
    try std.testing.expectEqual(@as(u16, 65535), pixels[1][0]);
    try std.testing.expectError(error.InvalidOrientation, finish(std.testing.allocator, &pixels, 33, 6, &plain));
    try std.testing.expectError(error.InvalidDimensions, finish(std.testing.allocator, &pixels, 32 + 2, 1, &plain));
}

test "directional endpoints survive both versions of each extreme" {
    for ([_]u16{ 0, 1024, 63488, 65535 }) |edge| {
        try std.testing.expectEqual(edge, blend(edge, 30000));
        try std.testing.expectEqual(@as(u16, 30000), blend(30000, edge));
    }
    try std.testing.expectEqual(@as(u16, 2048), blend(32768, 2048));
    try std.testing.expectEqual(@as(u16, 2048), blend(2560, 1536));
    try std.testing.expectEqual(@as(u16, 61440), blend(60416, 62464));
}
