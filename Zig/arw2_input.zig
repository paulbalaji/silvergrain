//! Upright, full-frame ILCE-7M4 ARW2. Only the preview IFD, its single
//! mosaic SubIFD and the EXIF ISO are needed. The strip is borrowed.
const std = @import("std");
const tiff = @import("dng_warp.zig");
const Ifd = tiff.Ifd;

pub const sensor_width = 7040;
pub const sensor_height = 4688;
pub const active_width = sensor_width - 12;
pub const crop = [4]usize{ 12, 8, 7008, 4672 };
pub const black = [4]u16{ 512, 512, 512, 512 };
pub const white = 16383;
pub const strip_size = sensor_width * sensor_height;

pub const Input = struct {
    payload: []const u8,
    curve: [4]u16,
    neutral: [3]f64,
    iso: u16,
};

fn long(ifd: Ifd, tag: u16) !u32 {
    return tiff.word(try ifd.read(tag, 4, 1), .little);
}

fn mosaic(data: []const u8, offset: usize) !Ifd {
    // Sony places the strip descriptors after its curve and BitsPerSample
    // last. Accept unsorted rows here only, still rejecting duplicate tags.
    const count: usize = tiff.short(try tiff.region(data, offset, 2), .little);
    if (count == 0 or count > 128) return error.InvalidDirectory;
    const dir = try tiff.region(data, offset, 6 + 12 * count);
    if (tiff.word(dir[dir.len - 4 ..], .little) != 0) return error.InvalidDirectory;
    const rows = std.mem.bytesAsSlice([12]u8, dir[2 .. dir.len - 4]);
    for (rows, 0..) |*row, i| {
        const tag = tiff.short(row, .little);
        for (rows[0..i]) |*prior| {
            if (tiff.short(prior, .little) == tag) return error.InvalidDirectory;
        }
        switch (tag) {
            0, 274, 322...325, 330 => return error.UnsupportedArw,
            else => {},
        }
    }
    return .{ .data = data, .order = .little, .rows = rows };
}

fn asShot(raw: Ifd) ![3]f64 {
    // The four signed RGGB gains are in the mosaic directory itself.
    const values = try raw.read(0x7313, 8, 4);
    var gains: [4]f64 = undefined;
    for (&gains, 0..) |*gain, i| {
        const n = std.mem.readInt(i16, values[2 * i ..][0..2], .little);
        if (n <= 0) return error.InvalidNeutral;
        gain.* = @floatFromInt(n);
    }
    if (gains[1] != gains[2]) return error.InvalidNeutral;
    const neutral = [3]f64{ gains[1] / gains[0], 1, gains[1] / gains[3] };
    for (neutral) |v| if (v < 0.001 or v > 1) return error.InvalidNeutral;
    return neutral;
}

pub fn parse(bytes: []const u8) !Input {
    if (bytes.len < 8 or !std.mem.eql(u8, bytes[0..4], "II*\x00")) return error.InvalidHeader;
    const first: usize = tiff.word(bytes[4..], .little);
    var root = try Ifd.init(bytes, .little, first);
    const sub: usize = try long(root, 330);
    var raw = try mosaic(bytes, sub);

    // One compressed byte per stored site, including the 12 padded columns.
    // Bound all indirect metadata reads to the prefix preceding the strip.
    const start: usize = try long(raw, 273);
    if (try long(raw, 279) != strip_size or start < sub + 6 + 12 * raw.rows.len or
        start < first + 6 + 12 * root.rows.len) return error.UnsupportedArw;
    const payload = try tiff.region(bytes, start, strip_size);
    root.data = bytes[0..start];
    raw.data = root.data;

    if (try long(root, 254) != 1 or !try root.matches(274, &.{1}) or
        !std.mem.eql(u8, try root.read(271, 2, 5), "SONY\x00") or
        !std.mem.eql(u8, try root.read(272, 2, 9), "ILCE-7M4\x00")) return error.UnsupportedArw;
    if (try long(raw, 254) != 0 or !try raw.matches(256, &.{sensor_width}) or !try raw.matches(257, &.{sensor_height}) or
        !try raw.matches(258, &.{14}) or !try raw.matches(259, &.{32767}) or !try raw.matches(0x7000, &.{2}) or
        !try raw.matches(262, &.{32803}) or !try raw.matches(277, &.{1}) or !try raw.matches(278, &.{sensor_height}) or
        !try raw.matches(284, &.{1}) or !try raw.matches(33421, &.{ 2, 2 }) or
        !std.mem.eql(u8, try raw.read(33422, 1, 4), "\x00\x01\x01\x02") or
        !try raw.matches(0x7310, &black) or !try raw.matches(50717, &.{white}))
        return error.UnsupportedArw;
    const origin = try raw.read(50719, 4, 2);
    const size = try raw.read(50720, 4, 2);
    if (tiff.word(origin, .little) != crop[0] or tiff.word(origin[4..], .little) != crop[1] or
        tiff.word(size, .little) != crop[2] or tiff.word(size[4..], .little) != crop[3]) return error.UnsupportedArw;

    const words = try raw.read(0x7010, 3, 4);
    var curve: [4]u16 = undefined;
    for (&curve, 0..) |*v, i| v.* = tiff.short(words[i * 2 ..], .little);
    return .{ .payload = payload, .curve = curve, .neutral = try asShot(raw), .iso = try tiff.importIso(root) };
}

fn fixture() [416]u8 {
    var data: [416]u8 = @splat(0);
    @memcpy(data[0..8], "II*\x00\x08\x00\x00\x00");
    data[8] = 6;
    tiff.field(&data, 10, .little, 254, 4, 1, 1);
    tiff.field(&data, 22, .little, 271, 2, 5, 88);
    tiff.field(&data, 34, .little, 272, 2, 9, 94);
    tiff.field(&data, 46, .little, 274, 3, 1, 1);
    tiff.field(&data, 58, .little, 330, 4, 1, 128);
    tiff.field(&data, 70, .little, 34665, 4, 1, 104);
    @memcpy(data[88..93], "SONY\x00");
    @memcpy(data[94..103], "ILCE-7M4\x00");
    data[104] = 1;
    tiff.field(&data, 106, .little, 34855, 3, 1, 250);

    data[128] = 20;
    tiff.field(&data, 130, .little, 254, 4, 1, 0);
    tiff.field(&data, 142, .little, 256, 3, 1, 7040);
    tiff.field(&data, 154, .little, 257, 3, 1, 4688);
    tiff.field(&data, 166, .little, 259, 3, 1, 32767);
    tiff.field(&data, 178, .little, 262, 3, 1, 32803);
    tiff.field(&data, 190, .little, 277, 3, 1, 1);
    tiff.field(&data, 202, .little, 284, 3, 1, 1);
    tiff.field(&data, 214, .little, 33421, 3, 2, 0x00020002);
    tiff.field(&data, 226, .little, 33422, 1, 4, 0x02010100);
    tiff.field(&data, 238, .little, 0x7000, 3, 1, 2);
    tiff.field(&data, 250, .little, 0x7010, 3, 4, 376);
    tiff.field(&data, 262, .little, 273, 4, 1, data.len);
    tiff.field(&data, 274, .little, 278, 3, 1, 4688);
    tiff.field(&data, 286, .little, 279, 4, 1, strip_size);
    tiff.field(&data, 298, .little, 0x7310, 3, 4, 384);
    tiff.field(&data, 310, .little, 0x7313, 8, 4, 392);
    tiff.field(&data, 322, .little, 50719, 4, 2, 400);
    tiff.field(&data, 334, .little, 50720, 4, 2, 408);
    tiff.field(&data, 346, .little, 50717, 3, 1, 16383);
    tiff.field(&data, 358, .little, 258, 3, 1, 14);
    for ([_]u16{ 4000, 8200, 12000, 15000, 512, 512, 512, 512, 2048, 1024, 1024, 4096 }, 0..) |v, i|
        std.mem.writeInt(u16, data[376 + 2 * i ..][0..2], v, .little);
    for ([_]u32{ 12, 8, 7008, 4672 }, 0..) |v, i|
        std.mem.writeInt(u32, data[400 + 4 * i ..][0..4], v, .little);
    return data;
}

test "ARW2 borrows one full strip and reads unsorted curve, white balance and ISO tags" {
    const header = fixture();
    const data = try std.testing.allocator.alloc(u8, header.len + strip_size);
    defer std.testing.allocator.free(data);
    @memcpy(data[0..header.len], &header);
    const input = try parse(data);
    try std.testing.expect(input.payload.ptr == data[header.len..].ptr);
    try std.testing.expectEqual(strip_size, input.payload.len);
    try std.testing.expectEqual([4]u16{ 4000, 8200, 12000, 15000 }, input.curve);
    try std.testing.expectEqual([3]f64{ 0.5, 1, 0.25 }, input.neutral);
    try std.testing.expectEqual(250, input.iso);
    try std.testing.expectError(error.InvalidOffset, parse(data[0 .. data.len - 1]));
    for (0..header.len) |n| {
        if (parse(data[0..n])) |_| return error.ExpectedRejection else |_| {}
    }

    // Header, model, CFA, dimensions, compression, levels and crop.
    for ([_]usize{ 0, 18, 54, 62, 88, 94, 138, 150, 162, 174, 186, 198, 210, 222, 234, 246, 282, 294, 354, 366, 384, 400, 412 }) |i| {
        data[i] ^= 1;
        if (parse(data)) |_| return error.ExpectedRejection else |_| {}
        data[i] ^= 1;
    }
    // Duplicate tag, too many rows, wrong channel type, and an out-of-prefix curve.
    tiff.field(data, 358, .little, 256, 3, 1, 14);
    try std.testing.expectError(error.InvalidDirectory, parse(data));
    @memcpy(data[0..header.len], &header);
    data[128] = 129;
    try std.testing.expectError(error.InvalidDirectory, parse(data));
    @memcpy(data[0..header.len], &header);
    data[312] = 3;
    try std.testing.expectError(error.InvalidDirectory, parse(data));
    @memcpy(data[0..header.len], &header);
    tiff.field(data, 250, .little, 0x7010, 3, 4, header.len);
    try std.testing.expectError(error.InvalidOffset, parse(data));
    for ([_][2]u16{ .{ 392, 0 }, .{ 394, 1023 }, .{ 398, 0xffff }, .{ 398, 512 } }) |pair| {
        @memcpy(data[0..header.len], &header);
        std.mem.writeInt(u16, data[pair[0]..][0..2], pair[1], .little);
        try std.testing.expectError(error.InvalidNeutral, parse(data));
    }
}
