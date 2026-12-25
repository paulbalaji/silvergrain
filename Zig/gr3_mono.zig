// Controlled GR III Adobe Monochrome at ISO 100.
const std = @import("std");
const scene = @import("import_scene.zig");
const dng = @import("gr3_dng.zig");
const Pixel = [4]u16;
const radius = 14;
const side = 2 * radius + 1;

// Keep the ordinary grey code exact even when the linear Look channels
// need rounding. Alpha is restored after the neighbourhood pass.
pub fn packBlue(rgb: [3]f64, grey: u16) Pixel {
    var out: Pixel = undefined;
    for (rgb, 0..) |v, i| out[i] = @import("warp_probe.zig").quantize(std.math.clamp(v, 0, 1) * 65535);
    out[3] = grey;
    return out;
}

// +1 EV uses a single linear red excess code in the first channel.
pub fn packRed(rgb: [3]f64, grey: u16) Pixel {
    const excess = rgb[0] - @max(11.0 / 16.0, 1.5 * rgb[1], 1.5 * rgb[2]);
    const code = @import("warp_probe.zig").quantize(std.math.clamp(excess, 0, 1) * 65535);
    return .{ code, 0, 0, grey };
}

fn blue(p: Pixel) u8 {
    const r: u32 = p[0];
    const g: u32 = p[1];
    const b: u32 = p[2];
    // Linear blue between 1/4 and 9/16 with little red or green.
    return @intFromBool(b > 16383 and b < 36864 and b > 4 * r and b > 2 * g and 2 * g > 3 * r);
}

fn project(comptime plus: bool, pixels: []const Pixel, i: usize, width: usize, count: usize, samples: usize, decode: *const [65536]f64) u16 {
    const p = pixels[i];
    if (count * (if (plus) @as(usize, 4) else 8) <= samples or p[3] == 0 or p[3] == 65535) return p[3];
    if (plus and p[0] == 0) return p[3];
    // Reflect missing neighbours to keep the opposite Bayer phase.
    const x = i % width;
    const adjacent = [_]usize{
        if (x == 0) i + 1 else i - 1,
        if (x + 1 == width) i - 1 else i + 1,
        if (i < width) i + width else i - width,
        if (i + width >= pixels.len) i - width else i + width,
    };
    var red: f64 = 0;
    for (adjacent) |j| red += @floatFromInt(pixels[j][0]);
    red /= 4 * 65535;
    const coverage = @as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(samples));
    const y = decode[p[3]];
    if (plus) {
        // Lift broad red highlights only. Average the centre with the four
        // adjacent sites, limiting the lift at edges and in darker tones.
        if (y <= 7.0 / 16.0) return p[3];
        const center = @as(f64, @floatFromInt(p[0])) / 65535;
        const lift = @min((center + red) / 16, (y - 7.0 / 16.0) / 8, center / 2);
        return @min(65534, scene.proPhoto(y + @min(1, 4 * coverage - 1) * lift));
    }
    const g = @as(f64, @floatFromInt(p[1])) / 65535;
    const b = @as(f64, @floatFromInt(p[2])) / 65535;
    // Average red across Bayer phases. Fade at both ends of the blue
    // midtones and at the boundary with neutral or green.
    const mix = @min(g - red - 0.125 * (b - red), b - 1.5 * g, b - 0.1875, 0.5625 - b);
    if (mix <= 0) return p[3];
    var detail: f64 = 0;
    for (adjacent) |j| {
        const delta = decode[pixels[j][3]] - y;
        const t = delta / 0.0005;
        const d = 1 + t * t;
        detail += delta / (d * d);
    }
    // In deep blues, ramp in more slowly at the edge of a coloured
    // region. At full strength keep the brighter blues closer to D50.
    const strength = @min(1.0, (coverage - 0.125) * @min(8.0 / 3.0, 16 * (b - 0.1875)));
    const gain = std.math.clamp(0.28125 - 0.375 * b, 0.0625, 0.1875);
    const change = strength * std.math.clamp(mix * gain + detail, 0, mix * 0.5);
    return @max(1, scene.proPhoto(y - change));
}

fn span(position: usize, size: usize) usize {
    return @min(position + radius + 1, size) - (position -| radius);
}

// Count only in-frame samples, including at the corners.
// Only green is overwritten, after saving its membership.
// Red and the original grey code stay immutable through the last row.
pub fn finish(comptime plus: bool, pixels: []Pixel, width: usize, decode: *const [65536]f64) void {
    const height = pixels.len / width;
    std.debug.assert(width <= dng.width and width >= side and height >= side);
    var ring: [side][dng.width]u8 = undefined;
    var columns: [dng.width]u8 = @splat(0);
    for (0..height + radius) |row| {
        const slot = &ring[row % side];
        for (columns[0..width], 0..) |*col, x| {
            if (row >= side) col.* -= slot[x];
            if (row < height) {
                const pixel = pixels[row * width + x];
                slot[x] = if (plus) @intFromBool(pixel[0] != 0) else blue(pixel);
                col.* += slot[x];
            }
        }
        if (row < radius) continue;
        const start = (row - radius) * width;
        const rows = span(row - radius, height);
        var count: usize = 0;
        for (columns[0..radius]) |col| count += col;
        for (start..start + width, 0..) |i, x| {
            if (x > radius) count -= columns[x - radius - 1];
            if (x + radius < width) count += columns[x + radius];
            pixels[i][1] = project(plus, pixels, i, width, count, rows * span(x, width), decode);
        }
    }
    for (pixels) |*p| p.* = .{ p[1], p[1], p[1], 65535 };
}

test "GR III blue support leaves isolated colours and neutral endpoints alone" {
    const area = side * side;
    const colour = packBlue(.{ 0.0625, 0.125, 0.375 }, 19000);
    const grey = packBlue(@splat(0.125), 20600);
    try std.testing.expectEqual(1, blue(colour));
    try std.testing.expectEqual(0, blue(grey));
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    var pixels: [area]Pixel = @splat(colour);
    const i = area / 2;
    try std.testing.expectEqual(colour[3], project(false, &pixels, i, side, area / 8, area, table));
    const full = project(false, &pixels, i, side, area, area, table);
    const partial = project(false, &pixels, i, side, area / 4, area, table);
    const expected = scene.proPhoto(table[colour[3]] - 1536.0 / 65535.0 * (0.28125 - 0.375 * 24576.0 / 65535.0));
    try std.testing.expectEqual(expected, full);
    try std.testing.expect(full < partial and partial < colour[3]);
    try std.testing.expectEqual(full, project(false, &pixels, i, side, (area + 1) / 2, area, table));
    for ([_]Pixel{ grey, .{ 0, 0, 0, 0 }, .{ 0, 8000, 24000, 65535 } }) |sample| {
        pixels[i] = sample;
        try std.testing.expectEqual(sample[3], project(false, &pixels, i, side, area, area, table));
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
        p.* = packBlue(rgb, scene.proPhoto(scene.luminance(rgb)));
    }
    var pixels = original;
    finish(false, &pixels, width, table);
    var changed: usize = 0;
    for (pixels, 0..) |p, i| {
        const x = i % width;
        const y = i / width;
        var count: usize = 0;
        var samples: usize = 0;
        for (y -| radius..@min(y + radius + 1, height)) |row| {
            for (x -| radius..@min(x + radius + 1, width)) |col| {
                count += blue(original[row * width + col]);
                samples += 1;
            }
        }
        const expected = project(false, &original, i, width, count, samples, table);
        try std.testing.expectEqual(Pixel{ expected, expected, expected, 65535 }, p);
        if (expected != original[i][3]) changed += 1;
    }
    try std.testing.expect(changed > 0);
}

test "GR III flat blue stays uniform through edges and corners" {
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    const rgb: [3]f64 = .{ 0, 0.15, 0.375 };
    const colour = packBlue(rgb, scene.proPhoto(scene.luminance(rgb)));
    var pixels: [side * side]Pixel = @splat(colour);
    finish(false, &pixels, side, table);
    const center = pixels[pixels.len / 2];
    try std.testing.expect(center[0] < colour[3]);
    for (pixels) |pixel| try std.testing.expectEqual(center, pixel);
}

test "GR III plus one red support respects luminance, coverage and endpoints" {
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    const area = side * side;
    const rgb: [3]f64 = .{ 0.875, 0.375, 0.125 };
    const red = packRed(rgb, scene.proPhoto(scene.luminance(rgb)));
    var pixels: [area]Pixel = @splat(red);
    const i = area / 2;
    try std.testing.expectEqual(red[3], project(true, &pixels, i, side, area / 4, area, table));
    const full = project(true, &pixels, i, side, area / 2 + 1, area, table);
    const partial = project(true, &pixels, i, side, area / 3, area, table);
    try std.testing.expect(red[3] < partial and partial < full);
    for ([_]u16{ 0, scene.proPhoto(0.375), 65535 }) |code| {
        pixels[i] = packRed(rgb, code);
        try std.testing.expectEqual(code, project(true, &pixels, i, side, area, area, table));
    }
    for ([_][3]f64{ @splat(0.75), .{ 0.6875, 0, 0 }, .{ 0.875, 0, 0.625 } }) |neutral| {
        try std.testing.expectEqual(0, packRed(neutral, red[3])[0]);
    }
    pixels[i] = red;
    finish(true, &pixels, side, table);
    for (pixels) |pixel| try std.testing.expectEqual(Pixel{ full, full, full, 65535 }, pixel);
}
