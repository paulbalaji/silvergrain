//! Upright, full-frame ILCE-7M4 compressed and lossless ARW. Only the preview IFD, its single
//! mosaic SubIFD and its EXIF metadata are needed. The strip is borrowed.
const std = @import("std");
const tiff = @import("dng_warp.zig");
const Ifd = tiff.Ifd;

pub const sensor_width = 7040;
pub const sensor_height = 4688;
pub const active_width = sensor_width - 12;
pub const crop = [4]u32{ 12, 8, 7008, 4672 };
pub const black = [4]u16{ 512, 512, 512, 512 };
pub const white = 16383;
pub const strip_size = sensor_width * sensor_height;
const lossless = @import("sony_lossless.zig");

const Layout = union(enum) {
    compressed: [4]u16,
    lossless: [140]u32,
};

pub const Optics = struct { cx: f64, cy: f64, radius: f64 };

pub const Input = struct {
    root: Ifd,
    raw: Ifd,
    payload: []const u8,
    layout: Layout,
    neutral: [3]f64,
    iso: u16,

    fn controlled(self: *const Input) bool {
        const maximum: u16 = if (self.layout == .compressed) 250 else 6400;
        if (self.iso < 100 or self.iso > maximum) return false;
        _ = self.lateralCA() catch return false;
        return true;
    }

    pub fn supportsDetail(self: *const Input) bool {
        const measured = switch (self.layout) {
            .compressed => self.iso == 250,
            .lossless => self.iso == 100,
        };
        return measured and self.controlled();
    }

    pub fn rawSize(self: *const Input) [2]usize {
        return switch (self.layout) {
            .compressed => .{ sensor_width, sensor_height },
            .lossless => .{ lossless.width, lossless.height },
        };
    }

    // The optical centre includes columns outside the visible area.
    // The lossless conversion omits two columns and the last two rows.
    pub fn optics(self: *const Input) Optics {
        const cx: f64 = if (self.layout == .lossless) 3519 else 3520;
        const cy: f64 = if (self.layout == .lossless) 2343 else 2344;
        return .{ .cx = cx, .cy = cy, .radius = @sqrt(cx * cx + cy * cy) };
    }

    // Only the corrected export requires lens metadata. The standalone
    // probe can still decode frames without a lens correction table.
    pub fn lateralCA(self: *const Input) ![2][16]i16 {
        if (!try self.raw.matches(0x7034, &.{1})) return error.UnsupportedArw;
        const words = try self.raw.read(0x7035, 8, 33);
        if (tiff.short(words, .little) != 32) return error.UnsupportedArw;
        var tables: [2][16]i16 = undefined;
        for (&tables, 0..) |*plane, c| {
            for (plane, 0..) |*knot, i| {
                const offset = 2 * (1 + c * 16 + i);
                knot.* = std.mem.readInt(i16, words[offset..][0..2], .little);
            }
        }
        return tables;
    }

    pub fn lensSettings(self: *const Input) ![2]f64 {
        const exif = try Ifd.init(self.root.data, .little, try long(self.root, 34665));
        const focal = try rational(exif, 37386);
        const equivalent = tiff.short(try exif.read(41989, 3, 1), .little);
        if (focal != @as(f64, @floatFromInt(equivalent))) return error.UnsupportedArw;
        return .{ focal, try rational(exif, 33437) };
    }

    // The two verified combinations use different crop scaling. Keep
    // this lens requirement local to optional import corrections.
    pub fn distortion(self: *const Input) ![16]i16 {
        const exif = try Ifd.init(self.root.data, .little, try long(self.root, 34665));
        const matched = switch (self.layout) {
            .compressed => try lensMatches(exif, "FE 50mm F2.5 G\x00"),
            .lossless => try lensMatches(exif, "FE 24-105mm F4 G OSS\x00"),
        };
        if (!matched or !try self.raw.matches(0x7036, &.{17})) return error.UnsupportedArw;
        const words = try self.raw.read(0x7037, 8, 17);
        if (tiff.short(words, .little) != 16) return error.UnsupportedArw;
        var knots: [16]i16 = undefined;
        for (&knots, 1..) |*knot, i| knot.* = std.mem.readInt(i16, words[2 * i ..][0..2], .little);
        return knots;
    }
};

fn rational(exif: Ifd, tag: u16) !f64 {
    const pair = try exif.read(tag, 5, 1);
    const n = tiff.word(pair[0..4], .little);
    const d = tiff.word(pair[4..8], .little);
    if (n == 0 or d == 0) return error.UnsupportedArw;
    return @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(d));
}

fn lensMatches(exif: Ifd, comptime model: []const u8) !bool {
    return std.mem.eql(u8, try exif.read(42036, 2, model.len), model);
}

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
            0, 274, 330 => return error.UnsupportedArw,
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

fn tileStarts(raw: Ifd, start: usize, size: usize) ![140]u32 {
    if (!try raw.matches(322, &.{512}) or !try raw.matches(323, &.{512}) or
        !try raw.matches(0x7000, &.{4})) return error.UnsupportedArw;
    const bounds = try raw.read(0x7038, 4, 2);
    if (tiff.word(bounds, .little) != 7032 or tiff.word(bounds[4..], .little) != sensor_height)
        return error.UnsupportedArw;

    // TIFF indexes rows first. The payload stores one column at a time.
    // Require a contiguous partition of the enclosing strip.
    const offsets = try raw.read(324, 4, 140);
    const counts = try raw.read(325, 4, 140);
    var starts: [140]u32 = undefined;
    var cursor: usize = 0;
    for (&starts, 0..) |*offset, i| {
        const index = (i % 10 * 14 + i / 10) * 4;
        const length = tiff.word(counts[index..], .little);
        if (length == 0 or length > size - cursor or tiff.word(offsets[index..], .little) != start + cursor)
            return error.InvalidTile;
        offset.* = @intCast(cursor);
        cursor += length;
    }
    if (cursor != size) return error.InvalidTile;
    return starts;
}

// Restrict desktop exports to the measured layouts. The offline renderer
// also accepts other sensitivities for calibration and noise experiments.
pub export fn sg_a7iv_profile_supported(bytes: [*]const u8, len: usize, imported: bool) bool {
    const input = parse(bytes[0..len]) catch return false;
    return if (imported) input.supportsDetail() else input.controlled();
}

pub fn parse(bytes: []const u8) !Input {
    if (bytes.len < 8 or !std.mem.eql(u8, bytes[0..4], "II*\x00")) return error.InvalidHeader;
    const first: usize = tiff.word(bytes[4..], .little);
    var root = try Ifd.init(bytes, .little, first);
    const sub: usize = try long(root, 330);
    var raw = try mosaic(bytes, sub);

    // Bound all indirect metadata reads to the prefix preceding the strip.
    const start: usize = try long(raw, 273);
    const length = try long(raw, 279);
    if (start < sub + 6 + 12 * raw.rows.len or
        start < first + 6 + 12 * root.rows.len) return error.UnsupportedArw;
    const payload = try tiff.region(bytes, start, length);
    root.data = bytes[0..start];
    raw.data = root.data;

    if (try long(root, 254) != 1 or !try root.matches(274, &.{1}) or
        !std.mem.eql(u8, try root.read(271, 2, 5), "SONY\x00") or
        !std.mem.eql(u8, try root.read(272, 2, 9), "ILCE-7M4\x00")) return error.UnsupportedArw;
    const tiled = try raw.matches(259, &.{7});
    const w: u16 = if (tiled) lossless.width else sensor_width;
    const h: u16 = if (tiled) lossless.height else sensor_height;
    if (try long(raw, 254) != 0 or tiff.short(try raw.read(256, 3, 1), .little) != w or
        tiff.short(try raw.read(257, 3, 1), .little) != h or !try raw.matches(258, &.{14}) or
        !try raw.matches(262, &.{32803}) or !try raw.matches(277, &.{1}) or tiff.short(try raw.read(278, 3, 1), .little) != h or
        !try raw.matches(284, &.{1}) or !try raw.matches(33421, &.{ 2, 2 }) or
        !std.mem.eql(u8, try raw.read(33422, 1, 4), "\x00\x01\x01\x02") or
        !try raw.matches(0x7310, &black) or !try raw.matches(50717, &.{white}))
        return error.UnsupportedArw;
    const origin = try raw.read(50719, 4, 2);
    const size = try raw.read(50720, 4, 2);
    if (tiff.word(origin, .little) != crop[0] or tiff.word(origin[4..], .little) != crop[1] or
        tiff.word(size, .little) != crop[2] or tiff.word(size[4..], .little) != crop[3]) return error.UnsupportedArw;

    const layout: Layout = if (tiled)
        .{ .lossless = try tileStarts(raw, start, length) }
    else blk: {
        if (length != strip_size or !try raw.matches(259, &.{32767}) or !try raw.matches(0x7000, &.{2}))
            return error.UnsupportedArw;
        for (raw.rows) |*row| switch (tiff.short(row, .little)) {
            322...325 => return error.UnsupportedArw,
            else => {},
        };
        const words = try raw.read(0x7010, 3, 4);
        var curve: [4]u16 = undefined;
        for (&curve, 0..) |*v, i| v.* = tiff.short(words[i * 2 ..], .little);
        break :blk .{ .compressed = curve };
    };
    return .{ .root = root, .raw = raw, .payload = payload, .layout = layout, .neutral = try asShot(raw), .iso = tiff.importIso(root) catch return error.InvalidIso };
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
    try std.testing.expectEqual([4]u16{ 4000, 8200, 12000, 15000 }, input.layout.compressed);
    try std.testing.expectEqual([3]f64{ 0.5, 1, 0.25 }, input.neutral);
    try std.testing.expectEqual(250, input.iso);
    try std.testing.expectError(error.MissingTag, input.lateralCA());
    try std.testing.expectError(error.InvalidOffset, parse(data[0 .. data.len - 1]));
    for (0..header.len) |n| {
        if (parse(data[0..n])) |_| return error.ExpectedRejection else |_| {}
    }

    for ([_]u16{ 0, 65535 }) |bad| {
        tiff.field(data, 106, .little, 34855, 3, 1, bad);
        try std.testing.expectError(error.InvalidIso, parse(data));
    }
    @memcpy(data[0..header.len], &header);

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

test "Sony lossless tile byte ranges partition the strip in column order" {
    var bytes: [1216]u8 = @splat(0);
    const data = bytes[8..];
    data[0] = 6;
    tiff.field(data, 2, .little, 322, 3, 1, 512);
    tiff.field(data, 14, .little, 323, 3, 1, 512);
    tiff.field(data, 26, .little, 324, 4, 140, 88);
    tiff.field(data, 38, .little, 325, 4, 140, 648);
    tiff.field(data, 50, .little, 0x7038, 4, 2, 1208);
    tiff.field(data, 62, .little, 0x7000, 3, 1, 4);
    std.mem.writeInt(u32, data[1200..1204], 7032, .little);
    std.mem.writeInt(u32, data[1204..1208], 4688, .little);
    for (0..140) |i| {
        const k = 4 * ((i % 10) * 14 + i / 10);
        std.mem.writeInt(u32, data[80 + k ..][0..4], @intCast(4096 + i * 128), .little);
        std.mem.writeInt(u32, data[640 + k ..][0..4], 128, .little);
    }
    const dir = try mosaic(&bytes, 8);
    const size = 140 * 128;
    const starts = try tileStarts(dir, 4096, size);
    for (starts, 0..) |v, i| try std.testing.expectEqual(i * 128, v);
    try std.testing.expectError(error.InvalidTile, tileStarts(dir, 4096, size - 1));
    try std.testing.expectError(error.InvalidTile, tileStarts(dir, 4096, size + 1));
    data[84] ^= 1;
    try std.testing.expectError(error.InvalidTile, tileStarts(dir, 4096, size));
    data[84] ^= 1;
    data[640] = 0;
    try std.testing.expectError(error.InvalidTile, tileStarts(dir, 4096, size));
    data[1200] ^= 1;
    try std.testing.expectError(error.UnsupportedArw, tileStarts(dir, 4096, size));
}

test "Sony lateral CA reads signed red then blue knots inside the metadata prefix" {
    var bytes: [104]u8 = @splat(0);
    bytes[8] = 2;
    tiff.field(&bytes, 10, .little, 0x7034, 3, 1, 1);
    tiff.field(&bytes, 22, .little, 0x7035, 8, 33, 38);
    bytes[38] = 32;
    for (0..32) |i|
        std.mem.writeInt(i16, bytes[40 + 2 * i ..][0..2], @as(i16, @intCast(i)) - 16, .little);
    const input = Input{
        .root = .{ .data = &.{}, .order = .little, .rows = &.{} },
        .raw = try mosaic(&bytes, 8),
        .payload = &.{},
        .layout = .{ .compressed = @splat(0) },
        .neutral = .{ 1, 1, 1 },
        .iso = 250,
    };
    try std.testing.expect(!sg_a7iv_profile_supported("", 0, false));
    try std.testing.expect(input.supportsDetail());
    var other = input;
    for ([_]u16{ 99, 100, 160, 250, 251, 320, 800, 6400, 6401 }) |iso| {
        other.iso = iso;
        try std.testing.expectEqual(iso >= 100 and iso <= 250, other.controlled());
        other.layout = .{ .lossless = @splat(0) };
        try std.testing.expectEqual(iso >= 100 and iso <= 6400, other.controlled());
        other = input;
    }
    other.iso = 100;
    try std.testing.expect(!other.supportsDetail());
    other.layout = .{ .lossless = @splat(0) };
    try std.testing.expect(other.supportsDetail());
    for ([_]u16{ 250, 12800 }) |iso| {
        other.iso = iso;
        try std.testing.expect(!other.supportsDetail());
    }
    const ca = try input.lateralCA();
    try std.testing.expectEqual(-16, ca[0][0]);
    try std.testing.expectEqual(-1, ca[0][15]);
    try std.testing.expectEqual(0, ca[1][0]);
    try std.testing.expectEqual(15, ca[1][15]);
    for ([_]usize{ 18, 38 }) |i| {
        bytes[i] ^= 1;
        try std.testing.expectError(error.UnsupportedArw, input.lateralCA());
        try std.testing.expect(!input.supportsDetail());
        try std.testing.expect(!input.controlled());
        bytes[i] ^= 1;
    }
    for ([_]usize{ 24, 26 }) |i| {
        bytes[i] ^= 1;
        try std.testing.expectError(error.InvalidDirectory, input.lateralCA());
        bytes[i] ^= 1;
    }
    bytes[30] += 1;
    try std.testing.expectError(error.InvalidOffset, input.lateralCA());
}

test "Sony distortion is optional and requires the matching lens, layout and signed packet" {
    var bytes: [132]u8 = @splat(0);
    bytes[8] = 1;
    tiff.field(&bytes, 10, .little, 34665, 4, 1, 26);
    bytes[26] = 1;
    tiff.field(&bytes, 28, .little, 42036, 2, 15, 76);
    @memcpy(bytes[76..91], "FE 50mm F2.5 G\x00");
    bytes[44] = 2;
    tiff.field(&bytes, 46, .little, 0x7036, 3, 1, 17);
    tiff.field(&bytes, 58, .little, 0x7037, 8, 17, 98);
    bytes[98] = 16;
    for (0..16) |i|
        std.mem.writeInt(i16, bytes[100 + i * 2 ..][0..2], @as(i16, @intCast(i)) - 7, .little);
    var input = Input{
        .root = try Ifd.init(&bytes, .little, 8),
        .raw = try mosaic(&bytes, 44),
        .payload = &.{},
        .layout = .{ .compressed = @splat(0) },
        .neutral = .{ 1, 1, 1 },
        .iso = 100,
    };
    try std.testing.expectEqual(-7, (try input.distortion())[0]);
    try std.testing.expectEqual(3520, input.optics().cx);
    input.layout = .{ .lossless = @splat(0) };
    try std.testing.expectError(error.InvalidDirectory, input.distortion());
    tiff.field(&bytes, 28, .little, 42036, 2, 21, 76);
    @memcpy(bytes[76..97], "FE 24-105mm F4 G OSS\x00");
    try std.testing.expectEqual(8, (try input.distortion())[15]);
    try std.testing.expectEqual(2343, input.optics().cy);
    for ([_]usize{ 54, 76, 98 }) |i| {
        bytes[i] ^= 1;
        try std.testing.expectError(error.UnsupportedArw, input.distortion());
        bytes[i] ^= 1;
    }
    for ([_]usize{ 30, 48, 50, 60, 62 }) |i| {
        bytes[i] ^= 1;
        try std.testing.expectError(error.InvalidDirectory, input.distortion());
        bytes[i] ^= 1;
    }
    bytes[66] += 1;
    try std.testing.expectError(error.InvalidOffset, input.distortion());
}
