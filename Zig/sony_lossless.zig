// ILCE-7M4 full-size lossless ARW. Each JPEG sample group is a 2x2 RGGB cell.
const std = @import("std");
const lossless = @import("lossless_jpeg.zig");

pub const width = 7168;
pub const height = 5120;
const side = 512;

// SOF3, 14 bits, 256x256 groups, four unit-sampled components sharing DC 0.
// The 31-byte Huffman table follows. SOS selects predictor 1 with no shift.
const frame = "\xff\xd8\xff\xc3\x00\x14\x0e\x01\x00\x01\x00\x04" ++
    "\x01\x11\x00\x02\x11\x00\x03\x11\x00\x04\x11\x00\xff\xc4\x00\x22\x00";
const scan = "\xff\xda\x00\x0e\x04\x01\x00\x02\x00\x03\x00\x04\x00\x01\x00\x00";
const scan_start = frame.len + 31;
const entropy_start = scan_start + scan.len;

fn decodeTile(data: []const u8, scratch: []u16, out: []u16) !void {
    // Sony includes up to 15 fill bytes after EOI in each TIFF byte count.
    var end = data.len;
    while (end != 0 and data[end - 1] == 0xff) {
        end -= 1;
        if (data.len - end > 15) return error.InvalidPadding;
    }
    if (data.len % 16 != 0 or end <= entropy_start + 2 or
        !std.mem.startsWith(u8, data, frame) or
        !std.mem.eql(u8, data[scan_start..entropy_start], scan) or
        !std.mem.eql(u8, data[end - 2 .. end], "\xff\xd9")) return error.UnsupportedJpeg;
    const dc = data[frame.len..][0..31];
    try lossless.decodeScan14(10, 4, dc, data[entropy_start .. end - 2], side * 2, side / 2, scratch);

    for (0..side / 2) |y| {
        const row = scratch[y * 2 * side ..][0 .. 2 * side];
        const top = out[y * 2 * width ..][0..side];
        const bottom = out[(y * 2 + 1) * width ..][0..side];
        for (0..side / 2) |x| {
            top[2 * x] = row[4 * x];
            top[2 * x + 1] = row[4 * x + 1];
            bottom[2 * x] = row[4 * x + 2];
            bottom[2 * x + 1] = row[4 * x + 3];
        }
    }
}

// Offsets are in physical order, down each column before the next column.
fn tileOrigin(index: usize) usize {
    const rows = height / side;
    return (index % rows) * side * width + (index / rows) * side;
}

pub fn decode(payload: []const u8, tiles: *const [140]u32, out: []u16) !void {
    if (out.len != width * height) return error.InvalidDimensions;
    if (tiles[0] != 0) return error.InvalidTiles;
    const allocator = std.heap.page_allocator;
    const scratch = try allocator.alloc(u16, side * side);
    defer allocator.free(scratch);
    for (tiles, 0..) |start, i| {
        const end: usize = if (i + 1 < tiles.len) tiles[i + 1] else payload.len;
        if (start >= end or end > payload.len) return error.InvalidTiles;
        try decodeTile(payload[start..end], scratch, out[tileOrigin(i)..]);
    }
}

test "Sony lossless physical tiles run down columns" {
    try std.testing.expectEqual(0, tileOrigin(0));
    try std.testing.expectEqual(512 * 7168, tileOrigin(1));
    try std.testing.expectEqual(512, tileOrigin(10));
    try std.testing.expectEqual(4608 * 7168 + 6656, tileOrigin(139));
}

test "Sony lossless expands four horizontal predictors into RGGB rows and checks EOI fill" {
    // Canonical categories 0..14. First group differences 0,+1,+2,+3,
    // then two zero bits per sample to repeat those values across the tile.
    const dc = "\x00\x01\x04\x02\x03\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00\x00" ++
        "\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e";
    var buf: [entropy_start + 65537 + 3]u8 = @splat(0);
    @memcpy(buf[0 .. entropy_start + 2], frame ++ dc ++ scan ++ "\x15\xcf");
    @memcpy(buf[buf.len - 3 ..], "\xff\xd9\xff");
    const allocator = std.testing.allocator;
    const scratch = try allocator.alloc(u16, side * side);
    defer allocator.free(scratch);
    const out = try allocator.alloc(u16, width * side);
    defer allocator.free(out);
    try decodeTile(&buf, scratch, out);
    for ([_]usize{ 0, (side - 2) * width + side - 2 }) |i| {
        try std.testing.expectEqualSlices(u16, &.{ 8192, 8193 }, out[i..][0..2]);
        try std.testing.expectEqualSlices(u16, &.{ 8194, 8195 }, out[i + width ..][0..2]);
    }
    buf[buf.len - 1] = 0;
    try std.testing.expectError(error.UnsupportedJpeg, decodeTile(&buf, scratch, out));
    buf[buf.len - 1] = 0xff;
    buf[entropy_start - 3] = 2;
    try std.testing.expectError(error.UnsupportedJpeg, decodeTile(&buf, scratch, out));
}
