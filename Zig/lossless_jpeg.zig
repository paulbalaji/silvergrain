// Horizontal lossless JPEG predictor for 14- and 16-bit camera mosaics (T.81 Annex H).
const std = @import("std");

const Code = struct { bits: u4 = 0, category: u4 = 0 };

// The 14-bit cameras use every category. Converted 16-bit DNGs have
// sparse tables and no category 16 escape. Bound code lengths per layout.
fn table(comptime max_bits: u4, comptime precision: u5, data: []const u8, lut: *[1 << max_bits]Code) !void {
    if (data.len < 17) return error.InvalidTable;
    @memset(lut, .{});
    var cursor: usize = 0;
    var symbol: usize = 16;
    var seen: [if (precision == 14) 15 else 16]bool = @splat(false);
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
    if (precision == 16 and (!seen[15] or cursor == lut.len)) return error.InvalidTable;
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

    fn sample(self: *Scan, comptime max_bits: u4, comptime precision: u5, lut: *const [1 << max_bits]Code, prediction: u16) !u16 {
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
        if (value < 0 or value >= 1 << precision) return error.InvalidSample;
        return @intCast(value);
    }
};

// One shared DC table and predictor 1. The caller checks the frame and scan
// headers. Width counts interleaved samples in one JPEG row, before reordering.
pub fn decodeScan14(
    comptime max_bits: u4,
    comptime components: usize,
    dc: *const [31]u8,
    entropy: []const u8,
    width: usize,
    height: usize,
    pixels: []u16,
) !void {
    return decodeScan(max_bits, 14, components, 1, .{dc}, entropy, width, height, pixels);
}

// Two independent, sparse DC tables in component order. The largest
// observed code has 15 bits, and the first prediction is 32768.
pub fn decodeScan16(
    dc: [2][]const u8,
    entropy: []const u8,
    width: usize,
    height: usize,
    pixels: []u16,
) !void {
    return decodeScan(15, 16, 2, 2, dc, entropy, width, height, pixels);
}

fn decodeScan(
    comptime max_bits: u4,
    comptime precision: u5,
    comptime components: usize,
    comptime tables: usize,
    dc: [tables][]const u8,
    entropy: []const u8,
    width: usize,
    height: usize,
    pixels: []u16,
) !void {
    if (height == 0 or width == 0 or width % components != 0 or
        pixels.len % width != 0 or pixels.len / width != height) return error.InvalidDimensions;
    var lut: [tables][1 << max_bits]Code = undefined;
    for (dc, &lut) |data, *codes| try table(max_bits, precision, data, codes);
    var reader = Scan{ .rest = entropy };
    for (0..height) |y| {
        const base = y * width;
        // Each component starts at half scale, then predicts from its own
        // left neighbour or from above at the beginning of each row.
        for (0..width) |x| {
            const i = base + x;
            const prior = if (x >= components) pixels[i - components] else if (y != 0) pixels[i - width] else 1 << (precision - 1);
            pixels[i] = try reader.sample(max_bits, precision, &lut[x % tables], prior);
        }
    }
    const mask = (@as(u32, 1) << reader.available) - 1;
    if (reader.rest.len != 0 or reader.available > 7 or reader.buffer & mask != mask) return error.InvalidPadding;
}
