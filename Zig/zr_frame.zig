//! Upright Nikon ZR reconstruction and lossless NEF decoding. Keep the whole RGGB sensor for lens correction.
const std = @import("std");
const bayer = @import("bayer.zig");
const Camera = [3]u16;

pub const DirectionMode = bayer.DirectionMode;
pub const width = 6064;
pub const height = 4040;
pub const crop = [4]usize{ 8, 4, 6048, 4032 };

// Nikon F0, 14-bit lossless. Each row gives the signed difference
// categories for canonical prefixes of the same length, from 2 to 8 bits.
const Code = struct { prefix: u4, category: u4 };
const codes = blk: {
    const groups = [_][]const u4{
        &.{7}, &.{ 6, 8, 5, 9 }, &.{ 4, 10 }, &.{ 3, 11 }, &.{ 12, 2, 0 }, &.{1}, &.{ 13, 14 },
    };
    var table: [256]Code = undefined;
    var start: usize = 0;
    for (groups, 2..) |group, bits| {
        for (group) |category| {
            const end = start + (table.len >> bits);
            @memset(table[start..end], .{ .prefix = @intCast(bits), .category = category });
            start = end;
        }
    }
    std.debug.assert(start == table.len);
    break :blk table;
};

// One MSB-first strip. Unlike a JPEG scan, 0xff is a literal data byte.
const Strip = struct {
    rest: []const u8,
    buffer: u32 = 0,
    available: u5 = 0,

    fn difference(self: *Strip) !i32 {
        while (self.available < 8 + 14 and self.rest.len != 0) {
            self.buffer = (self.buffer << 8) | self.rest[0];
            self.rest = self.rest[1..];
            self.available += 8;
        }
        // The final short code can end with fewer than eight bits to peek.
        const prefix = if (self.available >= 8)
            self.buffer >> (self.available - 8)
        else
            self.buffer << (8 - self.available);
        const code = codes[prefix & 255];
        const total = @as(u5, code.prefix) + code.category;
        if (self.available < total) return error.Truncated;
        self.available -= total;
        const mask = (@as(u32, 1) << code.category) - 1;
        const bits = (self.buffer >> self.available) & mask;
        const delta: i32 = @intCast(bits);
        return if (bits <= mask / 2) delta - @as(i32, @intCast(mask)) else delta;
    }
};

// NEFInfo record 14 carries the same F0 data as MakerNote 0x96.
// Accept four 2048 predictors and a 34-byte trailer on this layout.
pub fn supported(compression: []const u8) bool {
    return compression.len == 46 and std.mem.startsWith(u8, compression, "F0\x00\x08\x00\x08\x00\x08\x00\x08\x22\x00");
}

fn unpack(payload: []const u8, compression: []const u8, w: usize, raw: []u16) !void {
    if (!supported(compression)) return error.UnsupportedNef;
    var strip = Strip{ .rest = payload };
    for (raw, 0..) |*sample, i| {
        // Predict from the previous site in this Bayer phase. At the
        // left edge use the start of the previous row of the same phase.
        const prior: i32 = if (i % w >= 2) raw[i - 2] else if (i >= 2 * w) raw[i - 2 * w] else 2048;
        const value = prior + try strip.difference();
        if (value <= 0 or value > 16383) return error.InvalidSample;
        sample.* = @intCast(value);
    }
    const mask = (@as(u32, 1) << strip.available) - 1;
    if (strip.rest.len != 0 or strip.available > 7 or strip.buffer & mask != mask) return error.InvalidPadding;
}

pub fn decode(payload: []const u8, compression: []const u8, raw: []u16) !void {
    if (raw.len != width * height) return error.InvalidDimensions;
    try unpack(payload, compression, width, raw);
}

fn reconstruct(allocator: std.mem.Allocator, raw: []const u16, w: usize, pixels: []Camera, neutral: [3]f64, directions: DirectionMode) !void {
    try bayer.zr(raw, w, raw.len / w, pixels, neutral);
    const relative = try allocator.alloc(Camera, raw.len);
    defer allocator.free(relative);
    try bayer.zrRelativeWithDirections(raw, w, raw.len / w, relative, neutral, directions);
    // Only missing channels use the two estimates.
    // Preserve LibRaw's single-precision truncation at measured sites.
    const scale: f32 = 65535.0 / (16383.0 - 1008.0);
    for (raw, pixels, relative, 0..) |sample, *pixel, other, i| {
        const measured = (i & 1) + ((i / w) & 1);
        inline for (0..3) |c| {
            pixel[c] = if (c == measured)
                @intFromFloat(@as(f32, @floatFromInt(sample -| 1008)) * scale)
            else
                @intCast((@as(u32, pixel[c]) + other[c] + 1) / 2);
        }
    }
}

pub fn cameraFrame(allocator: std.mem.Allocator, payload: []const u8, compression: []const u8, neutral: [3]f64, directions: DirectionMode) ![]Camera {
    const raw = try allocator.alloc(u16, width * height);
    defer allocator.free(raw);
    try decode(payload, compression, raw);
    return fromMosaic(allocator, raw, neutral, directions);
}

pub fn fromMosaic(allocator: std.mem.Allocator, raw: []const u16, neutral: [3]f64, directions: DirectionMode) ![]Camera {
    if (raw.len != width * height) return error.InvalidDimensions;
    const pixels = try allocator.alloc(Camera, raw.len);
    errdefer allocator.free(pixels);
    try reconstruct(allocator, raw, width, pixels, neutral, directions);
    return pixels;
}

const fixture = blk: {
    var record: [46]u8 = @splat(0);
    @memcpy(record[0..12], "F0\x00\x08\x00\x08\x00\x08\x00\x08\x22\x00");
    break :blk record;
};

test "ZR F0 decodes all fifteen difference categories and predicts both row phases" {
    var bytes: [36]u8 = undefined;
    const data = try std.fmt.hexToBytes(&bytes, "fbf7d793223d403f7015ffb0075fff9001fd000ff8003fe7feff7ffffc001fdfcfbefbef");
    var raw: [24]u16 = undefined;
    try unpack(data, &fixture, 6, &raw);
    try std.testing.expectEqualSlices(u16, &.{
        2048, 2049, 2046,  2053,  2054, 2037,
        2080, 1984, 2208,  1728,  2720, 704,
        4096, 6145, 12288, 16383, 4096, 1,
        2081, 1983, 2081,  1983,  2081, 1983,
    }, &raw);
    for (0..data.len) |n| try std.testing.expectError(error.Truncated, unpack(data[0..n], &fixture, 6, &raw));
    bytes[bytes.len - 1] &= 0xfe;
    try std.testing.expectError(error.InvalidPadding, unpack(data, &fixture, 6, &raw));
}

test "ZR F0 requires the known record, complete strip and valid photosites" {
    var raw: [4]u16 = undefined;
    const flat = "\xfb\xef\xbe";
    try unpack(flat, &fixture, 2, &raw);
    try std.testing.expectEqual([4]u16{ 2048, 2048, 2048, 2048 }, raw);
    try std.testing.expectError(error.InvalidDimensions, decode(flat, &fixture, &raw));
    try std.testing.expectError(error.UnsupportedNef, unpack(flat, fixture[0..45], 2, &raw));
    for ([_]usize{ 0, 3, 5, 7, 9, 10 }) |i| {
        var bad = fixture;
        bad[i] ^= 1;
        try std.testing.expectError(error.UnsupportedNef, unpack(flat, &bad, 2, &raw));
    }
    try std.testing.expectError(error.InvalidPadding, unpack(flat ++ "\xff", &fixture, 2, &raw));
    try std.testing.expectError(error.InvalidSample, unpack("\xf1\xff\xfe\xfb\xef", &fixture, 2, &raw));
    try std.testing.expectError(error.InvalidSample, unpack("\xff\xe0\x03\xef\xbe", &fixture, 2, &raw));
}

test "ZR paired reconstruction truncates only measured sites and rounds missing channels half up" {
    const neutral = [3]f64{ 0.55, 1, 0.72 };
    var raw: [12 * 8]u16 = undefined;
    for (&raw, 0..) |*sample, i| sample.* = @intCast(1008 + (937 * i) % 15376);
    // 3279 scales to 9680 in single precision and 9679 after double truncation.
    raw[0..4].* = .{ 1007, 1008, 1010, 3279 };
    raw[12..14].* = .{ 1012, 16383 };
    var pixels: [raw.len]Camera = undefined;
    try reconstruct(std.testing.allocator, &raw, 12, &pixels, neutral, .local);
    try std.testing.expectEqual(0, pixels[0][0]);
    try std.testing.expectEqual(0, pixels[1][1]);
    try std.testing.expectEqual(8, pixels[2][0]);
    try std.testing.expectEqual(9680, pixels[3][1]);
    try std.testing.expectEqual(17, pixels[12][1]);
    try std.testing.expectEqual(65535, pixels[13][2]);
    var a: [raw.len]Camera = undefined;
    var b: [raw.len]Camera = undefined;
    try bayer.zr(&raw, 12, 8, &a, neutral);
    try bayer.zrRelative(&raw, 12, 8, &b, neutral);
    var odd = false;
    for (pixels, a, b, 0..) |pixel, first, second, i| {
        for (0..3) |c| {
            if (c == (i & 1) + ((i / 12) & 1)) continue;
            const sum = @as(u32, first[c]) + second[c];
            odd = odd or sum & 1 != 0;
            try std.testing.expectEqual((sum + 1) / 2, @as(u32, pixel[c]));
        }
    }
    try std.testing.expect(odd);
}

test "ZR shared directions preserve red curvature and measured sites" {
    const w = 10;
    const r = 4 * w + 4;
    const neutral = [3]f64{ 0.40, 1, 0.72 };
    var raw: [w * w]u16 = @splat(3000);
    var local: [raw.len]Camera = undefined;
    var shared: [raw.len]Camera = undefined;

    // Identical horizontal and vertical proposals isolate the curvature
    // term. Applying the Q3 red floor would change the shared result.
    raw[r] += 300;
    try reconstruct(std.testing.allocator, &raw, w, &local, neutral, .local);
    try reconstruct(std.testing.allocator, &raw, w, &shared, neutral, .shared);
    try std.testing.expectEqual(local[r][1], shared[r][1]);

    // A green impulse on one axis separates the two proposals.
    raw[r + 1] += 4000;
    try reconstruct(std.testing.allocator, &raw, w, &local, neutral, .local);
    try reconstruct(std.testing.allocator, &raw, w, &shared, neutral, .shared);
    try std.testing.expect(shared[r][1] > local[r][1]);
    for (local, shared, 0..) |a, b, i| {
        const channel = (i & 1) + ((i / w) & 1);
        try std.testing.expectEqual(a[channel], b[channel]);
    }
}
