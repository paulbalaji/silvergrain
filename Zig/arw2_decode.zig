//! Offline full-size ILCE-7M4 compressed ARW2 sensor decode.
const std = @import("std");

// A 32-pixel run stores its even sites first, then its odd sites. Each
// little-endian packet places two absolute samples among 14 differences.
const Packet = packed struct(u128) {
    high: u11,
    low: u11,
    high_index: u4,
    low_index: u4,
    differences: u98,
};

const Levels = [2048]u16;

fn levels(curve: [4]u16) !Levels {
    var previous: u16 = 0;
    for (curve) |word| {
        if (word <= previous or word >= 1 << 14 or word & 3 != 0) return error.InvalidCurve;
        previous = word;
    }

    // The four knees in tag 0x7010 use quarter-steps on the 12-bit
    // input axis. Each knee doubles the slope. Expand the even input
    // codes only, retaining values above sensor white for the caller.
    var lut: Levels = undefined;
    for (&lut, 0..) |*value, i| {
        const x: u16 = @intCast(i * 2);
        value.* = x;
        inline for (curve, 0..) |word, j| value.* += (x -| (word >> 2)) << j;
    }
    return lut;
}

fn unpack(data: *const [32]u8, lut: *const Levels, out: *[32]u16) !void {
    for (0..2) |parity| {
        const bytes = data[parity * 16 ..][0..16];
        const packet: Packet = @bitCast(std.mem.readInt(u128, bytes, .little));
        if (packet.high < packet.low or packet.high_index == packet.low_index) return error.InvalidPacket;

        const bits = @bitSizeOf(u11) - @clz(packet.high - packet.low);
        const shift = bits -| 7;
        var differences = packet.differences;
        for (0..16) |i| {
            const code = if (i == packet.high_index) packet.high else if (i == packet.low_index) packet.low else blk: {
                const delta: u7 = @truncate(differences);
                differences >>= 7;
                // Rounding can carry a difference above the stored high.
                const sample = packet.low + (@as(u16, delta) << shift);
                break :blk @min(sample, 2047);
            };
            out[2 * i + parity] = lut[code];
        }
    }
}

/// Decode one complete strip, including all twelve right padding columns.
pub fn decode(payload: []const u8, curve: [4]u16, out: []u16) !void {
    if (payload.len != @import("arw2_input.zig").strip_size or out.len != payload.len) return error.InvalidDimensions;
    const lut = try levels(curve);
    var start: usize = 0;
    while (start < payload.len) : (start += 32) {
        try unpack(payload[start..][0..32], &lut, out[start..][0..32]);
    }
}

const test_curve = [4]u16{ 8000, 10400, 12900, 14100 };

test "ARW2 expansion preserves odd knees and codes above sensor white" {
    const lut = try levels(test_curve);
    try std.testing.expectEqualSlices(u16, &.{ 3196, 3200, 3208 }, lut[1299..1302]);
    try std.testing.expectEqualSlices(u16, &.{ 5696, 5708 }, lut[1612..1614]);
    try std.testing.expectEqualSlices(u16, &.{ 8092, 8116 }, lut[1762..1764]);
    try std.testing.expectEqual(16628, lut[2029]);
}

test "ARW2 interleaves both parities and consumes all fourteen differences" {
    // Synthetic even packet spans 245..372, with the high at index 0.
    // Odd spans 263..2047, with the low at index 1 and a final 112
    // difference that rounds beyond the representable 11-bit range.
    var bytes: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&bytes, "74a90764403020140c074442b16034fc" ++ "ff3f884780d2f2fd804464b43b26bfe1");
    var out: [32]u16 = undefined;
    const lut = try levels(test_curve);
    try unpack(&bytes, &lut, &out);
    try std.testing.expectEqualSlices(u16, &.{
        744, 558,   492, 526,   494, 1166,  496, 1966,
        498, 3020,  500, 3084,  502, 3148,  504, 3608,
        506, 4120,  490, 5272,  508, 7916,  510, 10804,
        512, 11316, 514, 16948, 516, 17204, 742, 17204,
    }, &out);
}

test "ARW2 quantisation changes at each power of two and permits flat packets" {
    var bytes: [32]u8 = @splat(0);
    var out: [32]u16 = undefined;
    const lut = try levels(test_curve);
    for ([_]u16{ 0, 127, 128, 255, 256, 511, 512, 1023, 1024 }, [_]u16{ 0, 1, 2, 2, 4, 4, 8, 8, 16 }) |span, step| {
        // Low at 0, high at 15, first difference 1 except for a flat packet.
        const first: u32 = if (span == 0) 0 else 1 << 30;
        std.mem.writeInt(u32, bytes[0..4], first | (15 << 22) | (256 << 11) | (256 + span), .little);
        @memcpy(bytes[16..], bytes[0..16]);
        try unpack(&bytes, &lut, &out);
        try std.testing.expectEqual(2 * (256 + step), out[2]);
        try std.testing.expectEqual(lut[256 + span], out[31]);
    }
}

test "ARW2 rejects incomplete frames, invalid knees and impossible extrema" {
    var bytes: [32]u8 = @splat(0);
    var out: [32]u16 = undefined;
    try std.testing.expectError(error.InvalidDimensions, decode(&bytes, test_curve, &out));
    try std.testing.expectError(error.InvalidCurve, levels(.{ 8000, 8000, 12900, 14100 }));
    try std.testing.expectError(error.InvalidCurve, levels(.{ 8000, 10400, 12901, 14100 }));
    try std.testing.expectError(error.InvalidCurve, levels(.{ 8000, 10400, 12900, 16384 }));
    const lut = try levels(test_curve);
    try std.testing.expectError(error.InvalidPacket, unpack(&bytes, &lut, &out));
    std.mem.writeInt(u32, bytes[0..4], (15 << 22) | (1 << 11), .little);
    try std.testing.expectError(error.InvalidPacket, unpack(&bytes, &lut, &out));
}
