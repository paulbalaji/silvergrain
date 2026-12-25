// Controlled GR III Adobe Monochrome at 0 EV, ISO 100.
const std = @import("std");
const scene = @import("import_scene.zig");
const dng = @import("gr3_dng.zig");
const Pixel = [4]u16;
const radius = 14;
const side = 2 * radius + 1;
const area = side * side;

// Keep the ordinary grey code exact even when the linear Look channels
// need rounding. Alpha is restored after the neighbourhood pass.
pub fn pack(rgb: [3]f64, grey: u16) Pixel {
    var out: Pixel = undefined;
    for (rgb, 0..) |v, i| out[i] = @import("warp_probe.zig").quantize(std.math.clamp(v, 0, 1) * 65535);
    out[3] = grey;
    return out;
}

fn blue(p: Pixel) u8 {
    const r: u32 = p[0];
    const g: u32 = p[1];
    const b: u32 = p[2];
    // Linear blue between 1/4 and 9/16 with little red or green.
    return @intFromBool(b > 16383 and b < 36864 and b > 4 * r and b > 2 * g and 2 * g > 3 * r);
}

fn project(pixels: []const Pixel, i: usize, width: usize, count: usize, decode: *const [65536]f64) u16 {
    const p = pixels[i];
    if (count * 8 <= area or p[3] == 0 or p[3] == 65535) return p[3];
    const adjacent = [_]usize{ i - 1, i + 1, i - width, i + width };
    var red: f64 = 0;
    for (adjacent) |j| red += @floatFromInt(pixels[j][0]);
    red /= 4 * 65535;
    const g = @as(f64, @floatFromInt(p[1])) / 65535;
    const b = @as(f64, @floatFromInt(p[2])) / 65535;
    // Average red across Bayer phases. Fade at both ends of the blue
    // midtones and at the boundary with neutral or green.
    const mix = @min(g - red - 0.125 * (b - red), b - 1.5 * g, b - 0.1875, 0.5625 - b);
    if (mix <= 0) return p[3];
    const y = decode[p[3]];
    var detail: f64 = 0;
    for (adjacent) |j| {
        const delta = decode[pixels[j][3]] - y;
        const t = delta / 0.0005;
        const d = 1 + t * t;
        detail += delta / (d * d);
    }
    // In deep blues, ramp in more slowly at the edge of a coloured
    // region. At full strength keep the brighter blues closer to D50.
    const coverage = @as(f64, @floatFromInt(count)) / area;
    const strength = @min(1.0, (coverage - 0.125) * @min(8.0 / 3.0, 16 * (b - 0.1875)));
    const gain = std.math.clamp(0.28125 - 0.375 * b, 0.0625, 0.1875);
    const change = strength * std.math.clamp(mix * gain + detail, 0, mix * 0.5);
    return @max(1, scene.proPhoto(y - change));
}

// Count saturated blues in a moving square. Treat the outside as
// non-blue. Only green is overwritten, after saving its membership.
// Red and the original grey code stay immutable through the last row.
pub fn finish(pixels: []Pixel, width: usize, decode: *const [65536]f64) void {
    const height = pixels.len / width;
    std.debug.assert(width <= dng.width and width >= side and height >= side);
    var ring: [side][dng.width]u8 = undefined;
    var columns: [dng.width]u8 = @splat(0);
    for (0..height + radius) |row| {
        const slot = &ring[row % side];
        for (columns[0..width], 0..) |*col, x| {
            if (row >= side) col.* -= slot[x];
            if (row < height) {
                slot[x] = blue(pixels[row * width + x]);
                col.* += slot[x];
            }
        }
        if (row < radius) continue;
        const start = (row - radius) * width;
        var count: usize = 0;
        for (columns[0..radius]) |col| count += col;
        for (start..start + width, 0..) |i, x| {
            if (x > radius) count -= columns[x - radius - 1];
            if (x + radius < width) count += columns[x + radius];
            pixels[i][1] = if (x == 0 or x + 1 == width or i < width or i + width >= pixels.len)
                pixels[i][3]
            else
                project(pixels, i, width, count, decode);
        }
    }
    for (pixels) |*p| p.* = .{ p[1], p[1], p[1], 65535 };
}

test "GR III blue support leaves isolated colours and neutral endpoints alone" {
    const colour = pack(.{ 0.0625, 0.125, 0.375 }, 19000);
    const grey = pack(@splat(0.125), 20600);
    try std.testing.expectEqual(1, blue(colour));
    try std.testing.expectEqual(0, blue(grey));
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    var pixels: [area]Pixel = @splat(colour);
    const i = area / 2;
    try std.testing.expectEqual(colour[3], project(&pixels, i, side, area / 8, table));
    const full = project(&pixels, i, side, area, table);
    const partial = project(&pixels, i, side, area / 4, table);
    const expected = scene.proPhoto(table[colour[3]] - 1536.0 / 65535.0 * (0.28125 - 0.375 * 24576.0 / 65535.0));
    try std.testing.expectEqual(expected, full);
    try std.testing.expect(full < partial and partial < colour[3]);
    try std.testing.expectEqual(full, project(&pixels, i, side, (area + 1) / 2, table));
    for ([_]Pixel{ grey, .{ 0, 0, 0, 0 }, .{ 0, 8000, 24000, 65535 } }) |sample| {
        pixels[i] = sample;
        try std.testing.expectEqual(sample[3], project(&pixels, i, side, area, table));
    }
}

test "GR III rolling blue coverage matches independent windows through the last row" {
    const width = side + 4;
    const height = 2 * side + 3;
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    var original: [width * height]Pixel = undefined;
    for (&original, 0..) |*p, i| {
        const x = i % width;
        const y = i / width;
        const rgb: [3]f64 = if (y < side and x < side / 2 or i % 11 == 0)
            .{ 0.0625, 0.125, 0.375 }
        else
            @splat(0.1);
        p.* = pack(rgb, scene.proPhoto(scene.luminance(rgb)));
    }
    var pixels = original;
    finish(&pixels, width, table);
    var changed: usize = 0;
    for (pixels, 0..) |p, i| {
        const x = i % width;
        const y = i / width;
        var count: usize = 0;
        for (y -| radius..@min(y + radius + 1, height)) |row| {
            for (x -| radius..@min(x + radius + 1, width)) |col| count += blue(original[row * width + col]);
        }
        const expected = if (x == 0 or x + 1 == width or y == 0 or y + 1 == height)
            original[i][3]
        else
            project(&original, i, width, count, table);
        try std.testing.expectEqual(Pixel{ expected, expected, expected, 65535 }, p);
        if (expected != original[i][3]) changed += 1;
    }
    try std.testing.expect(changed > 0);
}
