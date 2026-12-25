//! Borrowed slices from the measured four-track R6 Mark III still layout.
//! Container only. Check camera identity and decode the lossless stream separately.
const std = @import("std");
const Bytes = []const u8;
const invalid = error.InvalidContainer;
pub const Container = struct {
    cmt1: Bytes,
    cmt2: Bytes,
    cmt3: Bytes,
    color: Bytes,
    lens: Bytes,
    raw: Bytes,
};

fn le16(p: Bytes) u16 {
    return std.mem.readInt(u16, p[0..2], .little);
}
fn le32(p: Bytes) u32 {
    return std.mem.readInt(u32, p[0..4], .little);
}
fn be32(p: Bytes) u32 {
    return std.mem.readInt(u32, p[0..4], .big);
}
fn be64(p: Bytes) u64 {
    return std.mem.readInt(u64, p[0..8], .big);
}
fn slice(p: Bytes, start: usize, n: usize) !Bytes {
    if (start > p.len or n > p.len - start) return invalid;
    return p[start..][0..n];
}

// Maker directories are unsorted and omit the TIFF next-IFD pointer.
pub fn field(tiff: Bytes, tag: u16, kind: u16, count: u32) !Bytes {
    if (tiff.len < 10 or !std.mem.startsWith(u8, tiff, "II*\x00\x08\x00\x00\x00")) return invalid;
    return try optionalField(tiff, tag, kind, count) orelse invalid;
}

// DNG MakN preserves the directory and its offsets but replaces the first eight bytes.
pub fn optionalField(tiff: Bytes, tag: u16, kind: u16, count: u32) !?Bytes {
    if (tiff.len < 10) return invalid;
    const rows = try slice(tiff, 10, 12 * @as(usize, le16(tiff[8..])));
    const stride: usize = switch (kind) {
        1, 2, 7 => 1,
        3 => 2,
        4, 9 => 4,
        5, 10 => 8,
        else => return invalid,
    };
    const size = std.math.mul(usize, count, stride) catch return invalid;
    var value: ?Bytes = null;
    var rest = rows;
    while (rest.len != 0) : (rest = rest[12..]) {
        if (le16(rest) != tag) continue;
        if (value != null or le16(rest[2..]) != kind or le32(rest[4..]) != count or size == 0) return invalid;
        if (size <= 4) {
            value = rest[8..][0..size];
        } else {
            const offset = le32(rest[8..]);
            if (offset < 10 + rows.len) return invalid;
            value = try slice(tiff, offset, size);
        }
    }
    return value;
}

// Only the observed single-sample still layout. Consume each box inside its
// parent in order so a duplicate track or box cannot replace a validated one.
fn box(rest: *Bytes, name: *const [4]u8) !Bytes {
    const p = rest.*;
    if (p.len < 8 or !std.mem.eql(u8, p[4..8], name)) return invalid;
    const size = be32(p);
    const large = size == 1;
    const start: usize = if (large) 16 else 8;
    if (p.len < start) return invalid;
    const end: u64 = if (large) be64(p[8..]) else size;
    if (end < start or end > p.len) return invalid;
    rest.* = p[@intCast(end)..];
    return p[start..@intCast(end)];
}

fn words(p: Bytes, values: []const u32) !void {
    if (p.len != values.len * 4) return invalid;
    for (values, 0..) |v, i| if (be32(p[i * 4 ..]) != v) return invalid;
}

const Track = struct { entry: Bytes, sample: Bytes };
fn track(movie: *Bytes, id: u32, file: Bytes, lower: *usize) !Track {
    const meta = id == 4;
    var trak = try box(movie, "trak");
    const header = try box(&trak, "tkhd");
    if (header.len != 84 or be32(header) != 7 or be32(header[12..]) != id) return invalid;
    var media = try box(&trak, "mdia");
    _ = try box(&media, "mdhd");
    const handler = try box(&media, "hdlr");
    if (handler.len < 12 or !std.mem.eql(u8, handler[8..12], if (meta) "meta" else "vide")) return invalid;
    var info = try box(&media, "minf");
    _ = try box(&info, if (meta) "nmhd" else "vmhd");
    _ = try box(&info, "dinf");
    var table = try box(&info, "stbl");
    if (trak.len != 0 or media.len != 0 or info.len != 0) return invalid;
    var desc = try box(&table, "stsd");
    if (desc.len < 8 or be64(desc) != 1) return invalid;
    desc = desc[8..];
    const entry = try box(&desc, if (meta) "CTMD" else "CRAW");
    if (desc.len != 0 or entry.len < 8 or be64(entry) != 1) return invalid;
    try words(try box(&table, "stts"), &.{ 0, 1, 1, 1 });
    try words(try box(&table, "stsc"), &.{ 0, 1, 1, 1, 1 });
    if (!meta) _ = try box(&table, "free");
    const sizes = try box(&table, "stsz");
    if (sizes.len != @as(usize, if (meta) 12 else 16) or be32(sizes) != 0 or be32(sizes[8..]) != 1) return invalid;
    if (!meta and be32(sizes[4..]) != 0) return invalid;
    const size = if (meta) be32(sizes[4..]) else be32(sizes[12..]);
    _ = try box(&table, "free");
    const offsets = try box(&table, "co64");
    if (table.len != 0 or offsets.len != 16 or be64(offsets) != 1) return invalid;
    const offset = be64(offsets[8..]);
    if (offset < lower.* or offset > file.len or size == 0) return invalid;
    const sample = try slice(file, @intCast(offset), size);
    lower.* = @as(usize, @intCast(offset)) + size;
    return .{ .entry = entry, .sample = sample };
}

// CTMD declares each item's format, ID and length in big endian. The
// corresponding sample uses little endian and nests maker TIFFs in 0x927c.
fn makers(t: Track) ![2]Bytes {
    if (t.entry.len != 76 or be32(t.entry[8..]) != 8) return invalid;
    var out: [2]Bytes = undefined;
    var rest = t.sample;
    for ([_]u16{ 1, 3, 4, 5, 7, 8, 9, 14 }, 0..) |id, i| {
        const desc = t.entry[12 + 8 * i ..];
        const size = be32(desc[4..]);
        const flag: u32 = if (id >= 7 and id <= 9) 0x01010000 else 0;
        if (be32(desc) != flag + id or size < 12 or size > 1 << 20) return invalid;
        const item = try slice(rest, 0, size);
        rest = rest[size..];
        if (le32(item) != size or le32(item[4..]) != flag + id) return invalid;
        if (id == 8 or id == 9) {
            const expected = if (id == 8) @as(usize, 106806) else 4346;
            if (size != expected or le32(item[12..]) != size - 12 or le32(item[16..]) != 0x927c) return invalid;
            const maker = item[20..];
            const count: u16 = if (id == 8) 4 else 5;
            if (le16(maker[8..]) != count) return invalid;
            out[id - 8] = maker;
        }
    }
    if (rest.len != 0) return invalid;
    return out;
}

pub fn parse(file: Bytes) !Container {
    if (file.len > 256 << 20) return invalid;
    var rest = file;
    try words(try box(&rest, "ftyp"), &.{ 0x63727820, 1, 0x63727820, 0x69736f6d });
    var movie = try box(&rest, "moov");
    _ = try box(&rest, "uuid");
    _ = try box(&rest, "uuid");
    _ = try box(&rest, "free");
    const data = try box(&rest, "mdat");
    if (rest.len != 0) return invalid;
    var lower = file.len - data.len;

    const uuid = try box(&movie, "uuid");
    try words(try slice(uuid, 0, 16), &.{ 0x85c0b687, 0x820f11e0, 0x8111f4ce, 0x462b6a48 });
    var canon = uuid[16..];
    _ = try box(&canon, "CNCV");
    _ = try box(&canon, "CCTP");
    _ = try box(&canon, "CTBO");
    _ = try box(&canon, "free");
    const cmt1 = try box(&canon, "CMT1");
    const cmt2 = try box(&canon, "CMT2");
    const cmt3 = try box(&canon, "CMT3");
    _ = try box(&canon, "CMT4");
    _ = try box(&canon, "THMB");
    if (canon.len != 0) return invalid;

    _ = try box(&movie, "mvhd");
    _ = try track(&movie, 1, file, &lower);
    _ = try track(&movie, 2, file, &lower);
    const raw = try track(&movie, 3, file, &lower);
    const tables = try makers(try track(&movie, 4, file, &lower));
    if (movie.len != 0 or lower != file.len) return invalid;
    if (raw.entry.len < 82 or be32(raw.entry[24..]) != 6960 << 16 | 4640 or be32(raw.entry[78..]) != 0x10001) return invalid;
    var details = raw.entry[82..];
    const cmp1 = try box(&details, "CMP1");
    // Single 7144 x 4760 tile, 14-bit RGGB, four planes, lossless,
    // no wavelet levels and a 112-byte media header.
    try words(cmp1, &.{
        0xff000030, 0x01000000, 7144,       4760,       7144, 4760, 0x0e400000, 112, 0,
        0x01010000, 0x01010000, 0x01010000, 0x01010000,
    });
    const cdi1 = try box(&details, "CDI1");
    try words(cdi1, &.{
        0, 56, 0x49414431, 0, 7144 << 16 | 4760, 0x10002, 0x10000,
        172 << 16 | 108, 7131 << 16 | 4747, // inclusive crop
        0,              159 << 16 | 4751,  160 << 16, 7143 << 16 | 95, // masked margins
        160 << 16 | 96, 7143 << 16 | 4751,
    });
    _ = try box(&details, "free");
    if (details.len != 0) return invalid;

    const color = try field(tables[0], 0x4001, 3, 3778);
    const lens = try field(tables[1], 0x4015, 7, 1500);
    // Item 8 stores a 4608-byte block before ColorData. The lens block
    // starts immediately after item 9's directory. Reject redirected tags.
    if (color.ptr != tables[0].ptr + 58 + 4608 or lens.ptr != tables[1].ptr + 70) return invalid;
    return .{
        .cmt1 = cmt1,
        .cmt2 = cmt2,
        .cmt3 = cmt3,
        .color = color,
        .lens = lens,
        .raw = raw.sample,
    };
}

test "BMFF boxes cannot escape parents or be implicitly zero-sized" {
    for ([_]Bytes{
        "",
        "\x00\x00\x00\x00mdat",
        "\x00\x00\x00\x04mdat",
        "\x00\x00\x00\x09mdat",
        "\x00\x00\x00\x01mdat",
        "\x00\x00\x00\x01mdat" ++ "\xff\xff\xff\xff\xff\xff\xff\xff",
    }) |bad| {
        var rest = bad;
        try std.testing.expectError(invalid, box(&rest, "mdat"));
    }
}

test "CTMD maker values stay inside the current item and reject duplicate tags" {
    const head = "II*\x00\x08\x00\x00\x00";
    const row = "\x15\x40\x07\x00\x05\x00\x00\x00";
    const ptr = "\x16\x00\x00\x00";
    const first = head ++ "\x01\x00" ++ row;
    try std.testing.expectEqualStrings("12345", try field(first ++ ptr ++ "12345", 0x4015, 7, 5));
    for ([_]Bytes{
        first ++ ptr ++ "1234",
        first ++ "\xff\xff\xff\xff" ++ "12345",
        first ++ "\x15\x00\x00\x00" ++ "12345",
        head ++ "\x02\x00" ++ row ++ "\x22\x00\x00\x00" ++ row ++ "\x22\x00\x00\x00" ++ "12345",
    }) |bad| try std.testing.expectError(invalid, field(bad, 0x4015, 7, 5));
}
