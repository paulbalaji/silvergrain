// Original GR III DNG, with a single lossless RGGB strip. The
// default crop is relative to the active area, not the padded sensor.
const std = @import("std");
const dng = @import("dng_warp.zig");
const Ifd = dng.Ifd;

pub const sensor_width = 6112;
pub const sensor_height = 4064;
pub const active_width = 6020;
pub const active_height = 4024;
pub const left = 58;
pub const top = 28;
pub const crop_x = 10;
pub const crop_y = 12;
pub const width = 6000;
pub const height = 4000;

// Measured BlackLevel and WhiteLevel pairs. ISO alone cannot select them.
pub const levels = [_][2]u16{
    .{ 64, 16314 },
    .{ 64, 16312 },
    .{ 128, 16249 },
    .{ 128, 16122 },
    .{ 256, 15867 },
    .{ 512, 15355 },
};

pub const Input = struct {
    payload: []const u8,
    neutral: [3]f64,
    baseline: f64,
    black: u16,
    white: u16,
    orientation: u16,
};

pub fn dimensions(orientation: u16) [2]usize {
    return if (orientation == 6 or orientation == 8) .{ height, width } else .{ width, height };
}

fn long(ifd: Ifd, tag: u16) !u32 {
    return dng.word(try ifd.read(tag, 4, 1), .little);
}

fn longs(ifd: Ifd, tag: u16, comptime expected: []const u32) !bool {
    const bytes = try ifd.read(tag, 4, expected.len);
    for (expected, 0..) |v, i| if (dng.word(bytes[i * 4 ..], .little) != v) return false;
    return true;
}

fn sensorLevels(raw: Ifd) ![2]u16 {
    const bytes = try raw.read(50714, 4, 4);
    const black = dng.word(bytes, .little);
    for (1..4) |i| if (dng.word(bytes[i * 4 ..], .little) != black) return error.UnsupportedDng;
    const white = try long(raw, 50717);
    for (levels) |pair| if (black == pair[0] and white == pair[1]) return pair;
    return error.UnsupportedDng;
}

fn asShot(root: Ifd) ![3]f64 {
    const bytes = try root.read(50728, 5, 3);
    var neutral: [3]f64 = undefined;
    for (&neutral, 0..) |*value, i| {
        const num = dng.word(bytes[i * 8 ..], .little);
        const den = dng.word(bytes[i * 8 + 4 ..], .little);
        if (num == 0 or num > den or (i == 1 and num != den)) return error.UnsupportedDng;
        // Match the probe's two single-precision roundings (DNG neutral,
        // then LibRaw cam_mul) before recovering the neutral in double.
        const ratio: f32 = @as(f32, @floatFromInt(num)) / @as(f32, @floatFromInt(den));
        if (ratio < 0.001) return error.UnsupportedDng;
        const gain: f32 = 1 / ratio;
        value.* = 1 / @as(f64, gain);
    }
    return neutral;
}

fn rootIfd(data: []const u8) !Ifd {
    if (!std.mem.startsWith(u8, data, "II*\x00\x08\x00\x00\x00")) return error.InvalidHeader;
    return Ifd.init(data, .little, 8);
}

// Read EXIF for import defaults or Monochrome contrast after validating the layout.
pub fn importIso(data: []const u8) !u16 {
    return dng.importIso(try rootIfd(data));
}

pub fn parse(data: []const u8) !Input {
    const root = try rootIfd(data);
    const orientation = dng.short(try root.read(274, 3, 1), .little);
    if (try long(root, 254) != 1 or (orientation != 1 and orientation != 6 and orientation != 8) or
        !std.mem.eql(u8, try root.read(271, 2, 30), "RICOH IMAGING COMPANY, LTD.  \x00") or
        !std.mem.eql(u8, try root.read(272, 2, 20), "RICOH GR III       \x00") or
        !std.mem.eql(u8, try root.read(50708, 2, 13), "RICOH GR III\x00") or
        !std.mem.eql(u8, try root.read(50706, 1, 4), "\x01\x02\x00\x00"))
        return error.UnsupportedDng;

    // Use the supplied DCP. Decline additional camera calibration, alternate
    // white balance, embedded XMP edits and unsupported DNG adjustments.
    for (root.rows) |*row| switch (dng.short(row, .little)) {
        254, 256...259, 262, 271...274, 277...279, 282...284, 296, 305, 306, 330, 33432, 34665, 34853 => {},
        50706, 50708, 50721, 50722, 50727, 50728, 50730...50732, 50734, 50740, 50778, 50779, 50970 => {},
        50707 => {
            const version = dng.word(try root.read(50707, 1, 4), .big);
            if (version < 0x01000000 or version > 0x01020000) return error.UnsupportedDng;
        },
        else => return error.UnsupportedDng,
    };
    if (!try root.matches(50778, &.{17}) or !try root.matches(50779, &.{21}) or
        !try root.unit(50727, &.{ 1, 1, 1 }) or !try root.unit(50731, &.{1}) or
        !try root.unit(50732, &.{1}) or !try root.unit(50734, &.{1})) return error.UnsupportedDng;
    const exposure = try root.read(50730, 10, 1);
    const num = std.mem.readInt(i32, exposure[0..4], .little);
    const den = std.mem.readInt(i32, exposure[4..8], .little);
    if (den <= 0) return error.UnsupportedDng;
    const baseline = @as(f64, @floatFromInt(num)) / @as(f64, @floatFromInt(den));
    if (@abs(baseline) > 4) return error.UnsupportedDng;

    const children = try root.read(330, 4, 2);
    const raw = try Ifd.init(data, .little, dng.word(children, .little));
    const preview = try Ifd.init(data, .little, dng.word(children[4..], .little));
    if (try long(preview, 254) != 1 or try long(raw, 254) != 0) return error.UnsupportedDng;
    // Reject tiles, reordering, linearisation, black deltas and opcodes.
    for (raw.rows) |*row| switch (dng.short(row, .little)) {
        254, 256...259, 262, 273, 277...279, 282...284, 296, 33421, 33422 => {},
        50711, 50713, 50714, 50717...50720, 50733, 50738, 50829 => {},
        else => return error.UnsupportedDng,
    };
    if (try long(raw, 256) != sensor_width or try long(raw, 257) != sensor_height or
        !try raw.matches(258, &.{14}) or !try raw.matches(259, &.{7}) or
        !try raw.matches(262, &.{32803}) or !try raw.matches(277, &.{1}) or
        try long(raw, 278) != sensor_height or !try raw.matches(284, &.{1}) or
        !try raw.matches(33421, &.{ 2, 2 }) or !std.mem.eql(u8, try raw.read(33422, 1, 4), "\x00\x01\x01\x02") or
        !try raw.matches(50711, &.{1}) or !try raw.matches(50713, &.{ 2, 2 }) or
        !try raw.unit(50718, &.{ 1, 1 }) or !try longs(raw, 50719, &.{ crop_x, crop_y }) or
        !try longs(raw, 50720, &.{ width, height }) or try long(raw, 50733) != 0 or
        !try longs(raw, 50829, &.{ top, left, top + active_height, left + active_width }))
        return error.UnsupportedDng;

    const black, const white = try sensorLevels(raw);
    const payload = try dng.region(data, try long(raw, 273), try long(raw, 279));
    if (!std.mem.startsWith(u8, payload, "\xff\xd8") or !std.mem.endsWith(u8, payload, "\xff\xd9"))
        return error.UnsupportedJpeg;
    return .{
        .payload = payload,
        .neutral = try asShot(root),
        .baseline = baseline,
        .black = black,
        .white = white,
        .orientation = orientation,
    };
}

pub fn fixture() [660]u8 {
    var data: [660]u8 = @splat(0);
    @memcpy(data[0..8], "II*\x00\x08\x00\x00\x00");
    data[8] = 12;
    dng.field(&data, 10, .little, 254, 4, 1, 1);
    dng.field(&data, 22, .little, 271, 2, 30, 480);
    dng.field(&data, 34, .little, 272, 2, 20, 510);
    dng.field(&data, 46, .little, 274, 3, 1, 1);
    dng.field(&data, 58, .little, 330, 4, 2, 544);
    dng.field(&data, 70, .little, 50706, 1, 4, 0x201);
    dng.field(&data, 82, .little, 50708, 2, 13, 530);
    dng.field(&data, 94, .little, 50727, 5, 3, 552);
    dng.field(&data, 106, .little, 50728, 5, 3, 576);
    dng.field(&data, 118, .little, 50730, 10, 1, 600);
    dng.field(&data, 130, .little, 50778, 3, 1, 17);
    dng.field(&data, 142, .little, 50779, 3, 1, 21);
    data[176] = 21;
    dng.field(&data, 178, .little, 254, 4, 1, 0);
    dng.field(&data, 190, .little, 256, 4, 1, 6112);
    dng.field(&data, 202, .little, 257, 4, 1, 4064);
    dng.field(&data, 214, .little, 258, 3, 1, 14);
    dng.field(&data, 226, .little, 259, 3, 1, 7);
    dng.field(&data, 238, .little, 262, 3, 1, 32803);
    dng.field(&data, 250, .little, 273, 4, 1, 656);
    dng.field(&data, 262, .little, 277, 3, 1, 1);
    dng.field(&data, 274, .little, 278, 4, 1, 4064);
    dng.field(&data, 286, .little, 279, 4, 1, 4);
    dng.field(&data, 298, .little, 284, 3, 1, 1);
    dng.field(&data, 310, .little, 33421, 3, 2, 0x20002);
    dng.field(&data, 322, .little, 33422, 1, 4, 0x02010100);
    dng.field(&data, 334, .little, 50711, 3, 1, 1);
    dng.field(&data, 346, .little, 50713, 3, 2, 0x20002);
    dng.field(&data, 358, .little, 50714, 4, 4, 608);
    dng.field(&data, 370, .little, 50717, 4, 1, 16314);
    dng.field(&data, 382, .little, 50719, 4, 2, 624);
    dng.field(&data, 394, .little, 50720, 4, 2, 632);
    dng.field(&data, 406, .little, 50733, 4, 1, 0);
    dng.field(&data, 418, .little, 50829, 4, 4, 640);
    data[448] = 1;
    dng.field(&data, 450, .little, 254, 4, 1, 1);
    @memcpy(data[480..510], "RICOH IMAGING COMPANY, LTD.  \x00");
    @memcpy(data[510..530], "RICOH GR III       \x00");
    @memcpy(data[530..543], "RICOH GR III\x00");
    for ([_]u32{
        176, 448, 1,    1,    1,   1,   1,                          1,
        256, 678, 256,  256,  256, 442, @bitCast(@as(i32, -33177)), 65536,
        64,  64,  64,   64,   10,  12,  6000,                       4000,
        28,  58,  4052, 6078,
    }, 0..) |v, i| std.mem.writeInt(u32, data[544 + i * 4 ..][0..4], v, .little);
    @memcpy(data[656..], "\xff\xd8\xff\xd9");
    return data;
}

test "GR III reads the first SubIFD strip, signed baseline and probe camera neutral" {
    const data = fixture();
    const input = try parse(&data);
    try std.testing.expectEqualSlices(u8, data[656..], input.payload);
    try std.testing.expectEqual([3]f64{ 0.3775811209439528, 1, 0.5791855603514493 }, input.neutral);
    try std.testing.expectEqual(-0.5062408447265625, input.baseline);
    try std.testing.expectEqual(1, input.orientation);
    try std.testing.expectEqual([2]usize{ 6000, 4000 }, dimensions(input.orientation));
    try std.testing.expectEqual(64, input.black);
    try std.testing.expectEqual(16314, input.white);
    for (0..data.len) |end| {
        if (parse(data[0..end])) |_| return error.ExpectedRejection else |_| {}
    }
}

test "GR III accepts both quarter turns and rejects other orientations" {
    var data = fixture();
    for ([_]u8{ 6, 8 }) |orientation| {
        data[54] = orientation;
        const input = try parse(&data);
        try std.testing.expectEqual(orientation, input.orientation);
        try std.testing.expectEqual([2]usize{ 4000, 6000 }, dimensions(input.orientation));
    }
    for ([_]u8{ 0, 2, 3, 4, 5, 7, 9 }) |unsupported| {
        data[54] = unsupported;
        try std.testing.expectError(error.UnsupportedDng, parse(&data));
    }
}

test "GR III requires uniform black and a measured white for that black" {
    var data = fixture();
    for (levels) |pair| {
        for (0..4) |i| std.mem.writeInt(u32, data[608 + i * 4 ..][0..4], pair[0], .little);
        dng.field(&data, 370, .little, 50717, 4, 1, pair[1]);
        const input = try parse(&data);
        try std.testing.expectEqual(pair[0], input.black);
        try std.testing.expectEqual(pair[1], input.white);
    }
    data = fixture();
    for ([_]u32{ 16313, 16249, 0x10000 + 16314 }) |white| {
        dng.field(&data, 370, .little, 50717, 4, 1, white);
        try std.testing.expectError(error.UnsupportedDng, parse(&data));
    }
}

test "GR III rejects changed layout, calibration and strip bounds" {
    const original = fixture();
    for ([_]usize{
        54,  78,  138, 150, 186, 198, 210, 222, 234, 246, 270, 282, 306,
        318, 330, 342, 354, 378, 414, 458, 480, 510, 530, 552, 584, 608,
        620, 624, 636, 640, 652,
    }) |offset| {
        var data = original;
        data[offset] ^= 1;
        try std.testing.expectError(error.UnsupportedDng, parse(&data));
    }
    for ([_]usize{ 576, 580, 604 }) |offset| {
        var data = original;
        @memset(data[offset..][0..4], 0);
        try std.testing.expectError(error.UnsupportedDng, parse(&data));
    }
    var data = original;
    dng.field(&data, 94, .little, 50723, 10, 9, 552);
    try std.testing.expectError(error.UnsupportedDng, parse(&data));
    data = original;
    data[176] += 1;
    for ([_]u16{ 50974, 51008, 51009, 51022, 52547 }) |tag| {
        dng.field(&data, 430, .little, tag, 4, 1, 1);
        try std.testing.expectError(error.UnsupportedDng, parse(&data));
    }
    data = original;
    data[659] = 0;
    try std.testing.expectError(error.UnsupportedJpeg, parse(&data));
    dng.field(&data, 250, .little, 273, 4, 1, 0xffffffff);
    try std.testing.expectError(error.InvalidOffset, parse(&data));
    dng.field(&data, 250, .little, 273, 4, 2, 656);
    try std.testing.expectError(error.InvalidDirectory, parse(&data));
}

test "GR III declines embedded XMP and unsupported minimum reader versions" {
    var data = fixture();
    data[8] += 1;
    @memmove(data[82..166], data[70..154]);
    dng.field(&data, 370, .little, 50717, 4, 1, 16312);
    dng.field(&data, 70, .little, 700, 1, 4, 1);
    try std.testing.expectError(error.UnsupportedDng, parse(&data));
    @memcpy(data[70..82], data[82..94]);
    dng.field(&data, 82, .little, 50707, 1, 4, 0x201);
    _ = try parse(&data);
    data[91] = 3;
    try std.testing.expectError(error.UnsupportedDng, parse(&data));
    data[84] = 4;
    try std.testing.expectError(error.InvalidDirectory, parse(&data));
}

test "GR III only requires a valid EXIF ISO for import" {
    var data: [678]u8 = @splat(0);
    data[0..660].* = fixture();
    _ = try parse(&data);
    try std.testing.expectError(error.MissingTag, importIso(&data));

    data[8] += 1;
    @memmove(data[82..166], data[70..154]);
    dng.field(&data, 70, .little, 34665, 4, 1, 660);
    data[660] = 1;
    dng.field(&data, 662, .little, 34855, 3, 1, 100);
    _ = try parse(&data);
    try std.testing.expectEqual(100, try importIso(&data));
    for ([_]u16{ 0, 65535 }) |bad| {
        dng.field(&data, 662, .little, 34855, 3, 1, bad);
        try std.testing.expectError(error.UnsupportedDng, importIso(&data));
        _ = try parse(&data);
    }
    dng.field(&data, 662, .little, 34855, 3, 2, 100);
    try std.testing.expectError(error.InvalidDirectory, importIso(&data));
    _ = try parse(&data);
    dng.field(&data, 70, .little, 34665, 4, 1, 0xffffffff);
    try std.testing.expectError(error.InvalidOffset, importIso(&data));
    _ = try parse(&data);
}

test "GR III requires unit DNG baseline sharpness when present" {
    var data = fixture();
    data[8] += 1;
    @memmove(data[142..166], data[130..154]);
    dng.field(&data, 130, .little, 50732, 5, 1, 468);
    data[468] = 1;
    data[472] = 1;
    _ = try parse(&data);
    data[468] = 2;
    try std.testing.expectError(error.UnsupportedDng, parse(&data));
}
