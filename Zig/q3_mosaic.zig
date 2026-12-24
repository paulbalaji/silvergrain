// Offline Q3 sensor probe. The GR III uses the same two-component, 14-bit
// lossless JPEG predictor (T.81 Annex H) with a different header and table.
const std = @import("std");
const dng = @import("dng_warp.zig");

const Code = struct { bits: u4 = 0, category: u4 = 0 };

// One DC table with a code for every possible difference category. Reject
// longer codes than observed on the selected camera.
fn table(comptime max_bits: u4, data: *const [31]u8) ![1 << max_bits]Code {
    var lut: [1 << max_bits]Code = @splat(.{});
    var cursor: usize = 0;
    var symbol: usize = 16;
    var seen: [15]bool = @splat(false);
    for (data[0..16], 1..) |count, bits| {
        if (count == 0) continue;
        if (bits > max_bits) return error.UnsupportedTable;
        const size = @as(usize, lut.len) >> @intCast(bits);
        for (0..count) |_| {
            if (symbol == data.len or cursor + size > lut.len) return error.InvalidTable;
            const k = data[symbol];
            if (k >= seen.len or seen[k]) return error.InvalidTable;
            seen[k] = true;
            @memset(lut[cursor..][0..size], .{ .bits = @intCast(bits), .category = @intCast(k) });
            cursor += size;
            symbol += 1;
        }
    }
    if (symbol != data.len) return error.InvalidTable;
    return lut;
}

const Scan = struct {
    rest: []const u8,
    buffer: u32 = 0,
    available: u5 = 0,

    fn fill(self: *Scan, n: u5) !void {
        while (self.available < n and self.rest.len != 0) {
            const byte = self.rest[0];
            self.rest = self.rest[1..];
            if (byte == 0xff) {
                if (self.rest.len == 0 or self.rest[0] != 0) return error.InvalidStuffing;
                self.rest = self.rest[1..];
            }
            self.buffer = (self.buffer << 8) | byte;
            self.available += 8;
        }
    }

    fn sample(self: *Scan, comptime max_bits: u4, lut: *const [1 << max_bits]Code, prediction: u16) !u16 {
        try self.fill(max_bits);
        // A short final code may have fewer than max_bits left to peek.
        const prefix = if (self.available >= max_bits)
            self.buffer >> (self.available - max_bits)
        else
            self.buffer << (max_bits - self.available);
        const code = lut[prefix & (lut.len - 1)];
        if (code.bits == 0 or code.bits > self.available) return error.InvalidCode;
        self.available -= code.bits;
        const n = code.category;
        if (n == 0) return prediction;
        try self.fill(n);
        if (self.available < n) return error.Truncated;
        self.available -= n;
        const span = @as(i32, 1) << n;
        const bits: i32 = @intCast((self.buffer >> self.available) & @as(u32, @intCast(span - 1)));
        const delta = if (bits < (span >> 1)) bits - (span - 1) else bits;
        const value = prediction + delta;
        if (value < 0 or value >= 1 << 14) return error.InvalidSample;
        return @intCast(value);
    }
};

// Frame component IDs 0/1, unit sampling, shared DC table 0, horizontal
// prediction, no point transform, restart markers or additional scans.
const start = "\xff\xd8\xff\xc3\x00\x0e\x0e";
const frame = "\x02\x00\x11\x00\x01\x11\x00\xff\xc4\x00\x22\x00";

fn unpack(jpeg: []const u8, width: usize, height: usize, pixels: []u16) !void {
    return unpackHorizontal14(8, "", jpeg, width, height, pixels);
}

pub fn unpackHorizontal14(
    comptime max_bits: u4,
    comptime before_scan: []const u8,
    jpeg: []const u8,
    width: usize,
    height: usize,
    pixels: []u16,
) !void {
    const scan = before_scan ++ "\xff\xda\x00\x0a\x02\x00\x00\x01\x00\x01\x00\x00";
    const offset = start.len + 4 + frame.len;
    const payload = offset + 31 + scan.len;
    if (jpeg.len < payload + 2 or !std.mem.startsWith(u8, jpeg, start) or
        !std.mem.eql(u8, jpeg[start.len + 4 .. offset], frame) or
        !std.mem.eql(u8, jpeg[offset + 31 .. payload], scan) or
        !std.mem.endsWith(u8, jpeg, "\xff\xd9")) return error.UnsupportedJpeg;
    const rows = std.mem.readInt(u16, jpeg[start.len..][0..2], .big);
    const pairs = std.mem.readInt(u16, jpeg[start.len + 2 ..][0..2], .big);
    if (rows == 0 or pairs == 0 or height != rows or width != @as(usize, pairs) * 2 or
        pixels.len % width != 0 or pixels.len / width != height) return error.InvalidDimensions;

    const lut = try table(max_bits, jpeg[offset..][0..31]);
    var reader = Scan{ .rest = jpeg[payload .. jpeg.len - 2] };
    for (0..height) |y| {
        const base = y * width;
        // Each component predicts from its own left neighbour, or above
        // for the first pair of a row. Both start at half scale.
        for (0..width) |x| {
            const i = base + x;
            const prior = if (x >= 2) pixels[i - 2] else if (y != 0) pixels[i - width] else 8192;
            pixels[i] = try reader.sample(max_bits, &lut, prior);
        }
    }
    const mask = (@as(u32, 1) << reader.available) - 1;
    if (reader.rest.len != 0 or reader.available > 7 or reader.buffer & mask != mask) return error.InvalidPadding;
}

pub const sensor_width = 9536;
pub const sensor_height = 6344;

pub fn decode(allocator: std.mem.Allocator, data: []const u8) ![]u16 {
    const jpeg = try dng.q3Strip(data);
    const pixels = try allocator.alloc(u16, sensor_width * sensor_height);
    errdefer allocator.free(pixels);
    try unpack(jpeg, sensor_width, sensor_height, pixels);
    return pixels;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) return error.ExpectedDngAndNewOutputPath;
    const dir = std.Io.Dir.cwd();
    const data = try dir.readFileAlloc(init.io, args[1], arena, .limited(256 << 20));
    const pixels = try decode(arena, data);
    if (@import("builtin").target.cpu.arch.endian() == .big) {
        for (pixels) |*v| v.* = @byteSwap(v.*);
    }
    const file = try dir.createFile(init.io, args[2], .{ .exclusive = true });
    defer file.close(init.io);
    errdefer dir.deleteFile(init.io, args[2]) catch {};
    try file.writeStreamingAll(init.io, std.mem.sliceAsBytes(pixels));
}

// Synthetic 3x3 pairs, independently decoded by LibRaw. The differences
// cover every category, including signed extrema and a stuffed final byte.
const fixture = "ffd8ffc3000e0e0003000302001100011100ffc400220000010402020301020000000000000000" ++
    "0706080509040a030b0c0200010d0effda000a0200000100010000ff007fff00fbff00ff00ff00" ++
    "ff00ff008001f7efefaf263c827c80dfec035ffec00f1fff00ffd9";

test "Q3 horizontal prediction restarts each component from the preceding row" {
    var buf: [fixture.len / 2]u8 = undefined;
    const jpeg = try std.fmt.hexToBytes(&buf, fixture);
    var pixels: [18]u16 = undefined;
    try unpack(jpeg, 6, 3, &pixels);
    try std.testing.expectEqualSlices(u16, &.{
        0,  16383, 16383, 0,     16383, 1,
        1,  16381, 5,     16373, 21,    16341,
        65, 16253, 321,   15741, 1345,  13693,
    }, &pixels);
    try std.testing.expectError(error.InvalidDimensions, unpack(jpeg, 6, 3, pixels[0..17]));
    try std.testing.expectError(error.InvalidDimensions, unpack(jpeg, 2, 9, &pixels));
}

test "Q3 rejects incomplete entropy, malformed tables and unsupported scans" {
    var buf: [fixture.len / 2]u8 = undefined;
    const jpeg = try std.fmt.hexToBytes(&buf, fixture);
    var pixels: [18]u16 = undefined;
    for (0..jpeg.len - 2) |end| {
        var shortened = buf;
        @memcpy(shortened[end..][0..2], "\xff\xd9");
        if (unpack(shortened[0 .. end + 2], 6, 3, &pixels)) |_| return error.ExpectedRejection else |_| {}
    }
    // Overfull tree, duplicate category, out-of-range category, predictor,
    // unescaped marker, impossible first sample, surplus bytes, missing escape.
    for ([_][2]u8{
        .{ 23, 3 }, .{ 39, 6 }, .{ 39, 15 },    .{ 63, 2 },
        .{ 67, 1 }, .{ 68, 0 }, .{ 101, 0xfe }, .{ 102, 1 },
    }) |change| {
        var altered = buf;
        altered[change[0]] = change[1];
        if (unpack(&altered, 6, 3, &pixels)) |_| return error.ExpectedRejection else |_| {}
    }
}

test "Q3 reads a final short code before a single padding bit" {
    var buf: [fixture.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&buf, fixture);
    @memcpy(buf[7..11], "\x00\x01\x00\x01");
    var pixels: [2]u16 = undefined;
    // +64 (00 1000000) then zero (111110), followed by one pad bit.
    @memcpy(buf[66..70], "\x20\x7d\xff\xd9");
    try unpack(buf[0..70], 2, 1, &pixels);
    try std.testing.expectEqualSlices(u16, &.{ 8256, 8192 }, &pixels);
    buf[67] &= 0xfe;
    try std.testing.expectError(error.InvalidPadding, unpack(buf[0..70], 2, 1, &pixels));
}
