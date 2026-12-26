// GR III camera RGB. Interpolate the active margins in sensor coordinates.
const std = @import("std");
const dng = @import("gr3_dng.zig");
const jpeg = @import("gr3_jpeg.zig");
const bayer = @import("bayer.zig");
const Camera = [3]u16;
pub const Interpolation = enum { directional, edge_green, profile };

fn reconstruct(active: []u16, width: usize, height: usize, out: []Camera, neutral: [3]f64, black: u16, white: u16, interpolation: Interpolation) !void {
    for (active) |*code| {
        if (code.* > 16383) return error.InvalidSample;
        code.* = @min(code.*, white);
    }
    // Specialize the Bayer kernel for the same pairs accepted by the parser.
    demosaic: {
        inline for (dng.levels) |pair| {
            if (black == pair[0] and white == pair[1]) {
                switch (interpolation) {
                    .directional => try bayer.gr3(active, width, height, out, neutral, pair[0], pair[1]),
                    inline else => |mode| try bayer.gr3EdgeGreen(active, width, height, out, neutral, pair[0], pair[1], mode == .profile),
                }
                break :demosaic;
            }
        }
        return error.UnsupportedDng;
    }
    // The directional probe fills only missing channels. Match LibRaw's
    // single-precision scale and truncation for the original RGGB sites.
    const scale: f32 = 65535.0 / @as(f32, @floatFromInt(white - black));
    for (active, out, 0..) |code, *pixel, i| {
        const channel = (i & 1) + ((i / width) & 1);
        pixel[channel] = @intFromFloat(@as(f32, @floatFromInt(code -| black)) * scale);
    }
}

fn activeFrame(allocator: std.mem.Allocator, input: dng.Input, interpolation: Interpolation) ![]Camera {
    const raw = try allocator.alloc(u16, dng.sensor_width * dng.sensor_height);
    defer allocator.free(raw);
    try jpeg.decode(input.payload, raw);

    // Compact the active area in place. Release the sensor buffer before
    // allocating a rotated RGB frame.
    for (0..dng.active_height) |y| {
        const src = (y + dng.top) * dng.sensor_width + dng.left;
        std.mem.copyForwards(u16, raw[y * dng.active_width ..][0..dng.active_width], raw[src..][0..dng.active_width]);
    }
    const n = dng.active_width * dng.active_height;
    const camera = try allocator.alloc(Camera, n);
    errdefer allocator.free(camera);
    try reconstruct(raw[0..n], dng.active_width, dng.active_height, camera, input.neutral, input.black, input.white, interpolation);
    return camera;
}

fn crop(active: []const Camera, stride: usize, out: []Camera, width: usize, height: usize, orientation: u16) void {
    for (0..height) |y| {
        const src = (y + dng.crop_y) * stride + dng.crop_x;
        const row = active[src..][0..width];
        if (orientation == 8) {
            for (row, 0..) |pixel, x| out[(width - 1 - x) * height + y] = pixel;
        } else {
            std.mem.copyForwards(Camera, out[y * width ..][0..width], row);
        }
    }
}

pub fn cameraFrame(allocator: std.mem.Allocator, input: dng.Input, interpolation: Interpolation) ![]Camera {
    const camera = try activeFrame(allocator, input, interpolation);
    // Both portrait tags share the orientation 8 sampling grid and Bayer
    // phase. The caller reverses orientation 6 after all strip filters.
    if (input.orientation == 8 or input.orientation == 6) {
        defer allocator.free(camera);
        const upright = try allocator.alloc(Camera, dng.width * dng.height);
        crop(camera, dng.active_width, upright, dng.width, dng.height, 8);
        return upright;
    }
    // Preserve the in-place crop. The caller frees the whole allocation.
    crop(camera, dng.active_width, camera, dng.width, dng.height, input.orientation);
    return camera;
}

test "GR III preserves measured channels and uses clipped neighbours" {
    var raw = [_]u16{ 63, 64, 65, 255, 1000, 16314, 16383, 67 };
    const neutral = [3]f64{ 0.37, 1, 0.58 };
    var rgb: [8]Camera = undefined;
    try reconstruct(&raw, 4, 2, &rgb, neutral, 64, 16314, .directional);
    var expected: [8]Camera = undefined;
    try bayer.gr3(&.{ 63, 64, 65, 255, 1000, 16314, 16314, 67 }, 4, 2, &expected, neutral, 64, 16314);
    for (&expected, [_]u16{ 0, 0, 4, 770, 3774, 65535, 65535, 12 }, [_]usize{ 0, 1, 0, 1, 1, 2, 1, 2 }) |*pixel, code, c| pixel[c] = code;
    try std.testing.expectEqual(expected, rgb);
    raw[5] = 16384;
    try std.testing.expectError(error.InvalidSample, reconstruct(&raw, 4, 2, &rgb, neutral, 64, 16314, .directional));
}

test "GR III measured sites use the declared levels and truncate after scaling" {
    const neutral = [3]f64{ 0.37, 1, 0.58 };
    var rgb: [4]Camera = undefined;
    for (dng.levels) |pair| {
        const black, const white = pair;
        var raw = [_]u16{ black - 1, black + 1000, white - 1, 16383 };
        try reconstruct(&raw, 2, 2, &rgb, neutral, black, white, .directional);
        try std.testing.expectEqual(white, raw[3]);
        try std.testing.expectEqual(0, rgb[0][0]);
        try std.testing.expectEqual(65535000 / @as(u32, white - black), rgb[1][1]);
        try std.testing.expectEqual(65530, rgb[2][1]);
        try std.testing.expectEqual(65535, rgb[3][2]);
    }
    // Float32 scaling rounds up to 3866 before truncation. Integer division gives 3865.
    var raw = [_]u16{ 128, 1079, 128, 128 };
    try reconstruct(&raw, 2, 2, &rgb, neutral, 128, 16249, .directional);
    try std.testing.expectEqual(3866, rgb[1][1]);
    try std.testing.expectError(error.UnsupportedDng, reconstruct(&raw, 2, 2, &rgb, neutral, 64, 15355, .directional));
}

test "GR III crops in active coordinates before turning orientation 8 counterclockwise" {
    var active: [16 * 14]Camera = undefined;
    for (&active, 0..) |*pixel, i| pixel.* = .{ @intCast(i), 1, 2 };
    var upright: [6]Camera = undefined;
    crop(&active, 16, &upright, 3, 2, 8);
    for (upright, [_]u16{ 204, 220, 203, 219, 202, 218 }) |pixel, i|
        try std.testing.expectEqual(Camera{ i, 1, 2 }, pixel);
    crop(&active, 16, &active, 3, 2, 1);
    for (active[0..6], [_]u16{ 202, 203, 204, 218, 219, 220 }) |pixel, i|
        try std.testing.expectEqual(Camera{ i, 1, 2 }, pixel);
}

test "GR III below-black zeros in a blue row remain zero at the measured sites" {
    var raw = [_]u16{ 272, 252, 232, 213, 1702, 0, 2291, 0 };
    var rgb: [8]Camera = undefined;
    try reconstruct(&raw, 4, 2, &rgb, .{ 0.37, 1, 0.58 }, 128, 16249, .directional);
    for ([_]usize{ 5, 7 }) |i| try std.testing.expectEqual(0, rgb[i][2]);
    try std.testing.expect(rgb[6][1] > 0);
}

test "GR III edge interpolation blends missing green and retains measured sites" {
    var raw: [64]u16 = @splat(4064);
    raw[36] = 6064;
    const neutral = [3]f64{ 0.5, 1, 0.625 };
    var directional: [64]Camera = undefined;
    var blended: [64]Camera = undefined;
    try reconstruct(&raw, 8, 8, &directional, neutral, 64, 16314, .directional);
    try reconstruct(&raw, 8, 8, &blended, neutral, 64, 16314, .edge_green);
    try std.testing.expectEqual(directional[36], blended[36]);

    // Both axes have identical curvature. Only the green gradient changes.
    raw[28] = 3064;
    raw[35] = 3064;
    raw[37] = 5064;
    raw[44] = 5064;
    try reconstruct(&raw, 8, 8, &directional, neutral, 64, 16314, .directional);
    try reconstruct(&raw, 8, 8, &blended, neutral, 64, 16314, .edge_green);
    try std.testing.expectEqual(20165, directional[36][1]);
    try std.testing.expectEqual(17478, blended[36][1]);
    try std.testing.expectEqual(24197, blended[36][0]);
    for (directional, blended, 0..) |a, b, i| {
        const c = (i & 1) + ((i / 8) & 1);
        try std.testing.expectEqual(a[c], b[c]);
    }
}

test "GR III edge interpolation keeps measured channels and directional green at clipped red and blue sites" {
    const neutral = [3]f64{ 0.5, 1, 0.625 };
    for (dng.levels) |pair| {
        const black, const white = pair;
        var raw: [100]u16 = undefined;
        for (&raw, 0..) |*sample, i| sample.* = black + @as(u16, @intCast((i * 359) % 8000));
        raw[22] = 16383;
        raw[77] = white;
        var directional: [100]Camera = undefined;
        var blended: [100]Camera = undefined;
        var original = raw;
        try reconstruct(&raw, 10, 10, &directional, neutral, black, white, .directional);
        try reconstruct(&original, 10, 10, &blended, neutral, black, white, .edge_green);
        for (directional, blended, 0..) |a, b, i| {
            const channel = (i & 1) + ((i / 10) & 1);
            try std.testing.expectEqual(a[channel], b[channel]);
        }
        try std.testing.expectEqual(directional[22][1], blended[22][1]);
        try std.testing.expectEqual(directional[77][1], blended[77][1]);
        try std.testing.expect(directional[44][1] != blended[44][1]);
    }
}

test "GR III profile adjusts flat red impulses with colour and shadow fades" {
    const neutral = [3]f64{ 0.25, 1, 0.25 };
    // Signals above black. With equal axes the edge estimate adds half
    // the impulse to green. At neutral 1/4 the profile adds the full
    // impulse, halfway back for a 2:1 mismatch or a red code of 512.
    const Case = struct { green: u16, background: u16, centre: u16, edge: u16, profile: u16 };
    for ([_]Case{
        .{ .green = 4000, .background = 800, .centre = 1000, .edge = 4100, .profile = 4200 },
        .{ .green = 2000, .background = 800, .centre = 1000, .edge = 2100, .profile = 2150 },
        .{ .green = 508, .background = 191, .centre = 127, .edge = 476, .profile = 460 },
    }) |case| {
        var raw: [64]u16 = undefined;
        for (&raw, 0..) |*sample, i| sample.* = 64 + if ((i ^ (i / 8)) & 1 == 0) case.background else case.green;
        raw[36] = 64 + case.centre; // Red
        raw[27] = 64 + case.centre; // Blue
        var edge: [64]Camera = undefined;
        var profile: [64]Camera = undefined;
        try reconstruct(&raw, 8, 8, &edge, neutral, 64, 16314, .edge_green);
        try reconstruct(&raw, 8, 8, &profile, neutral, 64, 16314, .profile);
        const baseline = (@as(u32, case.edge) * 65535 + 8125) / 16250;
        try std.testing.expectEqual(baseline, edge[36][1]);
        try std.testing.expectEqual(baseline, profile[27][1]);
        try std.testing.expectEqual((@as(u32, case.profile) * 65535 + 8125) / 16250, profile[36][1]);
        for (edge, profile, 0..) |a, b, i| {
            const channel = (i & 1) + ((i / 8) & 1);
            try std.testing.expectEqual(a[channel], b[channel]);
        }
    }
}
