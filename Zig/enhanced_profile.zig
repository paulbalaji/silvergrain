// Offline SDR LookTable experiment. Accept only the observed v1 layout,
// at amount 1. This is independent of the camera profile's own LookTable.
const std = @import("std");
const dcp = @import("dcp.zig");
const maps = @import("dcp_map.zig");
const curves = @import("dcp_curve.zig");
const RGB = [3]f64;
const hues = 36;
const sats = 16;
const vals = 16;
const end = 20 + hues * sats * vals * 12;

fn word(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

pub fn parse(bytes: []const u8) !dcp.Table {
    if (bytes.len < 20) return error.Malformed;
    if (word(bytes, 0) != 0 or word(bytes, 4) != 1 or word(bytes, 8) != hues or
        word(bytes, 12) != sats or word(bytes, 16) != vals) return error.Unsupported;
    if (bytes.len < end + 4) return error.Malformed;
    // Linear value encoding only. No extensions, amount ranges or flags.
    if (word(bytes, end) != 0 or bytes.len != end + 4) return error.Unsupported;
    const table = dcp.Table{
        .hues = hues,
        .sats = sats,
        .vals = vals,
        .srgb = false,
        .bytes = bytes[20..end],
        .endian = .little,
    };
    for (0..vals) |v| {
        for (0..hues) |h| {
            for (0..sats) |s| {
                const shift, const saturation, const value = table.at(h, s, v);
                if (!std.math.isFinite(shift) or !std.math.isFinite(saturation) or !std.math.isFinite(value) or
                    @abs(shift) > 180 or saturation < 0 or value < 0 or (s == 0 and value != 1))
                    return error.Malformed;
            }
        }
    }
    return table;
}

pub const Look = struct {
    table: dcp.Table,
    curve: curves.Curve,
    phone_color: bool = false,

    pub fn map(self: Look, rgb: RGB) RGB {
        return if (self.phone_color) maps.applyPhoneColor(self.table, rgb) else maps.apply(self.table, rgb);
    }

    pub fn deinit(self: Look) void {
        self.curve.deinit(std.heap.page_allocator);
    }

    fn evaluate(curve: curves.Curve, x: f64) f64 {
        const input = maps.encode(std.math.clamp(x, 0, 1));
        return maps.decode(std.math.clamp(curve.eval(input), 0, 1));
    }

    // Apply the composite point curve after the base tone stage. The
    // transfer changes the curve coordinates, not the RGB primaries.
    pub fn finish(self: Look, rgb: RGB) RGB {
        return curves.applyTone(rgb, self.curve, evaluate);
    }
};

/// Borrows the decompressed blob. Copies native-endian normalised f32 pairs.
pub fn init(blob: []const u8, points: []const u8) !Look {
    const table = try parse(blob);
    const curve = try curves.Curve.init(std.heap.page_allocator, .{
        .bytes = points,
        .endian = @import("builtin").cpu.arch.endian(),
    });
    return .{ .table = table, .curve = curve };
}

fn put(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn fixture(bytes: []u8) void {
    @memset(bytes, 0);
    put(bytes, 4, 1);
    put(bytes, 8, hues);
    put(bytes, 12, sats);
    put(bytes, 16, vals);
    for (0..hues * sats * vals) |i| {
        put(bytes, 24 + i * 12, @bitCast(@as(f32, 1)));
        put(bytes, 28 + i * 12, @bitCast(@as(f32, 1)));
    }
}

test "LookTable uses saturation-fastest ordering and linear value interpolation" {
    var bytes: [end + 4]u8 = undefined;
    fixture(&bytes);
    // Rotate saturated green at the highest value to blue.
    put(&bytes, 20 + ((15 * hues + 12) * sats + 15) * 12, @bitCast(@as(f32, 120)));
    const points = [_]f32{ 0, 0, 1, 1 };
    const look = try init(&bytes, std.mem.asBytes(&points));
    defer look.deinit();
    const half = 14.5 / 15.0;
    try std.testing.expectEqual(RGB{ 0, 0, 1 }, maps.apply(look.table, .{ 0, 1, 0 }));
    try std.testing.expectEqual(RGB{ 0, half, half }, maps.apply(look.table, .{ 0, half, 0 }));
}

test "finish evaluates the sRGB point curve on extremes and preserves the middle fraction" {
    var bytes: [end + 4]u8 = undefined;
    fixture(&bytes);
    const points = [_]f32{ 0, 0, 0.5, 0.75, 1, 1 };
    const look = try init(&bytes, std.mem.asBytes(&points));
    defer look.deinit();
    // The point (0.5, 0.75) expressed in linear light.
    const x = 0.21404114048223255;
    const y = 0.5225215539683921;
    const result = look.finish(.{ x / 4.0, x, 0 });
    for (result, RGB{ y / 4.0, y, 0 }) |actual, expected|
        try std.testing.expectApproxEqAbs(expected, actual, 1e-12);
    for (look.finish(@splat(x))) |grey|
        try std.testing.expectApproxEqAbs(y, grey, 1e-12);
}

test "finish clamps spline overshoot and rejects invalid point data" {
    var bytes: [end + 4]u8 = undefined;
    fixture(&bytes);
    const points = [_]f32{ 0, 0, 0.5, 1, 1, 1 };
    const raw = std.mem.asBytes(&points);
    try std.testing.expectError(error.InvalidCurve, init(&bytes, raw[0..15]));
    const duplicate = [_]f32{ 0, 0, 0, 1 };
    try std.testing.expectError(error.InvalidCurve, init(&bytes, std.mem.asBytes(&duplicate)));
    const look = try init(&bytes, raw);
    defer look.deinit();
    try std.testing.expect(look.curve.eval(maps.encode(0.5)) > 1);
    try std.testing.expectEqual(RGB{ 1, 1, 1 }, look.finish(@splat(0.5)));
}

test "unsupported layouts and malformed adjustments fail closed" {
    var bytes: [end + 8]u8 = undefined;
    fixture(&bytes);
    const data = bytes[0 .. end + 4];
    try std.testing.expectError(error.Malformed, parse(data[0..end]));
    try std.testing.expectError(error.Unsupported, parse(&bytes));
    for ([_]usize{ 0, 4, 8, 12, 16, end }) |offset| {
        const old = word(data, offset);
        put(data, offset, old + 1);
        try std.testing.expectError(error.Unsupported, parse(data));
        put(data, offset, old);
    }
    put(data, 28, 0);
    try std.testing.expectError(error.Malformed, parse(data));
    put(data, 28, @bitCast(@as(f32, 1)));
    put(data, end - 4, 0x7fc00000);
    try std.testing.expectError(error.Malformed, parse(data));
}
