//! Offline ILCE-7M4 probe. Keep the full visible area for both lens paths.
const std = @import("std");
const arw = @import("arw2_input.zig");
const compressed = @import("arw2_decode.zig");
const bayer = @import("bayer.zig");
const output = @import("camera_export.zig");

const Camera = [3]u16;
const stride = arw.sensor_width;
const width = arw.active_width;
const height = arw.sensor_height;

// Remove the twelve trailing columns before interpolation. A zero in
// padding is harmless, but one in the visible mosaic is a defect marker.
fn reconstruct(raw: []u16, pitch: usize, w: usize, pixels: []Camera, neutral: [3]f64, relative: bool) !void {
    if (pitch < w or w < 2 or raw.len % pitch != 0) return error.InvalidDimensions;
    const h = raw.len / pitch;
    const active = raw[0 .. w * h];
    for (0..h) |y| {
        for (raw[y * pitch ..][0..w], active[y * w ..][0..w]) |code, *dest| {
            dest.* = @min(code, arw.white);
        }
    }
    if (relative)
        try bayer.q3(active, w, h, pixels, neutral)
    else
        try bayer.demosaic(active, w, h, pixels, neutral);
    // Restore the RGGB samples in their own channels, with the same
    // single-precision truncation as the independent directional probe.
    const scale: f32 = 65535.0 / @as(f32, @floatFromInt(arw.white - arw.black[0]));
    for (active, pixels, 0..) |sample, *pixel, i| {
        const channel = (i & 1) + ((i / w) & 1);
        const value = @as(f32, @floatFromInt(sample -| arw.black[0])) * scale;
        pixel[channel] = @intFromFloat(@min(65535, value));
    }
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const relative = args.len == 4 and std.mem.eql(u8, args[3], "--relative");
    if (args.len != 3 and !relative) return error.ExpectedArwAndNewOutputDirectory;
    const io = init.io;
    const dir = std.Io.Dir.cwd();
    const allocator = std.heap.page_allocator;
    const bytes = try dir.readFileAlloc(io, args[1], allocator, .limited(128 << 20));
    defer allocator.free(bytes);
    const input = try arw.parse(bytes);
    const pixels = try allocator.alloc(Camera, width * height);
    defer allocator.free(pixels);
    {
        const raw = try allocator.alloc(u16, stride * height);
        defer allocator.free(raw);
        try compressed.decode(input.payload, input.curve, raw);
        try reconstruct(raw, stride, width, pixels, input.neutral, relative);
    }
    const meta = try std.json.Stringify.valueAlloc(arena, .{
        .model = "Sony ILCE-7M4",
        .orientation = 1,
        .width = width,
        .height = height,
        .rawWidth = stride,
        .rawHeight = height,
        .left = 0,
        .top = 0,
        .crop = arw.crop,
        .black = arw.black,
        .white = arw.white,
        .neutral = input.neutral,
        .iso = input.iso,
        .decoder = "silvergrain-arw2",
        .demosaic = if (relative) @as([]const u8, "a7iv-relative") else "a7iv-directional",
    }, .{});
    try output.write(io, dir, args[2], pixels, meta);
}

test "ARW2 preserves measured RGGB codes, clips neighbours and skips padding" {
    const neutral = [3]f64{ 0.4, 1, 0.6 };
    // 516 distinguishes rounding from truncation. For 8196 the f32
    // product is 31729, while f64 truncates to 31728.
    var raw = [_]u16{ 496, 512, 516, 16628, 0, 16383, 1024, 2000, 8196, 0 };
    var pixels: [8]Camera = undefined;
    try reconstruct(&raw, 5, 4, &pixels, neutral, false);
    var expected: [8]Camera = undefined;
    const active = [_]u16{ 496, 512, 516, 16383, 16383, 1024, 2000, 8196 };
    try bayer.demosaic(&active, 4, 2, &expected, neutral);
    for (&expected, [_]usize{ 0, 1, 0, 1, 1, 2, 1, 2 }, [_]u16{ 0, 0, 16, 65535, 65535, 2114, 6144, 31729 }) |*pixel, c, v| pixel[c] = v;
    try std.testing.expectEqual(expected, pixels);
    raw[3] = 0;
    try std.testing.expectError(error.InvalidSample, reconstruct(&raw, 5, 4, &pixels, neutral, false));
}

test {
    _ = arw;
    _ = compressed;
    _ = output;
}

test "ARW2 relative interpolation keeps measured channels fixed" {
    var raw: [12 * 8]u16 = undefined;
    for (&raw, 0..) |*v, i| v.* = @intCast(600 + (i * 281) % 5600);
    var copy = raw;
    var reference: [8 * 8]Camera = undefined;
    var relative: [8 * 8]Camera = undefined;
    const neutral = [3]f64{ 0.4, 1, 0.6 };
    try reconstruct(&raw, 12, 8, &reference, neutral, false);
    try reconstruct(&copy, 12, 8, &relative, neutral, true);
    for (reference, relative, 0..) |a, b, i| {
        const channel = (i % 2) + ((i / 8) % 2);
        try std.testing.expectEqual(a[channel], b[channel]);
    }
    try std.testing.expect(!std.meta.eql(reference, relative));
}
