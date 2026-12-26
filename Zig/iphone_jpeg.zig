// iPhone 18 Pro linear DNG tiles. Keep the three 10-bit codes in sensor
// order for the DNG linearisation table, before orientation or colour work.
const std = @import("std");

pub fn decode(bytes: []const u8, output: [][3]u16) !void {
    return unpack(bytes, 1008, output);
}

// JFIF, SOF3, unit sampling and three separate DC tables. The interleaved
// scan selects predictor 7 with no point transform (T.81 Annex H).
const start = "\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x02\x01\x00\x48\x00\x48\x00\x00\xff\xc3\x00\x11\x0a";
const frame = "\x03\x00\x11\x00\x01\x11\x00\x02\x11\x00";
const scan = "\xff\xda\x00\x0c\x03\x00\x00\x01\x10\x02\x20\x07\x00\x00";

const Code = struct { bits: u4 = 0, category: u4 = 0 };
const Table = [1 << 10]Code;

// Each channel only encodes the categories present in this tile.
fn readTable(bytes: []const u8, channel: usize, table: *Table) ![]const u8 {
    if (bytes.len < 22 or !std.mem.startsWith(u8, bytes, "\xff\xc4") or
        bytes[4] != channel) return error.InvalidTable;
    const end = 2 + @as(usize, std.mem.readInt(u16, bytes[2..4], .big));
    if (end < 22 or end > bytes.len) return error.InvalidTable;
    var seen: [11]bool = @splat(false);
    var cursor: usize = 0;
    var symbol: usize = 21;
    for (bytes[5..21], 1..) |count, bits| {
        if (count == 0) continue;
        if (bits > 10) return error.UnsupportedTable;
        const size = @as(usize, table.len) >> @intCast(bits);
        for (0..count) |_| {
            // JPEG reserves the all-ones prefix for padding.
            if (symbol == end or cursor + size >= table.len) return error.InvalidTable;
            const k = bytes[symbol];
            if (k >= seen.len or seen[k]) return error.InvalidTable;
            seen[k] = true;
            @memset(table[cursor..][0..size], .{ .bits = @intCast(bits), .category = @intCast(k) });
            cursor += size;
            symbol += 1;
        }
    }
    if (symbol != end) return error.InvalidTable;
    @memset(table[cursor..], .{});
    return bytes[end..];
}

const Scan = struct {
    rest: []const u8,
    buffer: u32 = 0,
    available: u5 = 0,

    fn sample(self: *Scan, table: *const Table, prediction: u16) !u16 {
        // At most ten prefix bits and ten bits of signed difference.
        while (self.available < 20 and self.rest.len != 0) {
            const byte = self.rest[0];
            self.rest = self.rest[1..];
            if (byte == 0xff) {
                if (self.rest.len == 0 or self.rest[0] != 0) return error.InvalidStuffing;
                self.rest = self.rest[1..];
            }
            self.buffer = (self.buffer << 8) | byte;
            self.available += 8;
        }
        const prefix = if (self.available >= 10)
            self.buffer >> (self.available - 10)
        else
            self.buffer << (10 - self.available);
        const code = table[prefix & (table.len - 1)];
        if (code.bits == 0) return error.InvalidCode;
        const consumed = @as(u5, code.bits) + code.category;
        if (consumed > self.available) return error.Truncated;
        self.available -= consumed;
        if (code.category == 0) return prediction;
        const span = @as(u16, 1) << code.category;
        const bits: i32 = @intCast((self.buffer >> self.available) & (span - 1));
        const delta = if (bits < (span >> 1)) bits - (span - 1) else bits;
        const value = prediction + delta;
        if (value < 0 or value >= 1024) return error.InvalidSample;
        return @intCast(value);
    }
};

fn unpack(bytes: []const u8, comptime side: usize, output: [][3]u16) !void {
    const offset = start.len + 4;
    if (bytes.len < offset + frame.len + 2 or !std.mem.startsWith(u8, bytes, start) or
        !std.mem.eql(u8, bytes[offset..][0..frame.len], frame) or
        !std.mem.endsWith(u8, bytes, "\xff\xd9")) return error.UnsupportedJpeg;
    if (output.len != side * side or
        std.mem.readInt(u16, bytes[start.len..][0..2], .big) != side or
        std.mem.readInt(u16, bytes[start.len + 2 ..][0..2], .big) != side) return error.InvalidDimensions;
    var rest = bytes[offset + frame.len .. bytes.len - 2];
    var tables: [3]Table = undefined;
    for (&tables, 0..) |*table, c| rest = try readTable(rest, c, table);
    if (!std.mem.startsWith(u8, rest, scan)) return error.UnsupportedJpeg;
    var reader = Scan{ .rest = rest[scan.len..] };
    for (output, 0..) |*pixel, i| {
        for (pixel, 0..) |*value, c| {
            const prediction: u16 = if (i == 0)
                512
            else if (i < side)
                output[i - 1][c]
            else if (i % side == 0)
                output[i - side][c]
            else
                (output[i - 1][c] + output[i - side][c]) >> 1;
            value.* = try reader.sample(&tables[c], prediction);
        }
    }
    const mask = (@as(u32, 1) << reader.available) - 1;
    if (reader.rest.len != 0 or reader.available > 7 or reader.buffer & mask != mask) return error.InvalidPadding;
}

// Synthetic 3x3 RGB tile with distinct tables, signed extrema, stuffed
// bytes, odd left + above sums and a short final code.
const fixture = "ffd8ffe000104a46494600010201004800480000ffc300110a0003000303001100011100021100ff" ++
    "c4001700010101010000000000000000000000000002010affc40019010101010101010000000000" ++
    "0000000000000102030a09ffc400160201010100000000000000000000000000020901ffda000c03" ++
    "000001100220070000e7ff00effe77ff00e00600674dbce56b732b6e9b933fffd9";

test "iPhone predictor 7 uses each channel's left and upper neighbours" {
    var buf: [fixture.len / 2]u8 = undefined;
    const bytes = try std.fmt.hexToBytes(&buf, fixture);
    var pixels: [9][3]u16 = undefined;
    try unpack(bytes, 3, &pixels);
    try std.testing.expectEqualDeep([9][3]u16{
        .{ 0, 1023, 511 }, .{ 1023, 1, 0 },    .{ 1022, 5, 1 },
        .{ 3, 1021, 510 }, .{ 515, 513, 256 }, .{ 767, 257, 130 },
        .{ 4, 1022, 511 }, .{ 259, 767, 384 }, .{ 512, 511, 256 },
    }, pixels);
    try std.testing.expectError(error.InvalidDimensions, decode(bytes, &pixels));
    try std.testing.expectError(error.InvalidDimensions, unpack(bytes, 3, pixels[0..8]));
}

test "iPhone rejects incomplete tiles, invalid DC tables and malformed scans" {
    var buf: [fixture.len / 2]u8 = undefined;
    const bytes = try std.fmt.hexToBytes(&buf, fixture);
    var pixels: [9][3]u16 = undefined;
    for (0..bytes.len - 2) |end| {
        var shortened = buf;
        @memcpy(shortened[end..][0..2], "\xff\xd9");
        if (unpack(shortened[0 .. end + 2], 3, &pixels)) |_| return error.ExpectedRejection else |_| {}
    }
    // Precision, width, length, all-ones code, duplicate and invalid
    // categories, table ID, predictor, impossible sample, stuffing, padding.
    for ([_][2]u8{
        .{ 24, 12 }, .{ 28, 2 },  .{ 42, 1 },     .{ 44, 2 },  .{ 61, 0 },     .{ 63, 11 },
        .{ 68, 0 },  .{ 126, 1 }, .{ 129, 0xe0 }, .{ 131, 1 }, .{ 150, 0x3e },
    }) |change| {
        var altered = buf;
        altered[change[0]] = change[1];
        if (unpack(&altered, 3, &pixels)) |_| return error.ExpectedRejection else |_| {}
    }
}

test "iPhone table that promises more codes than it holds stops at its end" {
    // Two 2-bit codes, one category, and no byte after the segment.
    var bytes: [22]u8 = @splat(0);
    @memcpy(bytes[0..7], "\xff\xc4\x00\x14\x00\x00\x02");
    var table: Table = undefined;
    try std.testing.expectError(error.InvalidTable, readTable(&bytes, 0, &table));
}
