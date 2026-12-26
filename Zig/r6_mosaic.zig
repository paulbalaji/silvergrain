//! Stored RGGB codes in the EOS R6 Mark III lossless DNG.
//! Keep the entire sensor, including the margins outside ActiveArea.
const std = @import("std");
const dng = @import("dng_warp.zig");
const tile = @import("r6_tile.zig");
const Ifd = dng.Ifd;
const identity = @import("r6_identity.zig");
const Levels = identity.Levels;

pub const sensor_width = 7144;
pub const sensor_height = 4760;
const side = 256;
const columns = (sensor_width + side - 1) / side;
const rows = (sensor_height + side - 1) / side;
const model = "Canon EOS R6 Mark III\x00";

fn long(ifd: Ifd, tag: u16) !u32 {
    return dng.word(try ifd.read(tag, 4, 1), .little);
}

// Crop and level tags are required here. Compare RATIONAL values exactly.
fn integers(ifd: Ifd, tag: u16, comptime expected: []const u32) !bool {
    const bytes = try ifd.read(tag, 5, expected.len);
    for (expected, 0..) |value, i| {
        const num = dng.word(bytes[i * 8 ..], .little);
        const den = dng.word(bytes[i * 8 + 4 ..], .little);
        if (den == 0 or num != @as(u64, value) * den) return false;
    }
    return true;
}

pub fn rawIfd(data: []const u8) !Ifd {
    if (!std.mem.startsWith(u8, data, "II*\x00\x08\x00\x00\x00")) return error.InvalidHeader;
    const root = try Ifd.init(data, .little, 8);
    if (try long(root, 254) != 1 or
        !std.mem.eql(u8, try root.read(271, 2, 6), "Canon\x00") or
        !std.mem.eql(u8, try root.read(272, 2, model.len), model) or
        !std.mem.eql(u8, try root.read(50708, 2, model.len), model) or
        !std.mem.eql(u8, try root.read(50706, 1, 4), "\x01\x07\x00\x00")) return error.UnsupportedDng;
    _ = try identity.rotated(dng.short(try root.read(274, 3, 1), .little));

    const children = try root.read(330, 4, 5);
    const raw = try Ifd.init(data, .little, dng.word(children, .little));
    for (1..5) |i| {
        const preview = try Ifd.init(data, .little, dng.word(children[i * 4 ..], .little));
        if (try long(preview, 254) != 1) return error.UnsupportedDng;
    }
    // Only the measured tiled layout. Exclude strips, reordered rows,
    // linearization, masked areas and earlier opcode lists.
    for (raw.rows) |*row| switch (dng.short(row, .little)) {
        254, 256...259, 262, 277, 284, 322...325, 33421, 33422 => {},
        50710, 50711, 50713, 50714, 50717...50720, 50733, 50738, 50780, 50829, 51022, 51041 => {},
        else => return error.UnsupportedDng,
    };
    switch (try sensorLevels(root, raw)) {
        inline else => |s| {
            const black = comptime s.black();
            if (!try integers(raw, 50714, &.{ black, black, black, black }) or
                !try raw.matches(50717, &.{s.white()})) return error.UnsupportedDng;
        },
    }
    if (try long(raw, 254) != 0 or try long(raw, 256) != sensor_width or try long(raw, 257) != sensor_height or
        !try raw.matches(258, &.{16}) or !try raw.matches(259, &.{7}) or !try raw.matches(262, &.{32803}) or
        !try raw.matches(277, &.{1}) or !try raw.matches(284, &.{1}) or
        try long(raw, 322) != side or try long(raw, 323) != side or
        !try raw.matches(33421, &.{ 2, 2 }) or !std.mem.eql(u8, try raw.read(33422, 1, 4), "\x00\x01\x01\x02") or
        !std.mem.eql(u8, try raw.read(50710, 1, 3), "\x00\x01\x02") or !try raw.matches(50711, &.{1}) or
        !try raw.matches(50713, &.{ 2, 2 }) or !try raw.unit(50718, &.{ 1, 1 }) or !try raw.unit(50780, &.{1}) or
        !try integers(raw, 50719, &.{ 10, 10 }) or !try integers(raw, 50720, &.{ 6960, 4640 }))
        return error.UnsupportedDng;
    const active = try raw.read(50829, 4, 4);
    for ([_]u32{ 98, 162, sensor_height, sensor_width }, 0..) |v, i| {
        if (dng.word(active[i * 4 ..], .little) != v) return error.UnsupportedDng;
    }
    return raw;
}

pub const Calibration = struct {
    levels: Levels,
    rotated: bool = false,
    neutral: [3]f64,
    diagonal: [3]f64,
    baseline: f64,
    signature: [:0]const u8,
};

fn rationals(root: Ifd, tag: u16, comptime T: type, comptime count: u32) ![count]f64 {
    const bytes = try root.read(tag, if (T == i32) 10 else 5, count);
    var values: [count]f64 = undefined;
    for (&values, 0..) |*value, i| {
        const num = std.mem.readInt(T, bytes[i * 8 ..][0..4], .little);
        const den = std.mem.readInt(T, bytes[i * 8 + 4 ..][0..4], .little);
        if (den <= 0) return error.UnsupportedDng;
        value.* = @as(f64, @floatFromInt(num)) / @as(f64, @floatFromInt(den));
    }
    return values;
}

// Read IFD0 separately from the sensor layout and optical corrections.
pub fn calibration(data: []const u8) !Calibration {
    if (!std.mem.startsWith(u8, data, "II*\x00\x08\x00\x00\x00")) return error.InvalidHeader;
    const root = try Ifd.init(data, .little, 8);
    const raw = try Ifd.init(data, .little, dng.word(try root.read(330, 4, 5), .little));
    var cal = try readCalibration(root, try sensorLevels(root, raw));
    cal.rotated = try identity.rotated(dng.short(try root.read(274, 3, 1), .little));
    return cal;
}

fn sensorLevels(root: Ifd, raw: Ifd) !Levels {
    const tags = try raw.read(50714, 5, 4);
    const num = dng.word(tags, .little);
    const den = dng.word(tags[4..], .little);
    if (den == 0 or num / den > 65535) return error.UnsupportedDng;
    return Levels.parse(try dng.importIso(root), @intCast(num / den));
}

fn readCalibration(root: Ifd, levels: Levels) !Calibration {
    for (root.rows) |*row| switch (dng.short(row, .little)) {
        50729, 52530 => return error.UnsupportedDng, // AsShotWhiteXY or CameraCalibration3
        else => {},
    };
    if (!try root.unit(50727, &.{ 1, 1, 1 })) return error.UnsupportedDng;
    const first = try rationals(root, 50723, i32, 9);
    const second = try rationals(root, 50724, i32, 9);
    for (first, second, 0..) |a, b, i| {
        if (a != b or (if (i % 4 == 0) a <= 0 else a != 0)) return error.UnsupportedDng;
    }

    // The converter rounds AsShotNeutral to six places. Recover Canon's
    // integer gains relative to green exactly as in profile-probe.cpp.
    var neutral = try rationals(root, 50728, u32, 3);
    if (neutral[1] != 1) return error.UnsupportedDng;
    for ([_]usize{ 0, 2 }) |i| {
        if (neutral[i] == 0) return error.UnsupportedDng;
        const gain = @round(1024 / neutral[i]);
        if (gain < 1024 or gain > 16383 or @abs(1024 / gain - neutral[i]) > 6e-7) return error.UnsupportedDng;
        neutral[i] = 1024 / gain;
    }
    const signature = "com.adobe";
    if (!std.mem.eql(u8, try root.read(50931, 2, signature.len + 1), signature ++ "\x00")) return error.UnsupportedDng;
    const baseline = (try rationals(root, 50730, i32, 1))[0];
    if (levels != .base and baseline != levels.baseline()) return error.UnsupportedDng;
    return .{
        .levels = levels,
        .neutral = neutral,
        .diagonal = .{ first[0], first[4], first[8] },
        .baseline = baseline,
        .signature = signature,
    };
}

// All JPEGs decode to a full tile. Only the last column and row contain
// padding, beyond 232 valid columns and 152 valid rows respectively.
fn copyTile(pixels: []u16, width: usize, x: usize, y: usize, scratch: []const u16) void {
    const w = @min(side, width - x);
    const h = @min(side, pixels.len / width - y);
    for (0..h) |i| {
        @memcpy(pixels[(y + i) * width + x ..][0..w], scratch[i * side ..][0..w]);
    }
}

pub fn decode(allocator: std.mem.Allocator, data: []const u8) ![]u16 {
    const raw = try rawIfd(data);
    const offsets = try raw.read(324, 4, columns * rows);
    const counts = try raw.read(325, 4, columns * rows);
    const pixels = try allocator.alloc(u16, sensor_width * sensor_height);
    errdefer allocator.free(pixels);
    const scratch = try allocator.alloc(u16, side * side);
    defer allocator.free(scratch);
    var end: usize = 0;
    for (0..columns * rows) |i| {
        const start: usize = dng.word(offsets[i * 4 ..], .little);
        const count: usize = dng.word(counts[i * 4 ..], .little);
        // Offsets increase in raster order. TIFF alignment bytes after
        // the JPEG end marker are outside the recorded tile byte count.
        if (start < end or count == 0) return error.InvalidTiles;
        const jpeg = try dng.region(data, start, count);
        end = start + count;
        try tile.decode(jpeg, scratch);
        copyTile(pixels, sensor_width, i % columns * side, i / columns * side, scratch);
    }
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

test "R6 mosaic copies interleaved rows and drops right and bottom tile padding" {
    const w = side + sensor_width % side;
    const h = side + sensor_height % side;
    const pixels = try std.testing.allocator.alloc(u16, w * h);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, 0);
    var scratch: [side * side]u16 = undefined;
    for (&scratch, 0..) |*v, i| v.* = @intCast(i);
    copyTile(pixels, w, side, side, &scratch);
    try std.testing.expectEqualSlices(u16, &.{ 0, 1, 2, 3 }, pixels[side * w + side ..][0..4]);
    try std.testing.expectEqual(0, pixels[(h - 1) * w + side - 1]);
    try std.testing.expectEqual(151 * side + 231, pixels[pixels.len - 1]);
}

test "R6 crop requires exact rational coordinates and rejects a missing tag" {
    var data: [42]u8 = @splat(0);
    data[8] = 1;
    dng.field(&data, 10, .little, 50719, 5, 2, 26);
    data[26] = 20;
    data[30] = 2;
    data[34] = 10;
    data[38] = 1;
    const raw = try Ifd.init(&data, .little, 8);
    try std.testing.expect(try integers(raw, 50719, &.{ 10, 10 }));
    data[26] = 21;
    try std.testing.expect(!try integers(raw, 50719, &.{ 10, 10 }));
    data[26] = 20;
    data[38] = 0;
    try std.testing.expect(!try integers(raw, 50719, &.{ 10, 10 }));
    try std.testing.expectError(error.MissingTag, integers(raw, 50720, &.{ 6960, 4640 }));
    try std.testing.expectError(error.InvalidHeader, decode(std.testing.allocator, &data));
}

test "R6 calibration recovers rounded gains and rejects inconsistent metadata" {
    var data: [296]u8 = @splat(0);
    @memcpy(data[0..8], "II*\x00\x08\x00\x00\x00");
    data[8] = 6;
    dng.field(&data, 10, .little, 50723, 10, 9, 86);
    dng.field(&data, 22, .little, 50724, 10, 9, 158);
    dng.field(&data, 34, .little, 50727, 5, 3, 230);
    dng.field(&data, 46, .little, 50728, 5, 3, 254);
    dng.field(&data, 58, .little, 50730, 10, 1, 278);
    dng.field(&data, 70, .little, 50931, 2, 10, 286);
    for (0..9) |i| {
        data[86 + i * 8] = if (i % 4 == 0) 10 else 0;
        data[90 + i * 8] = 10;
    }
    data[86] = 9;
    data[150] = 11;
    @memcpy(data[158..230], data[86..158]);
    for (0..6) |i| data[230 + 4 * i] = 1;
    for ([_]u32{ 500000, 1000000, 615385 }, 0..) |num, i| {
        std.mem.writeInt(u32, data[254 + i * 8 ..][0..4], num, .little);
        std.mem.writeInt(u32, data[258 + i * 8 ..][0..4], 1000000, .little);
    }
    data[278] = 26;
    data[282] = 100;
    @memcpy(data[286..], "com.adobe\x00");

    const result = try readCalibration(try Ifd.init(&data, .little, 8), .base);
    try std.testing.expectEqual([3]f64{ 0.5, 1, 1024.0 / 1664.0 }, result.neutral);
    try std.testing.expectEqual([3]f64{ 0.9, 1, 1.1 }, result.diagonal);
    try std.testing.expectEqual(@as(f64, 0.26), result.baseline);
    try std.testing.expectEqualStrings("com.adobe", result.signature);
    // Mismatched matrices, non-unit balance, wrong green, inexact gain,
    // zero baseline denominator and a missing signature terminator.
    for ([_]usize{ 86, 230, 262, 270, 282, 295 }, [_]u8{ 1, 1, 1, 2, 100, 1 }) |i, mask| {
        var bad = data;
        bad[i] ^= mask;
        try std.testing.expectError(error.UnsupportedDng, readCalibration(try Ifd.init(&bad, .little, 8), .base));
    }
    const root = try Ifd.init(&data, .little, 8);
    try std.testing.expectError(error.UnsupportedDng, readCalibration(root, .high));
    data[278] = 28;
    try std.testing.expectEqual(0.28, (try readCalibration(root, .high)).baseline);
    data[278] = 30;
    try std.testing.expectEqual(0.30, (try readCalibration(root, .low)).baseline);
    data[94] = 1;
    data[166] = 1;
    try std.testing.expectError(error.UnsupportedDng, readCalibration(try Ifd.init(&data, .little, 8), .base));
}
