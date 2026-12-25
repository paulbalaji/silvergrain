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
    return compose(base, lab, shift, strength);
}

fn compose(base: RGB, lab: [3]f64, shift: f64, strength: f64) RGB {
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
    for (base, 0..) |*dst, i| {
        dst.* = mix(table, dst.*, pixels[i][0..3].*, detailSum(pixels, width, i), strength * headroom(camera, width, i));
    }
    for (pixels, base) |*pixel, rgb| pixel[0..3].* = rgb;
}

fn detailSum(pixels: []const [4]u16, width: usize, i: usize) f64 {
    const x = i % width;
    const centre = light(pixels[i][0..3].*);
    var sum: f64 = 0;
    if (x != 0) sum += detail(light(pixels[i - 1][0..3].*) - centre);
    if (x + 1 < width) sum += detail(light(pixels[i + 1][0..3].*) - centre);
    if (i >= width) sum += detail(light(pixels[i - width][0..3].*) - centre);
    if (i + width < pixels.len) sum += detail(light(pixels[i + width][0..3].*) - centre);
    return sum;
}

// Smooth scenes have broad areas close to white. Use a wider neighbourhood
// than the textured pass, with the same rejection across strong sensor edges.
fn wideHeadroom(camera: []const RGB, width: usize, i: usize) f64 {
    const low = weakest(camera[i]);
    // Each weighted step is bounded by 2048, even at a crop boundary.
    if (low <= 14336) return 1;
    if (low >= 47104) return 0;
    const height = camera.len / width;
    const x = i % width;
    const y = i / width;
    var delta: f64 = 0;
    for (0..7) |v| {
        const row = @min((y + v) -| 3, height - 1) * width;
        for (0..7) |u| {
            const j = row + @min((x + u) -| 3, width - 1);
            const step = weakest(camera[j]) - low;
            delta += step * @max(0, 1 - @abs(step) / 8192);
        }
    }
    return std.math.clamp((45056 - (low + delta / 49)) / 28672, 0, 1);
}

fn highlight(table: *const [65536]f64, pixels: []const [4]u16, base: []const RGB, width: usize, i: usize, sum: f64, strength: f64) RGB {
    const first = base[i];
    const second = pixels[i][0..3].*;
    if (strength == 0 or @min(first[0], first[1], first[2]) == 0 or endpoint(second)) return first;
    const old = scene.toLab(sdr.decodePixel(table, first));
    // Strongly saturated edges lose colour when the two estimates
    // disagree. Fade out over C* 32 to 48 using squared chroma.
    const c2 = old[1] * old[1] + old[2] * old[2];
    if (c2 >= 2304) return first;
    const saturation = @min(1, (2304 - c2) / 1280);
    var lab = scene.toLab(sdr.decodePixel(table, second));
    const level = light(first);
    // Suppress small lightness changes in the shadows without weakening
    // the response in the highlights.
    const mid = 0.25 + 0.75 * std.math.clamp((level - 8192) / 8192, 0, 1);
    const delta = mid * (lab[0] - old[0]);
    const weight = @max(@min(1, delta * delta), std.math.clamp((level - 24576) / 12288, 0, 1));
    lab[0] = old[0] + weight * delta;

    const x = i % width;
    var chroma = [2]f64{ 0, 0 };
    for ([_]usize{
        if (i >= width) i - width else i,
        if (i + width < base.len) i + width else i,
        if (x == 0) i else i - 1,
        if (x + 1 == width) i else i + 1,
    }) |j| {
        if (i == j) continue;
        // The chroma weight peaks at one Lab unit. Leave flat colour
        // and strong colour boundaries alone.
        const neighbour = scene.toLab(sdr.decodePixel(table, base[j]));
        const a = neighbour[1] - old[1];
        const b = neighbour[2] - old[2];
        const r = a * a + b * b;
        const gain = 0.125 * r / ((1 + r) * (1 + r));
        chroma[0] += gain * a;
        chroma[1] += gain * b;
    }
    for (1..3) |k| {
        const adjusted = old[k] + 0.25 * (lab[k] - old[k]) + chroma[k - 1];
        lab[k] = old[k] + (0.5 + 0.5 * weight) * (adjusted - old[k]);
    }
    const high = @max(0, (level - 49152) / 16384);
    const shift = weight * (10 * high - 2) * sum / 64;
    const fade = 1 - 0.375 * std.math.clamp((level - 40960) / 16384, 0, 1);
    return compose(first, lab, shift, strength * saturation * fade);
}

// Both import estimates supply neighbours. Reuse the second camera
// filter's scratch buffer for RGB16 until the entire crop is complete.
pub fn finishHighlights(allocator: std.mem.Allocator, pixels: [][4]u16, base: []const RGB, camera: []const RGB, scratch: []RGB, width: usize, texture: f64) !void {
    const table = try allocator.create([65536]f64);
    defer allocator.destroy(table);
    sdr.decodeTable(table);
    for (scratch, 0..) |*dst, i| {
        const sum = detailSum(pixels, width, i);
        dst.* = highlight(table, pixels, base, width, i, sum, wideHeadroom(camera, width, i));
        // Crossfade over the existing shadow transition so the first
        // resolved shadow pairs do not switch off highlight recovery.
        if (texture > 0) {
            const textured = mix(table, base[i], pixels[i][0..3].*, sum, headroom(camera, width, i));
            for (dst, textured) |*channel, target| {
                const start: f64 = @floatFromInt(channel.*);
                const end: f64 = @floatFromInt(target);
                channel.* = quantize(start + texture * (end - start));
            }
        }
    }
    for (pixels, scratch) |*pixel, rgb| pixel[0..3].* = rgb;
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

test "5D IV smooth import averages only similar sensor levels and extends the crop" {
    const camera = [_]RGB{ .{ 65535, 30720, 65535 }, @splat(34816), @splat(65535) };
    // One middle column contributes a 4096-code step at half weight.
    try testing.expectApproxEqAbs((14336.0 - 2048.0 / 7.0) / 28672.0, wideHeadroom(&camera, 3, 0), 1e-12);
    try testing.expectEqual(0, wideHeadroom(&camera, 3, 2));
    const column = [_]RGB{ @splat(14336), @splat(16384), @splat(47104) };
    try testing.expectEqual(1, wideHeadroom(&column, 1, 0));
    try testing.expectEqual(0, wideHeadroom(&column, 1, 2));
}

test "5D IV smooth import keeps endpoints and alpha, fading recovered white" {
    const white: RGB = @splat(65535);
    const black = RGB{ 0, 5000, 6000 };
    const base = [_]RGB{ white, white, black, white, @splat(32768) };
    const camera = [_]RGB{ @splat(1024), white, @splat(1024), @splat(1024), @splat(1024) };
    var pixels: [5][4]u16 = @splat(.{ 64511, 64511, 64511, 23 });
    pixels[3][1] = 0;
    pixels[4][2] = 65535;
    var scratch: [5]RGB = undefined;
    try finishHighlights(testing.allocator, &pixels, &base, &camera, &scratch, 5, 0);
    try testing.expectEqual([4]u16{ 64895, 64895, 64895, 23 }, pixels[0]);
    for (pixels[1..], base[1..]) |pixel, original| {
        try testing.expectEqual(original, pixel[0..3].*);
        try testing.expectEqual(23, pixel[3]);
    }
}

test "5D IV bright imports crossfade across the shadow texture interval" {
    const base = [_]RGB{@splat(65535)};
    const camera = [_]RGB{@splat(1024)};
    var scratch: [1]RGB = undefined;
    for ([_]f64{ 0, 0.00006, 0.5, 1 }, [_]u16{ 64895, 64895, 64703, 64511 }) |strength, expected| {
        var pixels = [_][4]u16{.{ 64511, 64511, 64511, 37 }};
        try finishHighlights(testing.allocator, &pixels, &base, &camera, &scratch, 1, strength);
        try testing.expectEqual([4]u16{ expected, expected, expected, 37 }, pixels[0]);
    }
}

test "5D IV smooth import uses the original chroma cross and protects saturated colour" {
    const camera: [4]RGB = @splat(@splat(1024));
    const base = [_]RGB{ .{ 20180, 20000, 20000 }, @splat(20000), .{ 20000, 20140, 20000 }, .{ 49000, 5000, 5000 } };
    var pixels = [_][4]u16{ .{ 20300, 20100, 20100, 17 }, .{ 20550, 20200, 21000, 19 }, .{ 20600, 20200, 20600, 23 }, .{ 50000, 6000, 6000, 29 } };
    var scratch: [4]RGB = undefined;
    try finishHighlights(testing.allocator, &pixels, &base, &camera, &scratch, 4, 0);
    try testing.expectEqual([4]u16{ 20119, 20063, 20186, 19 }, pixels[1]);
    try testing.expectEqual([4]u16{ 49000, 5000, 5000, 29 }, pixels[3]);
}
