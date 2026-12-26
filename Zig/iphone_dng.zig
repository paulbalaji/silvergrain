// Measured 48 MP iPhone 18 Pro rear modules. Read the linear RGB SubIFD
// in sensor order. JPEG syntax and decoding belong to iphone_jpeg.zig.
const std = @import("std");
const dng = @import("dng_warp.zig");
const Ifd = dng.Ifd;
const models = @import("dcp_neutral.zig").iphone_models;

pub const Input = struct {
    model: [:0]const u8,
    first: [9]f64,
    second: [9]f64,
    analog: [3]f64,
    baseline: f64,
    lut: [1024]u16,
    tiles: [48][]const u8,
};

fn long(ifd: Ifd, tag: u16) !u32 {
    return dng.word(try ifd.read(tag, 4, 1), .big);
}

fn module(root: Ifd) ![:0]const u8 {
    inline for (models) |name| {
        if (root.read(50708, 2, name.len + 1)) |text| {
            if (std.mem.eql(u8, text, name[0 .. name.len + 1])) return name;
        } else |_| {}
    }
    return error.UnsupportedDng;
}

fn rationals(root: Ifd, tag: u16, comptime T: type, comptime count: u32) ![count]f64 {
    const bytes = try root.read(tag, if (T == i32) 10 else 5, count);
    var values: [count]f64 = undefined;
    for (&values, 0..) |*value, i| {
        const num = std.mem.readInt(T, bytes[8 * i ..][0..4], .big);
        const den = std.mem.readInt(T, bytes[8 * i + 4 ..][0..4], .big);
        if (den <= 0) return error.UnsupportedDng;
        value.* = @as(f64, @floatFromInt(num)) / @as(f64, @floatFromInt(den));
    }
    return values;
}

pub fn linearImage(root: Ifd) !Ifd {
    // The full-size primary image is a preview. The second SubIFD is a
    // semantic mask, unused by the controlled Adobe Standard rendering.
    const children = try root.read(330, 4, 2);
    const raw = try Ifd.init(root.data, .big, dng.word(children, .big));
    const mask = try Ifd.init(root.data, .big, dng.word(children[4..], .big));
    if (try long(mask, 254) != 65540 or try long(raw, 254) != 0 or
        try long(raw, 256) != 8064 or try long(raw, 257) != 6048 or
        !try raw.matches(258, &.{ 10, 10, 10 }) or !try raw.matches(259, &.{7}) or
        !try raw.matches(262, &.{34892}) or !try raw.matches(277, &.{3}) or
        !try raw.matches(284, &.{1}) or try long(raw, 322) != 1008 or try long(raw, 323) != 1008 or
        !try raw.matches(50714, &.{ 0, 0, 0 }) or !try raw.matches(50717, &.{ 65535, 65535, 65535 }))
        return error.UnsupportedDng;

    // Decline crops, opcodes, extra transforms and non-unsigned samples.
    for (raw.rows) |*row| switch (dng.short(row, .big)) {
        254, 256...259, 262, 277, 284, 322...325, 50712, 50714, 50717, 51041, 51110, 52525 => {},
        274 => if (!try raw.matches(274, &.{6})) return error.UnsupportedDng,
        317 => if (!try raw.matches(317, &.{1})) return error.UnsupportedDng,
        339 => if (!try raw.matches(339, &.{ 1, 1, 1 })) return error.UnsupportedDng,
        else => return error.UnsupportedDng,
    };
    return raw;
}

// Only return a static name from the supported rear modules, never a
// string borrowed from the file. The host uses it to locate Adobe Standard.
pub export fn sg_iphone_profile_model(bytes: [*]const u8, len: usize) ?[*:0]const u8 {
    const input = parse(bytes[0..len]) catch return null;
    return input.model.ptr;
}

pub fn parse(data: []const u8) !Input {
    if (data.len < 8 or !std.mem.startsWith(u8, data, "MM\x00*")) return error.InvalidHeader;
    const offset: usize = dng.word(data[4..], .big);
    const root = try Ifd.init(data, .big, offset);
    if (dng.word(data[offset + 2 + root.rows.len * 12 ..], .big) != 0 or
        try long(root, 254) != 1 or !try root.matches(274, &.{6}) or
        !std.mem.eql(u8, try root.read(50706, 1, 4), "\x01\x06\x00\x00") or
        !std.mem.eql(u8, try root.read(271, 2, 6), "Apple\x00") or
        !std.mem.eql(u8, try root.read(272, 2, 14), "iPhone 18 Pro\x00") or
        !std.mem.eql(u8, try root.read(50936, 2, 29), "Apple Embedded Color Profile\x00") or
        !try root.matches(50778, &.{17}) or !try root.matches(50779, &.{21}))
        return error.UnsupportedDng;
    for (root.rows) |*row| switch (dng.short(row, .big)) {
        254, 256...259, 262, 271...274, 277...279, 305, 306, 330, 34665, 34853 => {},
        50707 => {
            const version = dng.word(try root.read(50707, 1, 4), .big);
            if (version < 0x01000000 or version > 0x01060000) return error.UnsupportedDng;
        },
        50706, 50708, 50721, 50722, 50727, 50728, 50730, 50732, 50778, 50779, 50935, 50936, 50940 => {},
        else => return error.UnsupportedDng,
    };

    var input: Input = undefined;
    input.model = try module(root);
    // iphoneNeutral validates both matrices before interpolating the white.
    input.first = try rationals(root, 50721, i32, 9);
    input.second = try rationals(root, 50722, i32, 9);
    input.analog = try rationals(root, 50727, u32, 3);
    input.baseline = (try rationals(root, 50730, i32, 1))[0];
    const neutral = try rationals(root, 50728, u32, 3);
    if (input.analog[0] <= 0 or input.analog[1] != 1 or input.analog[2] <= 0 or
        !std.mem.eql(f64, &neutral, &.{ 1, 1, 1 }) or @abs(input.baseline) > 32)
        return error.UnsupportedDng;

    const raw = try linearImage(root);
    const bytes = try raw.read(50712, 3, input.lut.len);
    for (&input.lut, 0..) |*entry, i| {
        entry.* = dng.short(bytes[2 * i ..], .big);
        if (i != 0 and entry.* <= input.lut[i - 1]) return error.UnsupportedDng;
    }
    if (input.lut[0] != 0 or input.lut[1023] != 65535) return error.UnsupportedDng;

    const offsets = try raw.read(324, 4, input.tiles.len);
    const counts = try raw.read(325, 4, input.tiles.len);
    var end: usize = 0;
    for (&input.tiles, 0..) |*tile, i| {
        const start: usize = dng.word(offsets[4 * i ..], .big);
        const count = dng.word(counts[4 * i ..], .big);
        if (start < end or count == 0) return error.InvalidOffset;
        tile.* = try dng.region(data, start, count);
        end = start + count;
    }
    return input;
}

pub fn fixture(name: []const u8) [3548]u8 {
    var data: [3548]u8 = @splat(0);
    @memcpy(data[0..8], "MM\x00*\x00\x00\x00\x08");
    data[9] = 15;
    dng.field(&data, 10, .big, 254, 4, 1, 1);
    dng.field(&data, 22, .big, 271, 2, 6, 420);
    dng.field(&data, 34, .big, 272, 2, 14, 426);
    dng.field(&data, 46, .big, 274, 3, 1, 6 << 16);
    dng.field(&data, 58, .big, 330, 4, 2, 504);
    dng.field(&data, 70, .big, 50706, 1, 4, 0x01060000);
    dng.field(&data, 82, .big, 50708, 2, @intCast(name.len + 1), 440);
    dng.field(&data, 94, .big, 50721, 10, 9, 512);
    dng.field(&data, 106, .big, 50722, 10, 9, 584);
    dng.field(&data, 118, .big, 50727, 5, 3, 656);
    dng.field(&data, 130, .big, 50728, 5, 3, 680);
    dng.field(&data, 142, .big, 50730, 10, 1, 704);
    dng.field(&data, 154, .big, 50778, 3, 1, 17 << 16);
    dng.field(&data, 166, .big, 50779, 3, 1, 21 << 16);
    dng.field(&data, 178, .big, 50936, 2, 29, 474);
    data[201] = 16;
    dng.field(&data, 202, .big, 254, 4, 1, 0);
    dng.field(&data, 214, .big, 256, 4, 1, 8064);
    dng.field(&data, 226, .big, 257, 4, 1, 6048);
    dng.field(&data, 238, .big, 258, 3, 3, 712);
    dng.field(&data, 250, .big, 259, 3, 1, 7 << 16);
    dng.field(&data, 262, .big, 262, 3, 1, 34892 << 16);
    dng.field(&data, 274, .big, 277, 3, 1, 3 << 16);
    dng.field(&data, 286, .big, 284, 3, 1, 1 << 16);
    dng.field(&data, 298, .big, 322, 4, 1, 1008);
    dng.field(&data, 310, .big, 323, 4, 1, 1008);
    dng.field(&data, 322, .big, 324, 4, 48, 2780);
    dng.field(&data, 334, .big, 325, 4, 48, 2972);
    dng.field(&data, 346, .big, 50712, 3, 1024, 730);
    dng.field(&data, 358, .big, 50714, 3, 3, 718);
    dng.field(&data, 370, .big, 50717, 3, 3, 724);
    dng.field(&data, 382, .big, 51110, 4, 1, 0);
    data[401] = 1;
    dng.field(&data, 402, .big, 254, 4, 1, 65540);

    @memcpy(data[420..426], "Apple\x00");
    @memcpy(data[426..440], "iPhone 18 Pro\x00");
    @memcpy(data[440..][0..name.len], name);
    @memcpy(data[474..503], "Apple Embedded Color Profile\x00");
    @memcpy(data[504..512], "\x00\x00\x00\xc8\x00\x00\x01\x90");
    for ([_]i32{
        1, -1, 0, 0, 1, 0, 0,  0, 1,
        1, 0,  0, 0, 1, 0, 0,  0, 2,
        2, 1,  3, 1, 1, 1, -1,
    }, 0..) |num, i| {
        std.mem.writeInt(i32, data[512 + 8 * i ..][0..4], num, .big);
        data[519 + 8 * i] = 1;
    }
    data[711] = 2;
    @memcpy(data[712..718], "\x00\x0a\x00\x0a\x00\x0a");
    @memset(data[724..730], 255);
    for (0..1024) |i| std.mem.writeInt(u16, data[730 + 2 * i ..][0..2], @intCast(i * 65535 / 1023), .big);
    for (0..48) |i| {
        std.mem.writeInt(u32, data[2780 + 4 * i ..][0..4], @intCast(3164 + 8 * i), .big);
        data[2975 + 4 * i] = 8;
        data[3164 + 8 * i] = @intCast(i);
    }
    return data;
}

test "iPhone rear modules preserve signed calibration and all 48 sensor-order tile spans" {
    for (models) |name| {
        const data = fixture(name);
        const input = try parse(&data);
        // A valid linear image alone lacks the embedded gain map and tone curve.
        try std.testing.expectEqual(@as(c_int, 3), @import("iphone_import.zig").sg_iphone_import_check(&data, data.len));
        try std.testing.expectEqualStrings(name, input.model);
        try std.testing.expectEqualStrings(name, std.mem.span(sg_iphone_profile_model(&data, data.len).?));
        try std.testing.expectEqual(-1, input.first[1]);
        try std.testing.expectEqual(2, input.second[8]);
        try std.testing.expectEqual([3]f64{ 2, 1, 3 }, input.analog);
        try std.testing.expectEqual(-0.5, input.baseline);
        try std.testing.expectEqual(64, input.lut[1]);
        try std.testing.expectEqual(65535, input.lut[1023]);
        for (input.tiles, 0..) |tile, i| try std.testing.expectEqualSlices(u8, data[3164 + i * 8 ..][0..8], tile);
    }
}

test "iPhone rejects other modules, transforms, invalid calibration and non-increasing linearization" {
    const front = fixture("iPhone19,2 front camera");
    try std.testing.expectError(error.UnsupportedDng, parse(&front));
    try std.testing.expect(sg_iphone_profile_model(&front, front.len) == null);
    try std.testing.expect(sg_iphone_profile_model("", 0) == null);
    const valid = fixture(models[0]);
    for ([_]usize{ 55, 519, 671, 683, 711, 713, 719, 725, 733, 2777 }) |index| {
        var data = valid;
        data[index] = if (data[index] == 0) 1 else 0;
        try std.testing.expectError(error.UnsupportedDng, parse(&data));
    }
    var opcode = valid;
    dng.field(&opcode, 382, .big, 51009, 7, 4, 0);
    try std.testing.expectError(error.UnsupportedDng, parse(&opcode));
}

test "iPhone rejects truncated, overlapping or empty final tile" {
    var data = fixture(models[0]);
    try std.testing.expectError(error.InvalidOffset, parse(data[0 .. data.len - 1]));
    data[2971] -= 1;
    try std.testing.expectError(error.InvalidOffset, parse(&data));
    data[2971] += 1;
    data[3163] = 0;
    try std.testing.expectError(error.InvalidOffset, parse(&data));
}

test "iPhone checks the optional minimum reader version against DNG 1.6" {
    // Move the root to leave room for an extra directory entry.
    const base = fixture(models[0]);
    var data = base ++ @as([198]u8, @splat(0));
    const start = base.len;
    std.mem.writeInt(u32, data[4..8], start, .big);
    data[start + 1] = 16;
    @memcpy(data[start + 2 ..][0..72], base[10..82]);
    @memcpy(data[start + 86 ..][0..108], base[82..190]);
    dng.field(&data, start + 74, .big, 50707, 1, 4, 0x01030000);
    _ = try parse(&data);
    data[start + 82] = 2;
    try std.testing.expectError(error.UnsupportedDng, parse(&data));
}
