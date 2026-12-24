// Horizontal lossless JPEG predictor for 14-bit camera mosaics (T.81 Annex H).
const std = @import("std");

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
    if (height == 0 or width == 0 or width % components != 0 or
        pixels.len % width != 0 or pixels.len / width != height) return error.InvalidDimensions;
    const lut = try table(max_bits, dc);
    var reader = Scan{ .rest = entropy };
    for (0..height) |y| {
        const base = y * width;
        // Each component starts at half scale, then predicts from its own
        // left neighbour or from above at the beginning of each row.
        for (0..width) |x| {
            const i = base + x;
            const prior = if (x >= components) pixels[i - components] else if (y != 0) pixels[i - width] else 8192;
            pixels[i] = try reader.sample(max_bits, &lut, prior);
        }
    }
    const mask = (@as(u32, 1) << reader.available) - 1;
    if (reader.rest.len != 0 or reader.available > 7 or reader.buffer & mask != mask) return error.InvalidPadding;
}
