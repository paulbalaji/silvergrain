// Upright GR III control. Interpolate the active margins before cropping.
const std = @import("std");
const dng = @import("gr3_dng.zig");
const jpeg = @import("gr3_jpeg.zig");
const bayer = @import("bayer.zig");
const Camera = [3]u16;

fn reconstruct(active: []u16, width: usize, height: usize, out: []Camera, neutral: [3]f64) !void {
    for (active) |*code| {
        if (code.* > 16383) return error.InvalidSample;
        code.* = @min(code.*, 16314);
    }
    try bayer.gr3(active, width, height, out, neutral);
    // The directional probe fills only missing channels. Match LibRaw's
    // single-precision scale and truncation for the original RGGB sites.
    const scale: f32 = 65535.0 / (16314.0 - 64.0);
    for (active, out, 0..) |code, *pixel, i| {
        const channel = (i & 1) + ((i / width) & 1);
        pixel[channel] = @intFromFloat(@as(f32, @floatFromInt(code -| 64)) * scale);
    }
}

pub fn cameraFrame(allocator: std.mem.Allocator, input: dng.Input) ![]Camera {
    const raw = try allocator.alloc(u16, dng.sensor_width * dng.sensor_height);
    defer allocator.free(raw);
    try jpeg.decode(input.payload, raw);

    // Both crops move rows to lower addresses. Compact in place so the
    // sensor buffer and one RGB buffer are the only full-frame allocations.
    for (0..dng.active_height) |y| {
        const src = (y + dng.top) * dng.sensor_width + dng.left;
        std.mem.copyForwards(u16, raw[y * dng.active_width ..][0..dng.active_width], raw[src..][0..dng.active_width]);
    }
    const n = dng.active_width * dng.active_height;
    const camera = try allocator.alloc(Camera, n);
    errdefer allocator.free(camera);
    try reconstruct(raw[0..n], dng.active_width, dng.active_height, camera, input.neutral);
    for (0..dng.height) |y| {
        const src = (y + dng.crop_y) * dng.active_width + dng.crop_x;
        std.mem.copyForwards(Camera, camera[y * dng.width ..][0..dng.width], camera[src..][0..dng.width]);
    }
    // The caller frees the whole allocation, including the unused tail.
    return camera;
}

test "GR III preserves measured channels and uses clipped neighbours" {
    var raw = [_]u16{ 63, 64, 65, 255, 1000, 16314, 16383, 67 };
    const neutral = [3]f64{ 0.37, 1, 0.58 };
    var rgb: [8]Camera = undefined;
    try reconstruct(&raw, 4, 2, &rgb, neutral);
    var expected: [8]Camera = undefined;
    try bayer.gr3(&.{ 63, 64, 65, 255, 1000, 16314, 16314, 67 }, 4, 2, &expected, neutral);
    for (&expected, [_]u16{ 0, 0, 4, 770, 3774, 65535, 65535, 12 }, [_]usize{ 0, 1, 0, 1, 1, 2, 1, 2 }) |*pixel, code, c| pixel[c] = code;
    try std.testing.expectEqual(expected, rgb);
    inline for (.{ 0, 16384 }) |invalid| {
        raw[5] = invalid;
        try std.testing.expectError(error.InvalidSample, reconstruct(&raw, 4, 2, &rgb, neutral));
    }
}
