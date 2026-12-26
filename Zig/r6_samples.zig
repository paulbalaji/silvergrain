//! Input to the offline ISO 100 R6 Mark III detail calibration.
const std = @import("std");
const camera = @import("r6_camera.zig");
const mosaic = @import("r6_mosaic.zig");
const cr3 = @import("r6_cr3.zig");
const crx = @import("r6_crx.zig");

export fn sg_r6_samples(bytes: [*]const u8, len: usize, output: [*]u16, count: usize, wide: *bool) bool {
    if (count != camera.width * camera.height) return false;
    const file = cr3.read(bytes[0..len]) catch return false;
    if (file.cal.levels != .base or file.cal.rotated) return false;
    const allocator = std.heap.page_allocator;
    const samples = crx.decode(allocator, file.planes) catch return false;
    defer allocator.free(samples);

    // ActiveArea starts at (162,98). The ten-pixel inset retains red at (0,0).
    for (0..camera.height) |y| {
        const start = (y + 108) * mosaic.sensor_width + 172;
        @memcpy(output[y * camera.width ..][0..camera.width], samples[start..][0..camera.width]);
    }
    wide.* = file.geometry.wide;
    return true;
}

test "reject unrelated bytes or wrong size before writing samples" {
    var sample: u16 = 37;
    var wide = true;
    try std.testing.expect(!sg_r6_samples("cr3", 3, @ptrCast(&sample), 1, &wide));
    try std.testing.expect(!sg_r6_samples("cr3", 3, @ptrCast(&sample), camera.width * camera.height, &wide));
    try std.testing.expectEqual(@as(u16, 37), sample);
    try std.testing.expect(wide);
}
