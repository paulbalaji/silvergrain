// The GR III DNG stores one lossless JPEG strip, including the masked margins.
const std = @import("std");
const jpeg = @import("q3_mosaic.zig");

pub fn decode(payload: []const u8, dst: []u16) !void {
    return unpack(payload, 6112, 4064, dst);
}

fn unpack(payload: []const u8, width: usize, height: usize, dst: []u16) !void {
    // GR III uses DC codes up to 12 bits and a two-byte APP0 before SOS.
    return jpeg.unpackHorizontal14(12, "\xff\xe0\x00\x04\x00\x00", payload, width, height, dst);
}

// Synthetic 3x3 pairs encoded with the GR III DC table. The first pair
// exercises both 12-bit codes. Later rows depend on both preceding samples.
const fixture = "ffd8ffc3000e0e0003000302001100011100ffc400220000020301010101010101010200000000" ++
    "080907050604030201000a0b0c0d0effe000040000ffda000a0200000100010000" ++
    "ff00f7ff00ff00fbff00ff00ff00ff00ff00ff008001fdfbfbf3e9cf619f9007f601fe7fff00e801ff009fff00ffd9";

test "GR III reads 12-bit codes, stuffed bytes and row predictors" {
    var buf: [fixture.len / 2]u8 = undefined;
    const payload = try std.fmt.hexToBytes(&buf, fixture);
    var pixels: [18]u16 = undefined;
    try unpack(payload, 6, 3, &pixels);
    try std.testing.expectEqualSlices(u16, &.{
        0,  16383, 16383, 0,     16383, 1,
        1,  16381, 5,     16373, 21,    16341,
        65, 16253, 321,   15741, 1345,  13693,
    }, &pixels);
    try std.testing.expectError(error.InvalidDimensions, decode(payload, &pixels));
    try std.testing.expectError(error.InvalidDimensions, unpack(payload, 6, 3, pixels[0..17]));
}

test "GR III rejects unsupported APP0, overlong codes and incomplete strips" {
    var buf: [fixture.len / 2]u8 = undefined;
    const payload = try std.fmt.hexToBytes(&buf, fixture);
    var pixels: [18]u16 = undefined;
    for (0..payload.len - 2) |end| {
        var shortened = buf;
        @memcpy(shortened[end..][0..2], "\xff\xd9");
        if (unpack(shortened[0 .. end + 2], 6, 3, &pixels)) |_| return error.ExpectedRejection else |_| {}
    }
    buf[55] = 0xe1;
    try std.testing.expectError(error.UnsupportedJpeg, unpack(&buf, 6, 3, &pixels));
    buf[55] = 0xe0;
    buf[34] = 1;
    buf[35] = 1;
    try std.testing.expectError(error.UnsupportedTable, unpack(&buf, 6, 3, &pixels));
}

test "GR III reads a short final code and validates padding" {
    var buf: [fixture.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&buf, fixture);
    @memcpy(buf[7..11], "\x00\x01\x00\x01");
    var pixels: [2]u16 = undefined;
    // +2048 (11111111110 100000000000), zero (11111110) and one pad bit.
    @memcpy(buf[72..79], "\xff\x00\xd0\x01\xfd\xff\xd9");
    try unpack(buf[0..79], 2, 1, &pixels);
    try std.testing.expectEqualSlices(u16, &.{ 10240, 8192 }, &pixels);
    buf[76] &= 0xfe;
    try std.testing.expectError(error.InvalidPadding, unpack(buf[0..79], 2, 1, &pixels));
}
