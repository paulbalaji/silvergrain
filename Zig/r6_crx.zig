//! Lossless 14-bit CRX, one full sensor tile with four interleaved CFA planes.
//! No wavelet levels, quantization, point transforms or C-RAW.
const std = @import("std");

const mosaic = @import("r6_mosaic.zig");
pub const Planes = [4][]const u8;

fn word(bytes: []const u8) u32 {
    return std.mem.readInt(u32, bytes[0..4], .big);
}

// Tile header, four component/subband header pairs, then four zero
// bytes. Sizes include byte padding at the end of each component.
pub fn parse(tile: []const u8) !Planes {
    if (tile.len < 112 or word(tile) != 0xff010008 or word(tile[4..]) != tile.len - 112 or
        word(tile[8..]) != 0 or word(tile[108..]) != 0) return error.InvalidTile;
    var payload = tile[112..];
    var planes: Planes = undefined;
    for (&planes, 0..) |*data, i| {
        const comp = tile[12 + 24 * i ..];
        const size = word(comp[4..]);
        const flags = word(comp[20..]);
        const pad = flags & 7;
        if (word(comp) != 0xff020008 or word(comp[8..]) != (0x08000000 | i << 28) or
            word(comp[12..]) != 0xff030008 or word(comp[16..]) != size or
            flags & ~@as(u32, 7) != 0x00200000 or size % 8 != 0 or size <= pad or
            size > payload.len) return error.InvalidComponent;
        const end = size - pad;
        for (payload[end..size]) |byte| if (byte != 0) return error.BadPadding;
        data.* = payload[0..end];
        payload = payload[size..];
    }
    if (payload.len != 0) return error.InvalidTile;
    return planes;
}

pub fn decode(allocator: std.mem.Allocator, planes: Planes) ![]u16 {
    const width = mosaic.sensor_width;
    const height = mosaic.sensor_height;
    const pixels = try allocator.alloc(u16, width * height);
    errdefer allocator.free(pixels);
    for (planes, 0..) |data, i| try plane(width, height, data, pixels, i);
    return pixels;
}

const Stream = struct {
    bytes: []const u8,
    bit: usize = 0,

    // A Rice code has up to 41 unary zeros, a stop bit and a 21-bit
    // escape. A refill window need only cover the unary prefix.
    fn peek(s: Stream) u64 {
        const tail = s.bytes[s.bit / 8 ..];
        const n: u6 = @intCast(s.bit % 8);
        if (tail.len >= 8) return std.mem.readInt(u64, tail[0..8], .big) << n;
        var end: [8]u8 = @splat(0);
        @memcpy(end[0..tail.len], tail);
        return std.mem.readInt(u64, &end, .big) << n;
    }

    fn take(s: *Stream, count: u5) !u32 {
        if (count == 0) return 0;
        if (s.bit + count > s.bytes.len * 8) return error.Truncated;
        const window = s.peek();
        s.bit += count;
        return @intCast(window >> (-%@as(u6, count)));
    }

    fn rice(s: *Stream, k: u4) !u32 {
        const zeros = @clz(s.peek());
        if (zeros > 41 or s.bit + zeros >= s.bytes.len * 8) return error.BadCode;
        s.bit += zeros + 1;
        if (zeros == 41) return s.take(21);
        return (@as(u32, zeros) << k) | try s.take(k);
    }
};

const Coding = struct {
    stream: Stream,
    k: u4 = 0,
    index: u5 = 0,

    // Runs start at one copy. The number of copies per continuation
    // doubles every four, then two, then one successful continuations.
    fn run(self: *Coding, remaining: usize) !usize {
        if (try self.stream.take(1) == 0) return 0;
        var length: usize = 1;
        while (length < remaining) {
            const i = self.index;
            const bits: u5 = if (i < 16) i / 4 else if (i < 24) i / 2 - 4 else i - 16;
            if (try self.stream.take(1) == 0) {
                length += try self.stream.take(bits);
                self.index -|= 1;
                if (length > remaining) return error.BadRun;
                break;
            }
            length += @as(usize, 1) << bits;
            if (length > remaining) return remaining;
            self.index +|= 1;
        }
        return length;
    }

    fn sample(self: *Coding, prediction: i32, slope: ?u32) !i32 {
        const u = try self.stream.rice(self.k);
        const residual: i32 = @intCast((u + 1) / 2);
        const value = if (u & 1 == 0) prediction + residual else prediction - residual;
        if (value < 0 or value > 16383) return error.BadSample;

        // No upper neighbour on the first line, no lookahead at right.
        const activity = if (slope) |g| g + u / 2 else u;
        const scale = @as(u32, 1) << self.k;
        if (activity < scale / 2) {
            self.k -|= 1;
        } else if (activity >= 3 * scale) {
            self.k +|= if (activity >= 6 * scale) @as(u4, 2) else 1;
        }
        return value;
    }
};

// Decode in RGGB phase order, keeping just the preceding and current
// rows. The predictor is the median of left, above and the local gradient.
fn plane(comptime width: usize, comptime height: usize, bytes: []const u8, dest: []u16, phase: usize) !void {
    const columns = width / 2;
    var state = Coding{ .stream = .{ .bytes = bytes } };
    var rows: [2][columns]i32 = undefined;
    @memset(&rows[1], 8192);
    for (0..height / 2) |y| {
        const prev = &rows[1 - y % 2];
        const row = &rows[y % 2];
        var x: usize = 0;
        while (x < columns) {
            const left = if (x > 0) row[x - 1] else prev[0];
            const above = prev[x];
            var prediction = left;
            if (x + 1 < columns and left == above and above == prev[x + 1]) {
                const n = try state.run(columns - x);
                @memset(row[x..][0..n], left);
                x += n;
                if (x == columns) break;
                prediction = prev[x];
            } else if (y != 0 and x != 0) {
                prediction = std.math.clamp(left + above - prev[x - 1], @min(left, above), @max(left, above));
            }
            const slope = if (y != 0 and x + 1 < columns) @abs(prev[x + 1] - prev[x]) else null;
            row[x] = try state.sample(prediction, slope);
            x += 1;
        }
        const start = width * (2 * y + phase / 2) + phase % 2;
        for (row, 0..) |value, j| dest[start + 2 * j] = @intCast(value);
    }
    if (state.stream.bytes.len * 8 - state.stream.bit >= 8 or state.stream.peek() != 0) return error.BadPadding;
}

test "lossless CRX handles a zero run, a signed difference and raw phase placement" {
    // At the 8192 seed, 0 declines the run. 001 is +1, then 1
    // repeats left. Row two starts with a two-pixel run (11).
    var raw: [4 * 4]u16 = @splat(0);
    try plane(4, 4, "\x1e", &raw, 3);
    for (raw, 0..) |value, i| {
        try std.testing.expectEqual(@as(u16, if (i / 4 % 2 == 1 and i % 2 == 1) 8193 else 0), value);
    }
    try std.testing.expectError(error.BadPadding, plane(4, 4, "\x1f", &raw, 3));
    try std.testing.expectError(error.BadPadding, plane(4, 4, "\x1e\x00", &raw, 3));
    try std.testing.expectError(error.Truncated, plane(4, 4, "", &raw, 3));
}

test "lossless CRX escape consumes a stop bit and 21 raw bits" {
    // Skip run, 41 zeros, one stop bit, and literal 15365 (-7683).
    var bits = Stream{ .bytes = &.{ 0, 0, 0, 0, 0, 0x20, 0x3c, 0x05 }, .bit = 1 };
    try std.testing.expectEqual(@as(u32, 15365), try bits.rice(0));
    try std.testing.expectEqual(@as(usize, 64), bits.bit);
    var invalid = Stream{ .bytes = &@as([8]u8, @splat(0)) };
    try std.testing.expectError(error.BadCode, invalid.rice(0));
    var out_of_range = Coding{ .stream = .{ .bytes = "\x20" } };
    try std.testing.expectError(error.BadSample, out_of_range.sample(16383, null));
}

test "lossless CRX rejects inconsistent sizes, phases and alignment padding" {
    var tile: [112 + 4 * 8]u8 = @splat(0);
    std.mem.writeInt(u32, tile[0..4], 0xff010008, .big);
    std.mem.writeInt(u32, tile[4..8], 32, .big);
    for (0..4) |i| {
        const part = tile[12 + i * 24 ..];
        for ([_]u32{ 0xff020008, 8, @intCast(0x08000000 | i << 28), 0xff030008, 8, 0x00200007 }, 0..) |v, j| {
            std.mem.writeInt(u32, part[j * 4 ..][0..4], v, .big);
        }
        tile[112 + i * 8] = 0xc0;
    }
    const planes = try parse(&tile);
    for (planes) |part| try std.testing.expectEqualSlices(u8, "\xc0", part);
    for ([_]usize{ 1, 7, 11, 19, 20, 24, 31, 32, 108, 113, tile.len - 1 }) |i| {
        var altered = tile;
        altered[i] ^= 1;
        if (parse(&altered)) |_| return error.ExpectedRejection else |_| {}
    }
    try std.testing.expectError(error.InvalidTile, parse(tile[0..111]));
}

test "lossless CRX runs at the end of a row and truncated escapes" {
    var partial = Coding{ .index = 8, .stream = .{ .bytes = "\xb0" } };
    try std.testing.expectError(error.BadRun, partial.run(3));
    var whole = Coding{ .index = 8, .stream = .{ .bytes = "\xc0" } };
    try std.testing.expectEqual(@as(usize, 3), try whole.run(3));
    try std.testing.expectEqual(@as(u5, 8), whole.index);
    var short = Stream{ .bytes = &.{ 0, 0, 0, 0, 0, 0x40 } };
    try std.testing.expectError(error.Truncated, short.rice(0));
}
