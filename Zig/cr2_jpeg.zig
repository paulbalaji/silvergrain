// EOS 5D Mark IV full RAW and Dual Pixel primary strip, in JPEG scan order.
const std = @import("std");
const jpeg = @import("lossless_jpeg.zig");

pub fn decode(payload: []const u8, dst: []u16) !void {
    return unpack(payload, 3440, 2272, dst);
}

// The two DC tables precede SOF3. Scan components 1,2,3,4 use tables
// 0,1,0,1 with unit sampling, predictor 1 and no point transform.
const start = "\xff\xd8\xff\xc4\x00\x42\x00";
const frame = "\xff\xc3\x00\x14\x0e";
const scan = "\x04\x01\x11\x00\x02\x11\x00\x03\x11\x00\x04\x11\x00" ++
    "\xff\xda\x00\x0e\x04\x01\x00\x02\x10\x03\x00\x04\x10\x01\x00\x00";

fn unpack(payload: []const u8, columns: usize, rows: usize, dst: []u16) !void {
    const second = start.len + 31;
    const sof = second + 1 + 31;
    const size = sof + frame.len;
    const entropy = size + 4 + scan.len;
    if (payload.len < entropy + 2 or !std.mem.startsWith(u8, payload, start) or
        payload[second] != 1 or !std.mem.eql(u8, payload[sof..size], frame) or
        !std.mem.eql(u8, payload[size + 4 .. entropy], scan) or
        !std.mem.endsWith(u8, payload, "\xff\xd9")) return error.UnsupportedJpeg;
    if (std.mem.readInt(u16, payload[size..][0..2], .big) != rows or
        std.mem.readInt(u16, payload[size + 2 ..][0..2], .big) != columns) return error.InvalidDimensions;
    const dc = payload[start.len..second];
    // Both strips use the same code lengths, leaving the all-ones prefix free.
    const counts = [_]u8{ 0, 1, 4, 2, 3, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0 };
    if (!std.mem.eql(u8, dc[0..16], &counts) or
        !std.mem.eql(u8, dc, payload[second + 1 .. sof])) return error.UnsupportedTable;
    // A JPEG row spans four slice rows. Predictor resets follow JPEG rows.
    return jpeg.decodeScan14(10, 4, dc, payload[entropy .. payload.len - 2], columns * 4, rows, dst);
}

// Two rows of three four-component groups. The differences cover all
// categories, both signed extrema, stuffed bytes and a short final code.
const fixture = "ffd8ffc40042000001040203010101010100000000000006040805070309000a02010c0b0d0e" ++
    "010001040203010101010100000000000006040805070309000a02010c0b0d0effc300140e00020003" ++
    "04011100021100031100041100ffda000e040100021003000410010000ff009fff00ff007fff009f3f" ++
    "efff00ff00e0003d634f203f60380d7ff600fe7fff00a003fcff00ff009f79ce73ffd9";

test "5D IV predicts each scan component from the left or above" {
    var buf: [fixture.len / 2]u8 = undefined;
    const payload = try std.fmt.hexToBytes(&buf, fixture);
    var pixels: [24]u16 = undefined;
    try unpack(payload, 3, 2, &pixels);
    try std.testing.expectEqualSlices(u16, &.{
        0,   16383, 8192, 8191, 16383, 0,     8194, 8187, 16375, 16,    8162, 8251,
        128, 16127, 8704, 7167, 2176,  12031, 8703, 7168, 2176,  12031, 8703, 7168,
    }, &pixels);
    try std.testing.expectError(error.InvalidDimensions, decode(payload, &pixels));
    try std.testing.expectError(error.InvalidDimensions, unpack(payload, 3, 2, pixels[0..23]));
}

test "5D IV rejects changed headers, early end markers and invalid entropy" {
    var buf: [fixture.len / 2]u8 = undefined;
    const payload = try std.fmt.hexToBytes(&buf, fixture);
    var pixels: [24]u16 = undefined;
    for (0..108) |index| {
        var changed = buf;
        changed[index] ^= 1;
        if (unpack(&changed, 3, 2, &pixels)) |_| return error.ExpectedRejection else |_| {}
    }
    for (0..payload.len - 2) |end| {
        var shortened = buf;
        @memcpy(shortened[end..][0..2], "\xff\xd9");
        if (unpack(shortened[0 .. end + 2], 3, 2, &pixels)) |_| return error.ExpectedRejection else |_| {}
    }
    buf[109] = 1;
    try std.testing.expectError(error.InvalidStuffing, unpack(&buf, 3, 2, &pixels));
    buf[109] = 0;
    buf[152] &= 0xfe;
    try std.testing.expectError(error.InvalidPadding, unpack(&buf, 3, 2, &pixels));
}

test "5D IV rejects matching invalid DC tables" {
    var buf: [fixture.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&buf, fixture);
    var pixels: [24]u16 = undefined;
    // Move the ten-bit code to length nine, assigning an all-ones prefix.
    for ([_]usize{ 15, 47 }) |offset| {
        buf[offset] = 2;
        buf[offset + 1] = 0;
    }
    try std.testing.expectError(error.UnsupportedTable, unpack(&buf, 3, 2, &pixels));
    _ = try std.fmt.hexToBytes(&buf, fixture);
    for ([_]usize{ 23, 55 }) |offset| buf[offset] = 4;
    try std.testing.expectError(error.InvalidTable, unpack(&buf, 3, 2, &pixels));
}
