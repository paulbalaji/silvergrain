//! Offline Sony Monochrome research. Return the original RGGB codes on
//! the green plane's grid, before black subtraction or lateral correction.
const std = @import("std");
const arw = @import("arw2_input.zig");
const lossless = @import("sony_lossless.zig");
const samples = arw.crop[2] * arw.crop[3];

/// out_len counts u16 samples in the packed 7008 × 4672 crop.
export fn sg_sony_mono_crop(bytes: ?[*]const u8, len: usize, out: ?[*]u16, out_len: usize) c_int {
    if (out == null or out_len != samples) return 2;
    const data = bytes orelse return 1;
    const input = arw.parse(data[0..len]) catch |err| return if (err == error.InvalidIso) 9 else 1;
    return decode(&input, out.?);
}

fn decode(input: *const arw.Input, out: [*]u16) c_int {
    if (input.layout != .lossless or input.iso != 12800) return 9;
    const allocator = std.heap.page_allocator;
    const raw = allocator.alloc(u16, lossless.width * lossless.height) catch return 5;
    defer allocator.free(raw);
    lossless.decode(input.payload, &input.layout.lossless, raw) catch |err| {
        return if (err == error.OutOfMemory) 5 else 1;
    };

    // The decoder still has padded rows. Only cameraFrame compacts them.
    const left, const top, const width, const height = arw.crop;
    for (0..height) |y| {
        const start = (y + top) * lossless.width + left;
        @memcpy(out[y * width ..][0..width], raw[start..][0..width]);
    }
    return 0;
}

test "Sony mosaic probe rejects invalid buffers and truncated ARWs before writing" {
    var out = [_]u16{ 111, 222 };
    const before = out;
    try std.testing.expectEqual(@as(c_int, 2), sg_sony_mono_crop("", 0, null, samples));
    try std.testing.expectEqual(@as(c_int, 2), sg_sony_mono_crop("", 0, &out, samples - 1));
    try std.testing.expectEqual(@as(c_int, 2), sg_sony_mono_crop("", 0, &out, samples + 1));
    try std.testing.expectEqual(@as(c_int, 1), sg_sony_mono_crop(null, 0, &out, samples));
    try std.testing.expectEqual(@as(c_int, 1), sg_sony_mono_crop("II*\x00", 4, &out, samples));
    try std.testing.expectEqualSlices(u16, &before, &out);
}

test "Sony mosaic probe rejects compressed ARW and other ISO values" {
    var out = [_]u16{512};
    var input: arw.Input = undefined;
    input.iso = 12800;
    input.layout = .{ .compressed = @splat(0) };
    try std.testing.expectEqual(@as(c_int, 9), decode(&input, &out));
    input.layout = .{ .lossless = @splat(0) };
    input.iso = 100;
    try std.testing.expectEqual(@as(c_int, 9), decode(&input, &out));
    try std.testing.expectEqual(@as(u16, 512), out[0]);
}
