// Experimental neutral Q3 renderer. The only colour inputs are the camera's
// DNG matrices and as-shot neutral. Output is upright linear ProPhoto RGB.
const std = @import("std");
const mosaic = @import("q3_mosaic.zig");
const bayer = @import("bayer.zig");
const dng = @import("dng_warp.zig");
const warp = @import("warp_probe.zig");
const wb = @import("dcp_neutral.zig");
const curve = @import("dcp_curve.zig");

const Camera = [3]u16;
const RGB = [3]f32;
const Matrix = [9]f64;
const width = mosaic.sensor_width;
const height = mosaic.sensor_height;

// A half stop of midtone lift with the shoulder fixed at twice sensor white.
fn tone(_: void, x: f64) f64 {
    if (x <= 0) return 0;
    if (x >= 2) return 1;
    const v = x * @sqrt(2.0);
    const a = v * @sqrt(v);
    const b = 0.5 - 0.25 * x;
    return a / (a + b * b);
}

fn develop(src: RGB, matrix: *const Matrix) RGB {
    var rgb: [3]f64 = undefined;
    for (&rgb, 0..) |*c, i| {
        const row = matrix[3 * i ..][0..3];
        c.* = @max(0, (row[0] * src[0] + row[1] * src[1] + row[2] * src[2]) / 65535);
    }
    const mapped = curve.applyTone(rgb, {}, tone);
    // A conservative chroma reduction around ProPhoto luminance.
    const y = 0.28804 * mapped[0] + 0.71187 * mapped[1] + 0.00009 * mapped[2];
    var out: RGB = undefined;
    for (&out, mapped) |*c, v| c.* = @floatCast(0.875 * v + 0.125 * y);
    return out;
}

fn cameraFrame(allocator: std.mem.Allocator, data: []const u8, rotated: bool, neutral: [3]f64) ![]Camera {
    const frame = try allocator.alloc(Camera, width * height);
    errdefer allocator.free(frame);
    {
        const raw = try mosaic.decode(allocator, data);
        defer allocator.free(raw);
        try bayer.demosaic(raw, width, height, frame, neutral);
    }
    if (!rotated) return frame;

    // Orientation 8. Rotate after interpolation to retain the Bayer phase.
    const upright = try allocator.alloc(Camera, frame.len);
    for (0..height) |y| for (0..width) |x| {
        upright[(width - 1 - x) * height + y] = frame[y * width + x];
    };
    allocator.free(frame);
    return upright;
}

// The caller supplies a disjoint, tightly packed RGB float output. Width
// and height must match the upright crop. Discard output on failure.
pub export fn sg_q3_render(bytes: [*]const u8, len: usize, output: [*]RGB, w: usize, h: usize) c_int {
    var geometry: [17]f64 = undefined;
    if (!dng.sg_q3_geometry(bytes, len, &geometry)) return 1;
    if (w != @as(usize, @intFromFloat(geometry[0])) or h != @as(usize, @intFromFloat(geometry[1]))) return 2;
    const data = bytes[0..len];
    const calibration = dng.q3Calibration(data) catch return 3;
    const matrix = wb.cameraToProPhoto(calibration.profile, calibration.neutral) catch return 4;
    const rotated = h > w;
    const allocator = std.heap.page_allocator;
    const frame = cameraFrame(allocator, data, rotated, calibration.neutral) catch return 5;
    defer allocator.free(frame);

    // The 4 px left crop becomes a 12 px top margin after rotation.
    const top: usize = if (rotated) width - 4 - h else 4;
    const k = [3][4]f64{ geometry[5..9].*, geometry[9..13].*, geometry[13..17].* };
    if (warp.sg_warp_camera(frame.ptr, if (rotated) height else width, if (rotated) width else height, output, 4, top, w, h, geometry[2] + 4, geometry[3] + @as(f64, @floatFromInt(top)), geometry[4], &k, false, rotated) != 0) return 6;
    for (output[0 .. w * h]) |*pixel| pixel.* = develop(pixel.*, &matrix);
    return 0;
}

test "neutral tone is monotone with black and highlight endpoints" {
    const identity: Matrix = .{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    var last: f32 = 0;
    for (0..1025) |i| {
        const v: f32 = @floatFromInt(i * 128);
        const rgb = develop(@splat(v), &identity);
        try std.testing.expect(rgb[0] >= last and rgb[0] <= 1);
        try std.testing.expectEqual(@as(RGB, @splat(rgb[0])), rgb);
        if (i == 0) try std.testing.expectEqual(0, rgb[0]);
        last = rgb[0];
    }
    try std.testing.expectEqual(1, last);
}
