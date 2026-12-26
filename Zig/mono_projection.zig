//! Adobe Monochrome for linear iPhone DNGs and lossless Sony α7 IV.
//! Keep both projections intact until the spatial pass has read every neighbourhood.
const std = @import("std");
const scene = @import("import_scene.zig");
const profile = @import("profile_render.zig");
const detail = @import("mono_detail.zig");
const box = @import("mono_smooth.zig");
pub const Camera = enum { iphone, a7iv };
const Pixel = [4]u16;

pub fn pack(look: @import("enhanced_profile.zig").Look, response: *const profile.Response, linear: [3]f64) Pixel {
    const mapped = look.map(linear);
    const gray = @import("dcp_map.zig").chartGray(mapped);
    const early = look.finish(@splat(profile.lookup(response, gray)))[0];
    const late = look.finish(@import("dcp_curve.zig").applyTone(mapped, response, profile.lookup));
    return .{ scene.proPhoto(scene.luminance(late)), scene.proPhoto(early), 0, 65535 };
}

fn smooth(value: f64) f64 {
    const t = std.math.clamp(value, 0, 1);
    return t * t * (3 - 2 * t);
}

fn encode(light: f64, original: u16) u16 {
    if (original == 0 or original == 65535) return original;
    const f = (light + 16) / 116;
    const code = scene.proPhoto(if (light > 8) f * f * f else light * (27.0 / 24389.0));
    // A projection crossing black or white must stay next to the boundary.
    // Reverting to the input there introduces a step as exposure changes.
    return std.math.clamp(code, 1, 65534);
}

fn combine(table: []const f64, pixel: Pixel, mean: box.Pair, camera: Camera) u16 {
    const base = pixel[0];
    const hue = table[pixel[1]];
    const contrast = table[pixel[2]];
    return project(base, table[base], hue, contrast, mean, camera);
}

fn project(base: u16, value: f64, hue: f64, contrast: f64, mean: box.Pair, camera: Camera) u16 {
    const light = switch (camera) {
        .iphone => phoneLight(value, hue, contrast, mean),
        .a7iv => sonyLight(value, hue, contrast, mean[0]),
    };
    const proposed = encode(light, base);
    // Fade in code space so clipped plateaus keep their original masks.
    const weight = @as(f64, @floatFromInt(@min(2048, base, 65535 - base))) / 2048;
    const original: f64 = @floatFromInt(base);
    return @import("warp_probe.zig").quantize(original + weight * (@as(f64, @floatFromInt(proposed)) - original));
}

// For a uniform patch, the box means equal the point and local contrast
// is zero. Use the same projection and endpoint protection as finish().
pub fn uniform(pixel: Pixel, camera: Camera) u16 {
    const original = lightness(pixel[0]);
    const hue = lightness(pixel[1]);
    return project(pixel[0], original, hue, hue, .{ original - hue, hue }, camera);
}

fn phoneLight(original: f64, hue: f64, contrast: f64, mean: box.Pair) f64 {
    // Use hue for detail but retain half the broad D50 difference.
    // Trust the darker projection more in shadows. Restore some fine
    // structure where the two projections disagree on local edges.
    const shadow = smooth((50 - mean[1]) / 25);
    const broad = 0.5 * (mean[0] + shadow * @min(0, mean[0]));
    const fine = original - hue - mean[0];
    const shoulder = smooth((hue - 70) / 25) / 16;
    return contrast + (broad + fine / 8) - shoulder;
}

// Most of the broad tone comes from D50. In the shadows use only
// a small fraction of the hue and local contrast changes. Above
// the transition give fine hue differences more weight.
fn sonyLight(original: f64, hue: f64, contrast: f64, mean_difference: f64) f64 {
    const fine = hue - original + mean_difference;
    const texture = contrast - hue;
    const gain = smooth((original - 16) / 28);
    return original + (contrast - original) / 8 + gain * (fine / 2 + 3 * texture / 8);
}

fn reflect(i: usize, size: usize) usize {
    if (i < box.radius) return box.radius - i;
    const pos = i - box.radius;
    return if (pos < size) pos else 2 * (size - 1) - pos;
}

fn lightness(code: usize) f64 {
    const y = std.math.pow(f64, @as(f64, @floatFromInt(code)) / 65535, 461.0 / 256.0);
    return scene.toLab(@splat(y))[0];
}

pub fn finish(allocator: std.mem.Allocator, pixels: []Pixel, width: usize, camera: Camera) !void {
    const height = pixels.len / width;
    if (@min(width, height) <= box.radius or pixels.len % width != 0) return error.InvalidDimensions;
    const table = try allocator.alloc(f64, 65536);
    defer allocator.free(table);
    for (table, 0..) |*l, i| l.* = lightness(i);
    {
        const light = try allocator.alloc(f32, pixels.len);
        defer allocator.free(light);
        for (pixels, light) |p, *v| v.* = @floatCast(table[p[1]]);
        try detail.replayInto(light, width, Codes{ .pixels = pixels });
    }
    const blocks = (height + rows - 1) / rows;
    const parallel = blocks >= detail.max_workers * 2;
    const size = (width + pad) * (@min(height, rows) + pad);
    const buffers = try allocator.alloc(box.Pair, size * (if (parallel) @as(usize, detail.max_workers) else 1));
    defer allocator.free(buffers);
    detail.runRows(blocks, parallel, finishRows, .{ pixels, width, table, buffers, size, camera });
    for (pixels) |*p| p.* = .{ p[2], p[2], p[2], p[3] };
}

// Use the third channel for the intermediate code. Both projections
// remain read-only throughout the two parallel passes.
const Codes = struct {
    pixels: []Pixel,

    pub fn put(self: Codes, i: usize, light: f32) void {
        self.pixels[i][2] = encode(light, self.pixels[i][1]);
    }
};

const rows = 256;
const pad = 2 * box.radius;

fn finishRows(pixels: []Pixel, width: usize, table: []const f64, buffers: []box.Pair, size: usize, camera: Camera, worker: usize, begin: usize, end: usize) void {
    const height = pixels.len / width;
    const stride = width + pad;
    const scratch = buffers[worker * size ..][0..size];
    var first = begin * rows;
    while (first < end * rows) : (first += rows) {
        const count = @min(rows, height - first);
        for (0..count + pad) |y| {
            const row = pixels[reflect(first + y, height) * width ..];
            for (scratch[y * stride ..][0..stride], 0..) |*v, x| {
                const p = &row[reflect(x, width)];
                const hue = table[p[1]];
                v.* = .{ table[p[0]] - hue, hue };
            }
        }
        box.smooth(scratch[0 .. stride * (count + pad)], stride);
        const start = first * width;
        // The next strip still reads the first two channels.
        for (pixels[start..][0 .. count * width], scratch[0 .. count * width]) |*p, mean| {
            p[2] = combine(table, p.*, mean, camera);
        }
    }
}

test "Monochrome keeps the clipping mask without jumping back to the input" {
    try std.testing.expectEqual(0, encode(1, 0));
    try std.testing.expectEqual(1, encode(-0.01, 677));
    try std.testing.expectEqual(65534, encode(100.01, 65000));
    try std.testing.expectEqual(65535, encode(99, 65535));
}

test "phone monochrome keeps flat midtones and eases bright greys" {
    const width = 65;
    for ([_]u16{ 0, 1, 20000, 35000, 60000, 65534, 65535 }) |code| {
        var frame: [width * 67]Pixel = @splat(.{ code, code, 0, 513 });
        try finish(std.testing.allocator, &frame, width, .iphone);
        const result = frame[0][0];
        if (code == 60000) {
            try std.testing.expect(result < code and result > code - 64);
        } else try std.testing.expectEqual(code, result);
        for (frame) |p| try std.testing.expectEqual(Pixel{ result, result, result, 513 }, p);
    }
}

test "monochrome preserves endpoints and a rising ramp across the last partial strip" {
    const width = 67;
    var frame: [width * (rows * detail.max_workers * 2 + 1)]Pixel = undefined;
    for ([_]Camera{ .iphone, .a7iv }) |camera| {
        for (&frame, 0..) |*p, i| {
            const x = i % width;
            const code: u16 = @intCast(x * 65535 / (width - 1));
            p.* = .{ code, code +| 1000, 0, 211 };
        }
        try finish(std.testing.allocator, &frame, width, camera);
        for (frame, 0..) |p, i| {
            const x = i % width;
            try std.testing.expectEqual(Pixel{ p[0], p[0], p[0], 211 }, p);
            if (x == 0) try std.testing.expectEqual(0, p[0]) else try std.testing.expect(p[0] > frame[i - 1][0]);
            if (x == width - 1) try std.testing.expectEqual(65535, p[0]);
            try std.testing.expectEqual(frame[x], p);
        }
    }
}

test "lossless Sony separates broad tone, fine hue and local contrast" {
    // Flat hue offset, fine offset and contrast in isolation.
    try std.testing.expectEqual(51, sonyLight(50, 58, 58, -8));
    try std.testing.expectEqual(55, sonyLight(50, 58, 58, 0));
    try std.testing.expectEqual(54, sonyLight(50, 50, 58, 0));
    try std.testing.expectEqual(11, sonyLight(10, 18, 18, 0));
    try std.testing.expectEqual(33, sonyLight(30, 38, 38, 0));
}

test "phone monochrome does not reverse a one-code grey step" {
    const width = 65;
    var frame: [width * 65]Pixel = undefined;
    for (&frame, 0..) |*p, i| {
        const code: u16 = if (i % width < 32) 60000 else 60001;
        p.* = .{ code, code, 0, 65535 };
    }
    try finish(std.testing.allocator, &frame, width, .iphone);
    for (0..65) |y| try std.testing.expect(frame[y * width + 31][0] <= frame[y * width + 32][0]);
}
