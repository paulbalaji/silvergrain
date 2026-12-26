//! Metadata checks for the measured full-size R6 Mark III lossless CR3 layout.
//! The container parser checks the 14-bit RGGB CMP1 and CDI1 crop boxes.
const std = @import("std");
const cr3 = @import("r6_container.zig");

// Canon records the same body, quality and RF lens identifiers in the
// original CR3 and in MakerNotes preserved by the lossless DNG conversion.
pub const model_id = 0x80000518;
pub const raw_quality = 4;
pub const lenses = [_]struct { name: [:0]const u8, mm: u16, id: u16 }{
    .{ .name = "RF20mm F1.4 L VCM", .mm = 20, .id = 327 },
    .{ .name = "RF45mm F1.2 STM", .mm = 45, .id = 330 },
    .{ .name = "RF50mm F1.4 L VCM", .mm = 50, .id = 325 },
};

// The two recorded sensor ranges agree with the lossless Lightroom
// conversions. Check both ISO tags and all levels before selecting one.
pub const Sensitivity = enum(u16) {
    iso100 = 100,
    iso640 = 640,

    pub fn parse(iso: u16) !Sensitivity {
        return std.enums.fromInt(Sensitivity, iso) orelse error.UnsupportedCamera;
    }

    pub fn black(self: Sensitivity) u16 {
        return if (self == .iso100) 512 else 2048;
    }

    pub fn white(self: Sensitivity) u16 {
        return if (self == .iso100) 13995 else 14351;
    }

    pub fn baseline(self: Sensitivity) f64 {
        return if (self == .iso100) 0.26 else 0.28;
    }
};

pub const Identity = struct {
    sensitivity: Sensitivity,
    focal: u16,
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

fn lensModel(exif: []const u8, maker: []const u8, lens: []const u8) !u16 {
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
            std.mem.eql(u8, try cr3.field(exif, 42036, 2, name.len + 1), name ++ "\x00")) return mm;
    }
    return error.UnsupportedLens;
}

// ColorData version 66. The four optical black levels precede normal
// white and specular white. The latter defines the measured sensor span.
fn asShot(color: []const u8, sensitivity: Sensitivity) ![3]f64 {
    if (color.len != 3778 * 2 or short(color, 0) != 66) return error.UnsupportedColorData;
    for (656..660) |i| if (short(color, i) != sensitivity.black()) return error.UnsupportedLevels;
    if (short(color, 661) != sensitivity.white()) return error.UnsupportedLevels;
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
    const sensitivity = try Sensitivity.parse(try scalar(exif, 34855));
    const model = "Canon EOS R6 Mark III\x00";
    if (!std.mem.eql(u8, try cr3.field(root, 271, 2, 6), "Canon\x00") or
        !std.mem.eql(u8, try cr3.field(root, 272, 2, model.len), model) or
        try long(maker, 0x10) != model_id or try scalar(root, 274) != 1 or
        try long(exif, 34866) != @backingInt(sensitivity)) return error.UnsupportedCamera;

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
    const focal = try lensModel(exif, maker, boxes.lens);
    if (sensitivity == .iso640 and focal == 50) return error.UnsupportedLens;
    return .{ .focal = focal, .neutral = try asShot(boxes.color, sensitivity), .sensitivity = sensitivity };
}

test "R6 version 66 retains As Shot integer gain precision and requires all four recorded black levels" {
    var bytes: [3778 * 2]u8 = @splat(0);
    bytes[0] = 66;
    for ([_]u16{ 1949, 1024, 1024, 1833 }, 105..) |value, i|
        std.mem.writeInt(u16, bytes[i * 2 ..][0..2], value, .little);
    for (656..660) |i| bytes[i * 2 + 1] = 2;
    std.mem.writeInt(u16, bytes[1322..1324], 13995, .little);
    try std.testing.expectEqual([3]f64{ 1024.0 / 1949.0, 1, 1024.0 / 1833.0 }, try asShot(&bytes, .iso100));
    try std.testing.expectError(error.UnsupportedColorData, asShot(bytes[0..1324], .iso100));
    for ([_]usize{ 656, 657, 658, 659, 661 }) |i| {
        bytes[i * 2] ^= 1;
        try std.testing.expectError(error.UnsupportedLevels, asShot(&bytes, .iso100));
        bytes[i * 2] ^= 1;
    }
    try std.testing.expectError(error.UnsupportedLevels, asShot(&bytes, .iso640));
    for (656..660) |i| bytes[i * 2 + 1] = 8;
    std.mem.writeInt(u16, bytes[1322..1324], 14351, .little);
    _ = try asShot(&bytes, .iso640);
    try std.testing.expectError(error.UnsupportedLevels, asShot(&bytes, .iso100));
}

test "R6 profile sensitivity excludes unmeasured indices" {
    try std.testing.expectEqual(Sensitivity.iso100, try Sensitivity.parse(100));
    try std.testing.expectEqual(Sensitivity.iso640, try Sensitivity.parse(640));
    for ([_]u16{ 0, 99, 101, 160, 200, 639, 641, 65535 }) |iso|
        try std.testing.expectError(error.UnsupportedCamera, Sensitivity.parse(iso));
}
