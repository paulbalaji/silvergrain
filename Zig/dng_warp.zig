// Detect mandatory DNG or NEF geometry without decoding pixels. Only visit IFD0
// and its direct SubIFDs, never follow arbitrary directory chains.
const std = @import("std");
const Endian = std.lang.Endian;

fn word(bytes: []const u8, order: Endian) u32 {
    return std.mem.readInt(u32, bytes[0..4], order);
}

fn short(bytes: []const u8, order: Endian) u16 {
    return std.mem.readInt(u16, bytes[0..2], order);
}

fn region(data: []const u8, offset: usize, size: usize) ![]const u8 {
    if (offset < 8 or offset > data.len or size > data.len - offset) return error.InvalidOffset;
    return data[offset..][0..size];
}

fn warp(params: []const u8, planes: usize) !bool {
    if (params.len < 4) return error.InvalidWarp;
    const n: usize = word(params, .big);
    if ((n != 1 and n != planes) or params.len != 20 + 48 * n) return error.InvalidWarp;
    var changed = false;
    for (0..6 * n + 2) |i| {
        const x: f64 = @bitCast(std.mem.readInt(u64, params[4 + i * 8 ..][0..8], .big));
        if (!std.math.isFinite(x)) return error.InvalidWarp;
        if (i >= 6 * n) {
            if (x < 0 or x > 1) return error.InvalidCenter;
        } else if (i % 6 == 0) {
            if (x <= 0) return error.InvalidWarp;
            if (x != 1) changed = true;
        } else if (x != 0) changed = true;
    }
    return changed;
}

// DNG 1.7.1 chapter 7: opcode headers and parameters are always big-endian.
fn required(list: []const u8, planes: usize) !bool {
    if (list.len < 4) return error.InvalidList;
    const count = word(list, .big);
    if (count > 256) return error.InvalidList;
    var rest = list[4..];
    var found = false;
    for (0..count) |_| {
        if (rest.len < 16) return error.InvalidList;
        const id = word(rest, .big);
        const version = word(rest[4..], .big);
        const flags = word(rest[8..], .big);
        const size: usize = word(rest[12..], .big);
        rest = rest[16..];
        if (size > rest.len) return error.InvalidList;
        if (id == 1) {
            if (version != 0x01030000 or flags > 3) return error.InvalidWarp;
            if (try warp(rest[0..size], planes) and flags & 1 == 0) found = true;
        }
        rest = rest[size..];
    }
    return found and rest.len == 0;
}

fn byteOrder(bytes: []const u8) !Endian {
    if (bytes.len >= 8) {
        if (std.mem.eql(u8, bytes[0..4], "II*\x00")) return .little;
        if (std.mem.eql(u8, bytes[0..4], "MM\x00*")) return .big;
    }
    return error.InvalidHeader;
}

fn entries(data: []const u8, order: Endian, offset: usize) ![]const [12]u8 {
    const count: usize = short(try region(data, offset, 2), order);
    if (count > 1024) return error.InvalidDirectory;
    const ifd = try region(data, offset, 6 + count * 12);
    return std.mem.bytesAsSlice([12]u8, ifd[2 .. ifd.len - 4]);
}

// ExifTool Nikon::NEFInfo tag 5, DistortionInfo version 0100.
// The inner TIFF has its own byte order and offsets relative to its header.
// 1 is optional, 2 is off. Only 3 requires the built-in correction.
fn nikonRequired(info: []const u8) !bool {
    if (!std.mem.startsWith(u8, info, "Nikon\x00\x01\x03\x00\x00")) return false;
    const tiff = info[10..];
    const order = try byteOrder(tiff);
    var previous: u16 = 0;
    var found = false;
    for (try entries(tiff, order, word(tiff[4..], order))) |*row| {
        const tag = short(row, order);
        if (tag <= previous) return error.InvalidDirectory;
        previous = tag;
        if (tag != 5) continue;
        if (short(row[2..], order) != 7 or word(row[4..], order) != 84) return false;
        const distortion = try region(tiff, word(row[8..], order), 84);
        found = std.mem.startsWith(u8, distortion, "0100\x03");
    }
    return found;
}

const Format = enum { dng, nef };

fn directory(data: []const u8, order: Endian, offset: usize, comptime root: bool, comptime format: Format) !bool {
    var zr = false;
    var info: ?[]const u8 = null;
    var dng = false;
    var full = true;
    var photo: u16 = 0;
    var samples: u16 = 1;
    var colors: usize = 3;
    var list: ?[]const u8 = null;
    var children: []const u8 = &.{};
    var previous: u16 = 0;
    for (try entries(data, order, offset)) |*row| {
        const tag = short(row, order);
        if (tag <= previous) return error.InvalidDirectory;
        previous = tag;
        const kind = short(row[2..], order);
        const n: usize = word(row[4..], order);
        const value = row[8..];
        switch (tag) {
            254 => full = kind == 4 and n == 1 and word(value, order) == 0,
            262, 277 => {
                if (kind != 3 or n != 1) return error.InvalidDirectory;
                if (tag == 262) photo = short(value, order) else samples = short(value, order);
            },
            272 => if (root and format == .nef and kind == 2 and n == 9) {
                zr = std.mem.eql(u8, try region(data, word(value, order), n), "NIKON ZR\x00");
            },
            330 => if (root) {
                if ((kind != 4 and kind != 13) or n == 0 or n > 32) return error.InvalidDirectory;
                children = if (n == 1) value else try region(data, word(value, order), 4 * n);
            },
            50706 => dng = kind == 1 and n == 4 and value[0] == 1,
            50710 => if (format == .dng) {
                if (kind != 1 or n == 0 or n > 4) return error.InvalidDirectory;
                colors = n;
            },
            51022 => if (format == .dng) {
                if (kind != 7 or n < 4) return error.InvalidList;
                list = if (n == 4) value else try region(data, word(value, order), n);
            },
            0xc7d5 => if (!root and format == .nef and kind == 7) {
                info = try region(data, word(value, order), n);
            },
            else => {},
        }
    }
    if (root) switch (format) {
        .dng => if (!dng) return false,
        .nef => if (dng or !zr) return false,
    };
    if (format == .nef) {
        if (full and photo == 32803) {
            if (info) |bytes| return nikonRequired(bytes);
        }
    } else if (full and (photo == 32803 or photo == 34892)) {
        if (list) |bytes| {
            const planes = if (photo == 32803) colors else samples;
            if (planes == 0 or planes > 4) return error.InvalidDirectory;
            if (try required(bytes, planes)) return true;
        }
    }
    if (root) {
        for (0..children.len / 4) |i| {
            if (try directory(data, order, word(children[4 * i ..], order), false, format)) return true;
        }
    }
    return false;
}

pub export fn sg_dng_requires_warp(bytes: [*]const u8, len: usize) bool {
    const order = byteOrder(bytes[0..len]) catch return false;
    return directory(bytes[0..len], order, word(bytes[4..8], order), true, .dng) catch false;
}

pub export fn sg_nef_requires_warp(bytes: [*]const u8, len: usize) bool {
    const order = byteOrder(bytes[0..len]) catch return false;
    return directory(bytes[0..len], order, word(bytes[4..8], order), true, .nef) catch false;
}

fn put(data: []u8, offset: usize, value: u32, order: Endian) void {
    std.mem.writeInt(u32, data[offset..][0..4], value, order);
}

fn field(data: []u8, offset: usize, order: Endian, tag: u16, kind: u16, count: u32, value: u32) void {
    std.mem.writeInt(u16, data[offset..][0..2], tag, order);
    std.mem.writeInt(u16, data[offset + 2 ..][0..2], kind, order);
    put(data, offset + 4, count, order);
    put(data, offset + 8, value, order);
}

fn fixture(order: Endian, child: bool) [176]u8 {
    var data: [176]u8 = @splat(0);
    @memcpy(data[0..4], if (order == .little) "II*\x00" else "MM\x00*");
    put(&data, 4, 8, order);
    std.mem.writeInt(u16, data[8..10], if (child) 2 else 4, order);
    if (child) {
        field(&data, 10, order, 330, 4, 1, 40);
        std.mem.writeInt(u16, data[40..42], 3, order);
    }
    const image: usize = if (child) 42 else 10;
    field(&data, image, order, 254, 4, 1, 0);
    field(&data, image + 12, order, 262, 3, 1, 0);
    std.mem.writeInt(u16, data[image + 20 ..][0..2], 32803, order);
    const version: usize = if (child) 22 else 34;
    field(&data, version, order, 50706, 1, 4, 0);
    put(&data, version + 8, 0x01040000, .big);
    field(&data, if (child) 66 else 46, order, 51022, 7, 88, 88);
    put(&data, 88, 1, .big);
    put(&data, 92, 1, .big);
    put(&data, 96, 0x01030000, .big);
    put(&data, 104, 68, .big);
    put(&data, 108, 1, .big);
    std.mem.writeInt(u64, data[112..120], @bitCast(@as(f64, 1)), .big);
    std.mem.writeInt(u64, data[120..128], @bitCast(@as(f64, -0.02)), .big);
    std.mem.writeInt(u64, data[160..168], @bitCast(@as(f64, 0.5)), .big);
    std.mem.writeInt(u64, data[168..176], @bitCast(@as(f64, 0.5)), .big);
    return data;
}

test "DNG mandatory warp in either byte order, root or direct SubIFD" {
    for ([_]Endian{ .little, .big }) |order| {
        for ([_]bool{ false, true }) |child| {
            var bytes = fixture(order, child);
            try std.testing.expect(sg_dng_requires_warp(&bytes, bytes.len));
            for (0..bytes.len) |n| try std.testing.expect(!sg_dng_requires_warp(&bytes, n));
            put(&bytes, 100, 2, .big); // Skippable only at preview quality.
            try std.testing.expect(sg_dng_requires_warp(&bytes, bytes.len));
            put(&bytes, 100, 1, .big);
            try std.testing.expect(!sg_dng_requires_warp(&bytes, bytes.len));
            put(&bytes, 100, 0, .big);
            put(&bytes, if (child) 50 else 18, 1, order);
            try std.testing.expect(!sg_dng_requires_warp(&bytes, bytes.len));
        }
    }
}

test "DNG rejects invalid directories, bogus sizes, truncated lists, identity and invalid coefficients" {
    const cases = [_][2]u32{
        .{ 0, 0 },            .{ 4, 0xffffffff },  .{ 8, 0xffff0000 },  .{ 30, 0x00060000 },
        .{ 42, 0 },           .{ 50, 0xffffffff }, .{ 54, 0xffffffff }, .{ 88, 2 },
        .{ 88, 0xffffffff },  .{ 92, 2 },          .{ 96, 0 },          .{ 104, 0xffffffff },
        .{ 108, 0 },          .{ 108, 3 },         .{ 112, 0 },         .{ 120, 0x7ff00000 },
        .{ 160, 0x40000000 },
    };
    for (cases) |pair| {
        var bytes = fixture(.big, false);
        put(&bytes, pair[0], pair[1], .big);
        try std.testing.expect(!sg_dng_requires_warp(&bytes, bytes.len));
    }
    var identity = fixture(.big, false);
    @memset(identity[120..128], 0);
    try std.testing.expect(!sg_dng_requires_warp(&identity, identity.len));
    var cycle = fixture(.little, true);
    put(&cycle, 18, 8, .little);
    try std.testing.expect(!sg_dng_requires_warp(&cycle, cycle.len));
    put(&cycle, 14, 0xffffffff, .little);
    try std.testing.expect(!sg_dng_requires_warp(&cycle, cycle.len));
}

test "DNG follows a SubIFD array and skips preceding opcodes for linear raw" {
    var bytes: [224]u8 = @splat(0);
    const original = fixture(.big, true);
    @memcpy(bytes[0..92], original[0..92]);
    field(&bytes, 10, .big, 330, 13, 2, 208);
    put(&bytes, 208, 192, .big);
    put(&bytes, 212, 40, .big);
    std.mem.writeInt(u16, bytes[62..64], 34892, .big);
    field(&bytes, 66, .big, 51022, 7, 104, 88);
    put(&bytes, 88, 2, .big);
    put(&bytes, 92, 99, .big);
    put(&bytes, 96, 0x01030000, .big);
    put(&bytes, 100, 1, .big);
    @memcpy(bytes[108..192], original[92..]);
    try std.testing.expect(sg_dng_requires_warp(&bytes, bytes.len));
}

fn nefFixture(order: Endian, nested: Endian) [244]u8 {
    var data: [244]u8 = @splat(0);
    @memcpy(data[0..4], if (order == .little) "II*\x00" else "MM\x00*");
    put(&data, 4, 8, order);
    std.mem.writeInt(u16, data[8..10], 2, order);
    field(&data, 10, order, 272, 2, 9, 38);
    field(&data, 22, order, 330, 4, 2, 56);
    @memcpy(data[38..47], "NIKON ZR\x00");
    put(&data, 56, 64, order);
    put(&data, 60, 82, order);
    std.mem.writeInt(u16, data[64..66], 1, order);
    field(&data, 66, order, 254, 4, 1, 1);
    std.mem.writeInt(u16, data[82..84], 3, order);
    field(&data, 84, order, 254, 4, 1, 0);
    field(&data, 96, order, 262, 3, 1, 0);
    std.mem.writeInt(u16, data[104..106], 32803, order);
    field(&data, 108, order, 0xc7d5, 7, 120, 124);
    @memcpy(data[124..134], "Nikon\x00\x01\x03\x00\x00");
    const inner = data[134..];
    @memcpy(inner[0..4], if (nested == .little) "II*\x00" else "MM\x00*");
    put(inner, 4, 8, nested);
    std.mem.writeInt(u16, inner[8..10], 1, nested);
    field(inner, 10, nested, 5, 7, 84, 26);
    @memcpy(inner[26..31], "0100\x03");
    return data;
}

test "Nikon ZR only requires a warp for mandatory NEF distortion correction" {
    for ([_]Endian{ .little, .big }) |order| {
        for ([_]Endian{ .little, .big }) |nested| {
            var bytes = nefFixture(order, nested);
            try std.testing.expect(sg_nef_requires_warp(&bytes, bytes.len));
            try std.testing.expect(!sg_dng_requires_warp(&bytes, bytes.len));
            for (0..bytes.len) |n| try std.testing.expect(!sg_nef_requires_warp(&bytes, n));
            for ([_]u8{ 0, 1, 2, 4, 255 }) |flag| {
                bytes[164] = flag;
                try std.testing.expect(!sg_nef_requires_warp(&bytes, bytes.len));
            }
        }
    }
}

test "NEF rejects other models, previews, unsupported versions and invalid nested offsets" {
    const original = nefFixture(.little, .little);
    for ([_]usize{ 45, 60, 92, 104, 110, 112, 116, 124, 131, 134, 138, 142, 144, 146, 148, 152, 160 }) |i| {
        var bytes = original;
        bytes[i] ^= 0xff;
        try std.testing.expect(!sg_nef_requires_warp(&bytes, bytes.len));
    }
    var truncated = original;
    put(&truncated, 112, 119, .little); // Last byte lies outside NEFInfo but inside the file.
    try std.testing.expect(!sg_nef_requires_warp(&truncated, truncated.len));
}
