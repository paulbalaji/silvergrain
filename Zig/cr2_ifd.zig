// EOS 5D Mark IV CR2. Both standard and Dual Pixel files store
// the primary full-resolution mosaic in IFD3, after two preview IFDs.
const std = @import("std");
const tiff = @import("dng_warp.zig");
const Ifd = tiff.Ifd;

pub const sensor_width = 6880;
pub const sensor_height = 4544;
pub const slice_width = sensor_width / 2;
pub const left = 136;
pub const top = 42;
pub const active_width = sensor_width - left;
pub const active_height = sensor_height - top;
pub const crop_x = 12;
pub const crop_y = 12;
pub const width = 6720;
pub const height = 4480;
pub const white = 16383;

pub const Input = struct {
    payload: []const u8,
    neutral: [3]f64,
    iso: u16,
    orientation: u16,
    dual: bool,

    pub fn uprightIso100(self: Input) bool {
        return self.orientation == 1 and self.iso == 100;
    }
};

fn long(ifd: Ifd, tag: u16) !u32 {
    return tiff.word(try ifd.read(tag, 4, 1), .little);
}

fn longs(ifd: Ifd, tag: u16, comptime expected: []const u32) !bool {
    const bytes = try ifd.read(tag, 4, expected.len);
    for (expected, 0..) |v, i| if (tiff.word(bytes[4 * i ..], .little) != v) return false;
    return true;
}

// Ifd.init checks the four-byte link following the entries.
fn next(ifd: Ifd, offset: usize) usize {
    return tiff.word(ifd.data[offset + 2 + 12 * ifd.rows.len ..], .little);
}

fn canonNotes(exif: Ifd) !Ifd {
    for (exif.rows) |*row| {
        if (tiff.short(row, .little) != 37500) continue;
        if (tiff.short(row[2..], .little) != 7) return error.InvalidDirectory;
        // Canon offsets are file-relative. Bound the referenced records
        // to the MakerNote, after its directory and before its end.
        const start: usize = tiff.word(row[8..], .little);
        const note = try tiff.region(exif.data, start, tiff.word(row[4..], .little));
        const maker = try Ifd.init(exif.data[0 .. start + note.len], .little, start);
        const first = start + 6 + 12 * maker.rows.len;
        for (maker.rows) |*entry| switch (tiff.short(entry, .little)) {
            0x9a, 0xe0, 0x4001, 0x4021 => if (tiff.word(entry[8..], .little) < first) return error.InvalidOffset,
            else => {},
        };
        return maker;
    }
    return error.MissingTag;
}

fn asShot(maker: Ifd) ![3]f64 {
    // AspectInfo must retain the full 3:2 frame without a crop offset.
    if (!try longs(maker, 0x9a, &.{ 0, width, height, 0, 0 })) return error.UnsupportedCr2;
    // SensorInfo includes the final crop's inclusive corners.
    if (try long(maker, 0x10) != 0x80000349 or !try maker.matches(0xe0, &.{
        34,                        sensor_width,              sensor_height, 1, 1, left + crop_x, top + crop_y,
        left + crop_x + width - 1, top + crop_y + height - 1, 0,             0, 0, 0,             0,
        0,                         0,                         0,
    })) return error.UnsupportedCr2;
    // A multiple exposure can have the same dimensions and slices but
    // already has its white balance applied.
    if (!try longs(maker, 0x4021, &.{ 20, 0, 0, 0, 1 })) return error.UnsupportedCr2;
    const color = try maker.read(0x4001, 3, 1592);
    if (tiff.short(color, .little) != 13) return error.UnsupportedCr2;
    // ColorData v13 as-shot RGGB gains. The probe derives black from
    // the masked sensor margin independently of the recorded levels.
    var response: [4]f64 = undefined;
    for (&response, 63..) |*v, i| {
        const gain = tiff.short(color[2 * i ..], .little);
        if (gain == 0) return error.InvalidNeutral;
        v.* = 1 / @as(f64, @floatFromInt(gain));
    }
    const green = (response[1] + response[2]) / 2;
    const neutral = [3]f64{ response[0] / green, 1, response[3] / green };
    for (neutral) |v| if (v < 0.001 or v > 1) return error.InvalidNeutral;
    return neutral;
}

const Strip = struct {
    start: usize,
    bytes: []const u8,
    following: usize,
};

fn strip(data: []const u8, preview_start: usize, offset: usize, auxiliary: bool) !Strip {
    const raw = try Ifd.init(data[0..preview_start], .little, offset);
    if (raw.rows.len != @as(usize, 9) + @intFromBool(auxiliary) or
        !try raw.matches(256, &.{sensor_width}) or !try raw.matches(257, &.{sensor_height}) or
        !try raw.matches(259, &.{6}) or try long(raw, 0xc5d8) != 1 or try long(raw, 0xc5e0) != 1 or
        !try raw.matches(0xc640, &.{ 1, slice_width, slice_width }) or try long(raw, 0xc6c5) != 1)
        return error.UnsupportedCr2;
    if (auxiliary) _ = try raw.read(0xc6dd, 3, 256);
    const start: usize = try long(raw, 273);
    if (start <= preview_start) return error.InvalidOffset;
    const bytes = try tiff.region(data, start, try long(raw, 279));
    if (!std.mem.startsWith(u8, bytes, "\xff\xd8") or !std.mem.endsWith(u8, bytes, "\xff\xd9"))
        return error.UnsupportedJpeg;
    return .{ .start = start, .bytes = bytes, .following = next(raw, offset) };
}

const header = "II*\x00\x10\x00\x00\x00CR\x02\x00";

pub fn parse(data: []const u8) !Input {
    if (data.len < 16 or !std.mem.startsWith(u8, data, header)) return error.InvalidHeader;
    const offset: usize = tiff.word(data[12..], .little);
    if (offset > data.len) return error.InvalidOffset;
    const records = data[0..offset];
    const root = try Ifd.init(records, .little, 16);
    const orientation = tiff.short(try root.read(274, 3, 1), .little);
    if (!try root.matches(256, &.{width}) or !try root.matches(257, &.{height}) or
        !std.mem.eql(u8, try root.read(271, 2, 6), "Canon\x00") or
        !std.mem.eql(u8, try root.read(272, 2, 21), "Canon EOS 5D Mark IV\x00") or
        (orientation != 1 and orientation != 8)) return error.UnsupportedCr2;

    // Require the TIFF chain and CR2 header to agree on the primary.
    const thumb = next(root, 16);
    const link = next(try Ifd.init(records, .little, thumb), thumb);
    const preview = try Ifd.init(records, .little, link);
    if (next(preview, link) != offset) return error.UnsupportedCr2;

    // Both RAW JPEGs can have matching headers. The primary must start
    // immediately after the IFD2 preview even if the IFD3 link is zero.
    const preview_start: usize = try long(preview, 273);
    const pixels = try tiff.region(data, preview_start, try long(preview, 279));
    const primary = try strip(data, preview_start, offset, false);
    if (primary.start != preview_start + pixels.len) return error.InvalidOffset;
    const end = primary.start + primary.bytes.len;
    const dual = primary.following != 0;
    if (dual) {
        if (primary.following <= offset or primary.following >= primary.start) return error.InvalidOffset;
        const aux = try strip(data, preview_start, primary.following, true);
        if (aux.following != 0 or aux.start != end or aux.start + aux.bytes.len != data.len)
            return error.UnsupportedCr2;
    } else if (end != data.len) return error.UnsupportedCr2;

    const exif = try Ifd.init(records, .little, try long(root, 34665));
    if (!try exif.matches(40962, &.{width}) or !try exif.matches(40963, &.{height}))
        return error.UnsupportedCr2;
    return .{
        .payload = primary.bytes,
        .neutral = try asShot(try canonNotes(exif)),
        .iso = try tiff.importIso(root),
        .orientation = orientation,
        .dual = dual,
    };
}

pub export fn sg_5d4_profile_supported(bytes: [*]const u8, len: usize, imported: bool) bool {
    const input = parse(bytes[0..len]) catch return false;
    if (input.uprightIso100()) return true;
    if (imported or input.orientation != 1 or !input.dual) return false;
    return switch (input.iso) {
        125, 160, 400, 640 => true,
        else => false,
    };
}

fn fixture() [4316]u8 {
    var data: [4316]u8 = @splat(0);
    @memcpy(data[0..12], header);
    std.mem.writeInt(u32, data[12..16], 3540, .little);
    data[16] = 6;
    tiff.field(&data, 18, .little, 256, 3, 1, 6720);
    tiff.field(&data, 30, .little, 257, 3, 1, 4480);
    tiff.field(&data, 42, .little, 271, 2, 6, 96);
    tiff.field(&data, 54, .little, 272, 2, 21, 102);
    tiff.field(&data, 66, .little, 274, 3, 1, 1);
    tiff.field(&data, 78, .little, 34665, 4, 1, 124);
    std.mem.writeInt(u32, data[90..94], 3504, .little);
    @memcpy(data[96..123], "Canon\x00Canon EOS 5D Mark IV\x00");
    data[124] = 4;
    tiff.field(&data, 126, .little, 34855, 3, 1, 100);
    tiff.field(&data, 138, .little, 37500, 7, 3504 - 180, 180);
    tiff.field(&data, 150, .little, 40962, 3, 1, 6720);
    tiff.field(&data, 162, .little, 40963, 3, 1, 4480);
    data[180] = 5;
    tiff.field(&data, 182, .little, 0x10, 4, 1, 0x80000349);
    tiff.field(&data, 194, .little, 0x9a, 4, 5, 246);
    tiff.field(&data, 206, .little, 0xe0, 3, 17, 266);
    tiff.field(&data, 218, .little, 0x4001, 3, 1592, 300);
    tiff.field(&data, 230, .little, 0x4021, 4, 5, 3484);
    std.mem.writeInt(u32, data[250..254], 6720, .little);
    std.mem.writeInt(u32, data[254..258], 4480, .little);
    for ([_]u16{ 34, 6880, 4544, 1, 1, 148, 54, 6867, 4533 }, 0..) |v, i|
        std.mem.writeInt(u16, data[266 + i * 2 ..][0..2], v, .little);
    data[300] = 13;
    for ([_]u16{ 2048, 1024, 2048, 4096 }, 0..) |v, i|
        std.mem.writeInt(u16, data[426 + i * 2 ..][0..2], v, .little);
    data[3484] = 20;
    data[3500] = 1;

    // An empty thumbnail IFD, then adjacent preview, primary and auxiliary strips.
    std.mem.writeInt(u32, data[3506..3510], 3510, .little);
    data[3510] = 2;
    tiff.field(&data, 3512, .little, 273, 4, 1, 4298);
    tiff.field(&data, 3524, .little, 279, 4, 1, 8);
    std.mem.writeInt(u32, data[3536..3540], 3540, .little);
    data[3540] = 9;
    tiff.field(&data, 3542, .little, 256, 3, 1, 6880);
    tiff.field(&data, 3554, .little, 257, 3, 1, 4544);
    tiff.field(&data, 3566, .little, 259, 3, 1, 6);
    tiff.field(&data, 3578, .little, 273, 4, 1, 4306);
    tiff.field(&data, 3590, .little, 279, 4, 1, 5);
    tiff.field(&data, 3602, .little, 0xc5d8, 4, 1, 1);
    tiff.field(&data, 3614, .little, 0xc5e0, 4, 1, 1);
    tiff.field(&data, 3626, .little, 0xc640, 3, 3, 3654);
    tiff.field(&data, 3638, .little, 0xc6c5, 4, 1, 1);
    std.mem.writeInt(u32, data[3650..3654], 3660, .little);
    for ([_]u16{ 1, 3440, 3440 }, 0..) |v, i|
        std.mem.writeInt(u16, data[3654 + i * 2 ..][0..2], v, .little);
    data[3660] = 10;
    @memcpy(data[3662..3770], data[3542..3650]);
    tiff.field(&data, 3698, .little, 273, 4, 1, 4311);
    tiff.field(&data, 3770, .little, 0xc6dd, 3, 256, 3786);
    @memcpy(data[4306..], "\xff\xd8A\xff\xd9\xff\xd8B\xff\xd9");
    return data;
}

test "5D IV checks measured profile ISOs, RAW layout and orientation on the original" {
    var data = fixture();
    try std.testing.expect(!sg_5d4_profile_supported(&data, data.len - 1, false));
    for ([_]bool{ true, false }) |dual| {
        if (!dual) @memset(data[3650..3654], 0);
        const raw = if (dual) data[0..] else data[0..4311];
        for ([_]u16{ 99, 100, 101, 125, 160, 200, 250, 400, 639, 640, 641, 6400 }) |iso| {
            std.mem.writeInt(u16, data[134..136], iso, .little);
            try std.testing.expectEqual(iso, (try parse(raw)).iso);
            const controlled = iso == 100 or (dual and (iso == 125 or iso == 160 or iso == 400 or iso == 640));
            try std.testing.expectEqual(controlled, sg_5d4_profile_supported(raw.ptr, raw.len, false));
            try std.testing.expectEqual(iso == 100, sg_5d4_profile_supported(raw.ptr, raw.len, true));
            data[74] = 8;
            try std.testing.expect(!sg_5d4_profile_supported(raw.ptr, raw.len, false));
            data[74] = 1;
        }
    }
}

test "5D IV reads the primary strip and averages both green responses" {
    var data = fixture();
    const dual = try parse(&data);
    try std.testing.expect(dual.dual);
    try std.testing.expectEqual(1, dual.orientation);
    try std.testing.expectEqual(100, dual.iso);
    try std.testing.expectEqual([3]f64{ 2.0 / 3.0, 1, 1.0 / 3.0 }, dual.neutral);
    try std.testing.expectEqualSlices(u8, data[4306..4311], dual.payload);
    for (0..data.len) |end| {
        if (parse(data[0..end])) |_| return error.ExpectedRejection else |_| {}
    }
    @memset(data[3650..3654], 0);
    try std.testing.expectError(error.UnsupportedCr2, parse(&data));
    const regular = try parse(data[0..4311]);
    try std.testing.expect(!regular.dual);
    try std.testing.expectEqualSlices(u8, dual.payload, regular.payload);
}

test "5D IV keeps a rotated primary in sensor coordinates" {
    var data = fixture();
    data[74] = 8;
    const dual = try parse(&data);
    try std.testing.expectEqual(8, dual.orientation);
    try std.testing.expectEqualSlices(u8, data[4306..4311], dual.payload);
    @memset(data[3650..3654], 0);
    const regular = try parse(data[0..4311]);
    try std.testing.expectEqual(8, regular.orientation);
    try std.testing.expectEqual(dual.neutral, regular.neutral);
    data[74] = 6;
    try std.testing.expectError(error.UnsupportedCr2, parse(data[0..4311]));
}

test "5D IV rejects unsupported orientation, crop, multiple exposure, reduced RAW and slices" {
    for ([_]usize{
        74,   102,  158,  170,  190,  276,  300,  3488, 3496, 3500,
        3536, 3550, 3562, 3574, 3646, 3654, 3656, 3658, 3782,
    }) |offset| {
        var data = fixture();
        data[offset] ^= 1;
        try std.testing.expectError(error.UnsupportedCr2, parse(&data));
    }
    for (0..4) |i| {
        var data = fixture();
        @memset(data[426 + 2 * i ..][0..2], 0);
        try std.testing.expectError(error.InvalidNeutral, parse(&data));
    }
}

test "5D IV requires full-size AspectInfo within the MakerNote" {
    for (0..5) |i| {
        var data = fixture();
        data[246 + 4 * i] ^= 1;
        try std.testing.expectError(error.UnsupportedCr2, parse(&data));
    }
    var data = fixture();
    data[198] = 4;
    try std.testing.expectError(error.InvalidDirectory, parse(&data));
    for ([_]u32{ 180, 3485 }) |offset| {
        data = fixture();
        std.mem.writeInt(u32, data[202..206], offset, .little);
        try std.testing.expectError(error.InvalidOffset, parse(&data));
    }
}

test "5D IV rejects gaps, overlaps and an auxiliary strip presented as the primary" {
    var data = fixture();
    @memset(data[3650..3654], 0);
    std.mem.writeInt(u32, data[3586..3590], 4311, .little);
    try std.testing.expectError(error.InvalidOffset, parse(&data));
    for ([_]u32{ 0, 7, 9, 0xffffffff }) |count| {
        data = fixture();
        std.mem.writeInt(u32, data[3532..3536], count, .little);
        try std.testing.expectError(error.InvalidOffset, parse(&data));
    }
}

test "5D IV confines absolute offsets to their directories and checks both strips" {
    var data = fixture();
    std.mem.writeInt(u32, data[12..16], 3660, .little);
    try std.testing.expectError(error.UnsupportedCr2, parse(&data));
    data = fixture();
    data[142] -= 1; // MakerNote declared one byte too short.
    try std.testing.expectError(error.InvalidOffset, parse(&data));
    data = fixture();
    std.mem.writeInt(u32, data[226..230], 180, .little);
    try std.testing.expectError(error.InvalidOffset, parse(&data));
    data = fixture();
    @memset(data[3586..3590], 0xff);
    try std.testing.expectError(error.InvalidOffset, parse(&data));
    for ([_]usize{ 4306, 4310, 4311, 4315 }) |offset| {
        data = fixture();
        data[offset] ^= 1;
        try std.testing.expectError(error.UnsupportedJpeg, parse(&data));
    }
}
