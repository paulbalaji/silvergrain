//! Combine two upright ISO 100 5D Mark IV imports after sharpening.
const std = @import("std");
const sdr = @import("sdr_profile.zig");
const scene = @import("import_scene.zig");
const quantize = @import("warp_probe.zig").quantize;
const RGB = [3]u16;

fn light(rgb: RGB) f64 {
    const sum: f64 = @floatFromInt(rgb[0] + 3 * @as(u32, rgb[1]));
    return sum / 4;
}

fn endpoint(rgb: RGB) bool {
    return @min(rgb[0], rgb[1], rgb[2]) == 0 or @max(rgb[0], rgb[1], rgb[2]) == 65535;
}

// Taper the four-neighbour correction to zero at a 256-code step.
// Each neighbour contributes at most 64 codes before scaling.
fn detail(delta: f64) f64 {
    return delta * @max(0, 1 - @abs(delta) / 256);
}

fn mix(table: *const [65536]f64, base: RGB, sharp: RGB, sum: f64, strength: f64) RGB {
    if (@min(base[0], base[1], base[2]) == 0 or endpoint(sharp) or strength == 0) return base;
    const level = light(base);
    const high = @max(0, (level - 49152) / 16384);
    // Take the second pass's L* and half its chroma correction.
    // Restore more of the first pass's colour near white.
    const old = scene.toLab(sdr.decodePixel(table, base));
    var lab = scene.toLab(sdr.decodePixel(table, sharp));
    for (1..3) |i| lab[i] = old[i] + (0.5 - 0.25 * high) * (lab[i] - old[i]);
    // Boost weak midtone texture and damp it at the shoulder.
    const mid = std.math.clamp(level / 32768, 0.5, 1);
    const shift = (13 * high - 5 * mid) * sum / 64;
    var out: RGB = undefined;
    for (scene.fromLab(lab), base, &out) |channel, original, *target| {
        const value: f64 = @floatFromInt(scene.proPhoto(channel));
        if (value == 0 or value == 65535) return base;
        const start: f64 = @floatFromInt(original);
        const code = start + strength * (value + shift - start);
        if (code <= 0.5 or code > 65534.5) return base;
        target.* = quantize(code);
    }
    return out;
}

fn weakest(sensor: RGB) f64 {
    return @floatFromInt(@min(sensor[0], sensor[1], sensor[2]));
}

// A white import code can still have headroom in the camera. Average
// the weakest plane across a five-pixel cross to avoid hard steps near
// saturation. Give less weight to neighbours across large sensor edges.
fn headroom(camera: []const RGB, width: usize, i: usize) f64 {
    const low = weakest(camera[i]);
    // A single neighbour moves the average by at most 2048 / 5 codes.
    if (low <= 30720) return 1;
    if (low >= 43008) return 0;
    const x = i % width;
    var delta: f64 = 0;
    for ([_]usize{
        if (x == 0) i else i - 1,
        if (x + 1 == width) i else i + 1,
        if (i >= width) i - width else i,
        if (i + width < camera.len) i + width else i,
    }) |j| {
        const step = weakest(camera[j]) - low;
        delta += step * @max(0, 1 - @abs(step) / 8192);
    }
    return std.math.clamp((40960 - (low + delta / 5)) / 8192, 0, 1);
}

// Keep the complete sharpened neighbourhood immutable until the last row.
// Reuse the first import's buffer for the result. Replicate crop edges.
pub fn finish(allocator: std.mem.Allocator, pixels: [][4]u16, base: []RGB, camera: []const RGB, width: usize, strength: f64) !void {
    const table = try allocator.create([65536]f64);
    defer allocator.destroy(table);
    sdr.decodeTable(table);
    for (pixels, base, 0..) |pixel, *dst, i| {
        const x = i % width;
        const rgb = pixel[0..3].*;
        const centre = light(rgb);
        var sum: f64 = 0;
        if (x != 0) sum += detail(light(pixels[i - 1][0..3].*) - centre);
        if (x + 1 < width) sum += detail(light(pixels[i + 1][0..3].*) - centre);
        if (i >= width) sum += detail(light(pixels[i - width][0..3].*) - centre);
        if (i + width < pixels.len) sum += detail(light(pixels[i + width][0..3].*) - centre);
        dst.* = mix(table, dst.*, rgb, sum, strength * headroom(camera, width, i));
    }
    for (pixels, base) |*pixel, rgb| pixel[0..3].* = rgb;
}

const testing = std.testing;

test "5D IV import detail reads the original cross and replicates crop edges" {
    var base: [9]RGB = @splat(@splat(32768));
    var pixels: [9][4]u16 = @splat(.{ 32768, 32768, 32768, 65535 });
    pixels[4] = .{ 32896, 32896, 32896, 65535 };
    const camera: [9]RGB = @splat(@splat(32768));
    try finish(testing.allocator, &pixels, &base, &camera, 3, 1);
    try testing.expectEqual([4]u16{ 32916, 32916, 32916, 65535 }, pixels[4]);
    for ([_]usize{ 1, 3, 5, 7 }) |i| try testing.expectEqual([4]u16{ 32763, 32763, 32763, 65535 }, pixels[i]);
    for ([_]usize{ 0, 2, 6, 8 }) |i| try testing.expectEqual([4]u16{ 32768, 32768, 32768, 65535 }, pixels[i]);
    try testing.expectEqual(0, detail(256));
    try testing.expectEqual(0, detail(-65535));
}

test "5D IV import preserves black and rejects new endpoints" {
    const table = try testing.allocator.create([65536]f64);
    defer testing.allocator.destroy(table);
    sdr.decodeTable(table);
    const grey: RGB = @splat(32768);
    const hi: RGB = @splat(65534);
    for ([_]u16{ 0, 65535 }) |limit| {
        for (0..3) |i| {
            var clipped = grey;
            clipped[i] = limit;
            if (limit == 0) try testing.expectEqual(clipped, mix(table, clipped, grey, 128, 1));
            try testing.expectEqual(grey, mix(table, grey, clipped, -128, 1));
        }
    }
    const dark: RGB = @splat(4096);
    try testing.expectEqual(@as(RGB, @splat(4106)), mix(table, dark, dark, -256, 1));
    try testing.expectEqual(grey, mix(table, grey, hi, -256, 1));
    try testing.expectEqual(hi, mix(table, hi, grey, 0, 0));
    try testing.expectEqual(@as(RGB, @splat(32778)), mix(table, grey, grey, -256, 0.5));
    try testing.expectEqual(@as(RGB, @splat(65502)), mix(table, hi, hi, -256, 1));
}

test "5D IV import recovers white only with camera headroom" {
    for ([_]u16{ 32768, 36864, 40960 }, [_]u16{ 64511, 65023, 65535 }) |low, expected| {
        var pixels = [_][4]u16{.{ 64511, 64511, 64511, 123 }};
        var base = [_]RGB{@splat(65535)};
        const camera = [_]RGB{.{ 65535, low, 65535 }};
        try finish(testing.allocator, &pixels, &base, &camera, 1, 1);
        try testing.expectEqual([4]u16{ expected, expected, expected, 123 }, pixels[0]);
    }
    const camera = [_]RGB{ .{ 32768, 65535, 65535 }, .{ 65535, 36864, 65535 }, @splat(65535), @splat(65535) };
    try testing.expectApproxEqAbs(0.95, headroom(&camera, 2, 0), 1e-12);
    try testing.expectApproxEqAbs(0.55, headroom(&camera, 2, 1), 1e-12);
}
