//! Metadata checks for the measured full-size R6 Mark III lossless CR3 layout.
//! The container parser checks the 14-bit RGGB CMP1 and CDI1 crop boxes.
const std = @import("std");
const cr3 = @import("r6_container.zig");

// Canon records the same body, quality and RF lens identifiers in the
// original CR3 and in MakerNotes preserved by the lossless DNG conversion.
pub const model_id = 0x80000518;
pub const raw_quality = 4;
pub const Lens = struct { name: [:0]const u8, mm: u16, id: u16, knots: u16 };
pub const lenses = [_]Lens{
    .{ .name = "RF20mm F1.4 L VCM", .mm = 20, .id = 327, .knots = 12 },
    .{ .name = "RF45mm F1.2 STM", .mm = 45, .id = 330, .knots = 23 },
    .{ .name = "RF50mm F1.4 L VCM", .mm = 50, .id = 325, .knots = 17 },
    .{ .name = "RF85mm F1.4 L VCM", .mm = 85, .id = 328, .knots = 13 },
    .{ .name = "RF85mm F2 MACRO IS STM", .mm = 85, .id = 267, .knots = 16 },
    .{ .name = "RF24-70mm F2.8 L IS USM", .mm = 70, .id = 263, .knots = 16 },
};

// Canon switches optical black independently of specular white. Use
// the file's measured span, including at intermediate exposure indices.
// BaselineExposure is common to conversions with the same level pair.
pub const Levels = enum {
    base,
    low,
    high,

    pub fn parse(iso: u16, pedestal: u16) !Levels {
        if (iso < 100 or iso > 6400) return error.UnsupportedCamera;
        return switch (pedestal) {
            512 => if (iso == 100) .base else .low,
            2048 => if (iso == 100) error.UnsupportedLevels else .high,
            else => error.UnsupportedLevels,
        };
    }

    pub fn black(self: Levels) u16 {
        return if (self == .high) 2048 else 512;
    }

    pub fn white(self: Levels) u16 {
        return if (self == .base) 13995 else 14351;
    }

    pub fn baseline(self: Levels) f64 {
        return switch (self) {
            .base => 0.26,
            .low => 0.30,
            .high => 0.28,
        };
    }
};

pub fn rotated(orientation: u16) !bool {
    return switch (orientation) {
        1 => false,
        8 => true,
        else => error.UnsupportedCamera,
    };
}

pub const Identity = struct {
    levels: Levels,
    rotated: bool,
    lens: Lens,
    neutral: [3]f64,
};

fn short(bytes: []const u8, index: usize) u16 {
    return std.mem.readInt(u16, bytes[index * 2 ..][0..2], .little);
}

fn scalar(tiff: []const u8, tag: u16) !u16 {
    return short(try cr3.field(tiff, tag, 3, 1), 0);
}

fn long(tiff: []const u8, tag: u16) !u32 {
    return std.mem.readInt(u32, (try cr3.field(tiff, tag, 4, 1))[0..4], .little);
}

fn lensModel(exif: []const u8, maker: []const u8, lens: []const u8) !Lens {
    if (lens.len != 1500) return error.UnsupportedLens;
    const focal = try cr3.field(exif, 37386, 5, 1);
    const numerator = std.mem.readInt(u32, focal[0..4], .little);
    const denominator: u64 = std.mem.readInt(u32, focal[4..8], .little);
    if (denominator == 0) return error.UnsupportedLens;
    const file = try cr3.field(maker, 0x93, 3, 91);
    inline for (lenses) |lens_spec| {
        const name = lens_spec.name;
        const mm = lens_spec.mm;
        if (numerator == mm * denominator and short(file, 61) == lens_spec.id and
            short(lens, 598) == mm and short(lens, 680) == mm and
            std.mem.eql(u8, try cr3.field(exif, 42036, 2, name.len + 1), name ++ "\x00")) return lens_spec;
    }
    return error.UnsupportedLens;
}

// ColorData version 66. The four optical black levels precede normal
// white and specular white. The latter defines the measured sensor span.
fn asShot(color: []const u8, levels: Levels) ![3]f64 {
    if (color.len != 3778 * 2 or short(color, 0) != 66) return error.UnsupportedColorData;
    for (656..660) |i| if (short(color, i) != levels.black()) return error.UnsupportedLevels;
    if (short(color, 661) != levels.white()) return error.UnsupportedLevels;
    const red = short(color, 105);
    const blue = short(color, 108);
    if (short(color, 106) != 1024 or short(color, 107) != 1024 or
        red < 1024 or blue < 1024 or red > 16383 or blue > 16383) return error.UnsupportedNeutral;
    return .{ 1024 / @as(f64, @floatFromInt(red)), 1, 1024 / @as(f64, @floatFromInt(blue)) };
}

pub fn read(boxes: cr3.Container) !Identity {
    const root = boxes.cmt1;
    const exif = boxes.cmt2;
    const maker = boxes.cmt3;
    const iso = try scalar(exif, 34855);
    const model = "Canon EOS R6 Mark III\x00";
    if (!std.mem.eql(u8, try cr3.field(root, 271, 2, 6), "Canon\x00") or
        !std.mem.eql(u8, try cr3.field(root, 272, 2, model.len), model) or
        try long(maker, 0x10) != model_id or
        try long(exif, 34866) != iso) return error.UnsupportedCamera;

    // Canon CameraSettings quality 4 is RAW. Reject C-RAW even when
    // the nominal sensor dimensions and the recording crop agree.
    const settings = try cr3.field(maker, 1, 3, 73);
    if (short(settings, 3) != raw_quality) return error.UnsupportedQuality;
    const sensor = try cr3.field(maker, 0xe0, 3, 17);
    // SensorInfo stores inclusive left, top, right and bottom borders.
    if (short(sensor, 1) != 7144 or short(sensor, 2) != 4760 or
        short(sensor, 5) != 172 or short(sensor, 6) != 108 or
        short(sensor, 7) != 7131 or short(sensor, 8) != 4747 or
        try scalar(exif, 40962) != 6960 or try scalar(exif, 40963) != 4640) return error.UnsupportedCrop;
    const lens = try lensModel(exif, maker, boxes.lens);
    const levels = try Levels.parse(iso, short(boxes.color, 656));
    return .{
        .lens = lens,
        .neutral = try asShot(boxes.color, levels),
        .levels = levels,
        .rotated = try rotated(try scalar(root, 274)),
    };
}

test "R6 version 66 retains As Shot integer gain precision and requires all four recorded black levels" {
    var bytes: [3778 * 2]u8 = @splat(0);
    bytes[0] = 66;
    for ([_]u16{ 1949, 1024, 1024, 1833 }, 105..) |value, i|
        std.mem.writeInt(u16, bytes[i * 2 ..][0..2], value, .little);
    for (656..660) |i| bytes[i * 2 + 1] = 2;
    std.mem.writeInt(u16, bytes[1322..1324], 13995, .little);
    try std.testing.expectEqual([3]f64{ 1024.0 / 1949.0, 1, 1024.0 / 1833.0 }, try asShot(&bytes, .base));
    try std.testing.expectError(error.UnsupportedColorData, asShot(bytes[0..1324], .base));
    for ([_]usize{ 656, 657, 658, 659, 661 }) |i| {
        bytes[i * 2] ^= 1;
        try std.testing.expectError(error.UnsupportedLevels, asShot(&bytes, .base));
        bytes[i * 2] ^= 1;
    }
    try std.testing.expectError(error.UnsupportedLevels, asShot(&bytes, .high));
    std.mem.writeInt(u16, bytes[1322..1324], 14351, .little);
    _ = try asShot(&bytes, .low);
    try std.testing.expectError(error.UnsupportedLevels, asShot(&bytes, .base));
    for (656..660) |i| bytes[i * 2 + 1] = 8;
    std.mem.writeInt(u16, bytes[1322..1324], 14351, .little);
    _ = try asShot(&bytes, .high);
    try std.testing.expectError(error.UnsupportedLevels, asShot(&bytes, .base));
}

test "R6 checks both range edges and selects recorded levels between them" {
    try std.testing.expectEqual(Levels.base, try Levels.parse(100, 512));
    try std.testing.expectEqual(Levels.low, try Levels.parse(160, 512));
    try std.testing.expectEqual(Levels.high, try Levels.parse(640, 2048));
    for ([_]u16{ 101, 250, 320, 400, 639, 641, 800, 3200, 6400 }) |iso| {
        try std.testing.expectEqual(Levels.low, try Levels.parse(iso, 512));
        try std.testing.expectEqual(Levels.high, try Levels.parse(iso, 2048));
    }
    for ([_]u16{ 0, 99, 6401, 65535 }) |iso|
        try std.testing.expectError(error.UnsupportedCamera, Levels.parse(iso, 512));
    try std.testing.expectError(error.UnsupportedLevels, Levels.parse(100, 2048));
    try std.testing.expectError(error.UnsupportedLevels, Levels.parse(640, 513));
    try std.testing.expect(!try rotated(1));
    try std.testing.expect(try rotated(8));
    try std.testing.expectError(error.UnsupportedCamera, rotated(6));
}
