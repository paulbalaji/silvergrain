//! Offline EOS 5D Mark IV Color features in visible sensor order.
const std = @import("std");
const cr2 = @import("cr2_ifd.zig");
const frame = @import("cr2_frame.zig");
const render = @import("cr2_render.zig");
const samples = cr2.width * cr2.height;
const Metadata = extern struct {
    neutral: [3]f64,
    black: [4]u16, // Packed RGGB, including both measured green levels.
    iso: u16,
    orientation: u16,
};

/// out_len counts f32 samples, four per 2x2 cell. Orientation describes
/// the upright TIFF. The output stays on the original sensor grid.
export fn sg_canon_color_crop(bytes: ?[*]const u8, len: usize, out: ?[*]f32, out_len: usize, meta: ?*Metadata) c_int {
    if (out == null or out_len != samples or meta == null) return 2;
    const data = bytes orelse return 1;
    if (len > 256 << 20) return 1;
    const input = cr2.parse(data[0..len]) catch return 1;
    if (input.iso < 2500 or input.iso > 8000) return 9;
    const allocator = std.heap.page_allocator;
    const sensor = render.decode(allocator, input) catch |err| return if (err == error.OutOfMemory) 5 else 1;
    defer allocator.free(sensor);

    // Measure the masked margin before cropping or subtracting black.
    const rows = sensor[cr2.top * cr2.sensor_width ..];
    const levels = frame.blackLevels(rows, cr2.sensor_width, cr2.left) catch return 9;
    if (std.mem.min(u16, &levels) < 2047) return 9;
    const info = Metadata{
        .neutral = input.neutral,
        .black = .{ levels[0], levels[1], levels[3], levels[2] },
        .iso = input.iso,
        .orientation = input.orientation,
    };
    const start = cr2.crop_y * cr2.sensor_width + cr2.left + cr2.crop_x;
    pack(rows[start..], cr2.sensor_width, cr2.width, info, out.?[0..samples]);
    meta.?.* = info;
    return 0;
}

// Match the signed camera scale in cr2_noise before interpolation, in
// units of sensor white. Retain negative noise and values above one.
fn pack(src: []const u16, stride: usize, width: usize, info: Metadata, out: []f32) void {
    const span: f64 = @floatFromInt(cr2.white - std.mem.min(u16, &info.black));
    const offsets = [_]usize{ 0, 1, stride, stride + 1 };
    var scale: [4]f64 = undefined;
    inline for (0..4) |p| scale[p] = 1 / (span * info.neutral[p / 2 + p % 2]);
    for (0..out.len / (2 * width)) |y| {
        for (0..width / 2) |x| {
            const start = 2 * (y * stride + x);
            const cell = 2 * y * width + 4 * x;
            inline for (0..4) |p| {
                const value: f64 = @floatFromInt(@as(i32, src[start + offsets[p]]) - info.black[p]);
                out[cell + p] = @floatCast(value * scale[p]);
            }
        }
    }
}

test "5D IV sensor cells keep signed black residuals, both greens and headroom" {
    const info = Metadata{
        .neutral = .{ 0.5, 1, 0.25 },
        .black = .{ 2048, 2047, 2048, 2047 },
        .iso = 6400,
        .orientation = 8,
    };
    // Retain sensor orientation and skip the padding past each row.
    const raw = [_]u16{
        2047, 2049, 9216, 16383, 0, 0,
        2045, 2048, 9216, 16383, 0, 0,
        2048, 2047, 5632, 5631,  0, 0,
        2048, 2047, 5632, 5631,  0, 0,
    };
    var out: [16]f32 = undefined;
    pack(&raw, 6, 4, info, &out);
    try std.testing.expectEqualSlices(f32, &.{
        -2.0 / 14336.0, 2.0 / 14336.0, -3.0 / 14336.0, 4.0 / 14336.0,
        1,              1,             0.5,            4,
        0,              0,             0,              0,
        0.5,            0.25,          0.25,           1,
    }, &out);
}

test "5D IV mosaic rejects invalid output and truncated CR2 without writing" {
    var info: Metadata = std.mem.zeroes(Metadata);
    var out = [_]f32{ 1, 2 };
    const before = out;
    try std.testing.expectEqual(@as(c_int, 2), sg_canon_color_crop("", 0, null, samples, &info));
    try std.testing.expectEqual(@as(c_int, 2), sg_canon_color_crop("", 0, &out, samples, null));
    try std.testing.expectEqual(@as(c_int, 2), sg_canon_color_crop("", 0, &out, samples - 1, &info));
    try std.testing.expectEqual(@as(c_int, 2), sg_canon_color_crop("", 0, &out, samples + 1, &info));
    try std.testing.expectEqual(@as(c_int, 1), sg_canon_color_crop(null, 0, &out, samples, &info));
    try std.testing.expectEqual(@as(c_int, 1), sg_canon_color_crop("II*\x00", 4, &out, samples, &info));
    try std.testing.expectEqualSlices(f32, &before, &out);
    try std.testing.expectEqual(@as(u16, 0), info.iso);
}
