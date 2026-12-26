//! Camera-space correction for upright ZR controls.
const std = @import("std");
const dng = @import("dng_warp.zig");
const ratio = dng.zrRatio;
const frame = @import("zr_frame.zig");
const Lens = @import("zr_lens.zig").Lens;
const warp = @import("nikon_warp.zig");
const quantize = @import("warp_probe.zig").quantize;
const Camera = [3]u16;

pub const Metadata = struct {
    root: dng.Ifd,
    raw: dng.Ifd,
    records: dng.Ifd,
    lens: Lens,
    neutral: [3]f64,
    vignette: [5]f64,
};

pub fn parse(data: []const u8) !Metadata {
    return metadata(try dng.zrLayout(data));
}

// The desktop profile export is calibrated on upright lossless ISO 100 NEFs.
// Check the original, even if the catalogue still says ISO 100.
pub export fn sg_zr_profile_supported(bytes: [*]const u8, len: usize) bool {
    const input = parse(bytes[0..len]) catch return false;
    _ = losslessRecord(input) catch return false;
    return (dng.importIso(input.root) catch return false) == 100;
}

test "ZR profile export rejects missing camera metadata" {
    try std.testing.expect(!sg_zr_profile_supported("", 0));
}

fn metadata(layout: dng.ZrLayout) !Metadata {
    const records = layout.records;
    // NEFInfo offsets are relative to the inner TIFF. The records used
    // by this decoder must follow its directory and next-IFD pointer.
    const first = 14 + 12 * records.rows.len;
    for (records.rows) |*row| switch (dng.short(row, .little)) {
        5...11, 13, 14 => if (dng.word(row[8..], .little) < first) return error.InvalidOffset,
        else => {},
    };

    const black = try records.read(10, 7, 14);
    if (!std.mem.startsWith(u8, black, "0100")) return error.UnsupportedNef;
    for (0..4) |i| if (dng.short(black[4 + 2 * i ..], .little) != 1008) return error.UnsupportedNef;

    // R, B, G, G gains. Both green sites have unit gain on this layout.
    const gains = try records.read(9, 7, 36);
    const red = try ratio(gains, 0);
    const blue = try ratio(gains, 8);
    if (red < 1 or blue < 1 or try ratio(gains, 16) != 1 or try ratio(gains, 24) != 1)
        return error.UnsupportedNef;

    // Active VignetteInfo stores descending powers r^8 through r^0.
    const v = try records.read(6, 7, 116);
    if (!std.mem.startsWith(u8, v, "0100\x01\x01") or v[16] != 8 or
        try ratio(v, 8) != 88474.0 / 4096.0 or try ratio(v, 84) != 1)
        return error.UnsupportedNef;
    for ([_]usize{ 28, 44, 60, 76 }) |offset| if (try ratio(v, offset) != 0) return error.UnsupportedNef;
    const strength = try ratio(v, 96);
    if (strength <= 0 or strength > 1) return error.UnsupportedNef;

    return .{
        .root = layout.root,
        .raw = layout.raw,
        .records = records,
        .lens = layout.lens,
        .neutral = .{ 1 / red, 1, 1 / blue },
        .vignette = .{ try ratio(v, 68), try ratio(v, 52), try ratio(v, 36), try ratio(v, 20), strength },
    };
}

// The six matching conversions use white 15892. NEF shading already
// returns integral camera codes. Round again only after scaling white.
fn scaleWhite(code: f64) u16 {
    const scale = (16383.0 - 1008.0) / (15892.0 - 1008.0);
    return quantize(@min(65535, code * scale));
}

// High Efficiency NEFs share the strip and TIFF compression tag but have
// no F0 record. Check the format without judging the compressed data.
fn losslessRecord(input: Metadata) ![]const u8 {
    if (dng.word(try input.raw.read(278, 4, 1), .little) != frame.height or
        !try input.raw.matches(284, &.{1})) return error.UnsupportedNef;
    const record = try input.records.read(14, 7, 52);
    if (!std.mem.startsWith(u8, record, "0100") or !frame.supported(record[4..50])) return error.UnsupportedNef;
    return record[4..50];
}

test "ZR preflight accepts only the lossless strip and compression record" {
    const cases = [_]struct { rows: u32, planar: u32, tag: u16, record: []const u8, supported: bool }{
        .{ .rows = 4040, .planar = 1, .tag = 14, .record = "0100F0", .supported = true },
        .{ .rows = 4039, .planar = 1, .tag = 14, .record = "0100F0", .supported = false },
        .{ .rows = 4040, .planar = 2, .tag = 14, .record = "0100F0", .supported = false },
        .{ .rows = 4040, .planar = 1, .tag = 15, .record = "0100F0", .supported = false }, // High Efficiency
        .{ .rows = 4040, .planar = 1, .tag = 14, .record = "0100D0", .supported = false },
        .{ .rows = 4040, .planar = 1, .tag = 14, .record = "0200F0", .supported = false },
    };
    for (cases) |case| {
        var data: [102]u8 = @splat(0);
        data[8] = 2;
        dng.field(&data, 10, .little, 278, 4, 1, case.rows);
        dng.field(&data, 22, .little, 284, 3, 1, case.planar);
        data[34] = 1;
        dng.field(&data, 36, .little, case.tag, 7, 52, 50);
        @memcpy(data[50..56], case.record);
        @memcpy(data[56..66], "\x00\x08\x00\x08\x00\x08\x00\x08\x22\x00");
        var input: Metadata = undefined;
        input.raw = try dng.Ifd.init(&data, .little, 8);
        input.records = try dng.Ifd.init(&data, .little, 34);
        try std.testing.expectEqual(case.supported, if (losslessRecord(input)) |_| true else |_| false);
    }
}

pub fn cameraFrame(allocator: std.mem.Allocator, input: Metadata, directions: frame.DirectionMode) ![]Camera {
    const raw = input.raw;
    const compression = try losslessRecord(input);
    const offset = dng.word(try raw.read(273, 4, 1), .little);
    const size = dng.word(try raw.read(279, 4, 1), .little);
    const payload = try dng.region(raw.data, offset, size);
    const full = try frame.cameraFrame(allocator, payload, compression, input.neutral, directions);
    defer allocator.free(full);
    return corrected(allocator, full, input.lens, input.vignette, .lossless);
}

pub fn heCameraFrame(allocator: std.mem.Allocator, raw: []const u16, neutral: [3]f64, lens: Lens, vignette: [5]f64) ![]Camera {
    const full = try frame.fromMosaic(allocator, raw, neutral, .local);
    defer allocator.free(full);
    return corrected(allocator, full, lens, vignette, .he_star);
}

fn corrected(allocator: std.mem.Allocator, camera: []const Camera, lens: Lens, vignette: [5]f64, compression: warp.Compression) ![]Camera {
    if (camera.len != frame.width * frame.height) return error.InvalidDimensions;
    const left, const top, const width, const height = frame.crop;
    const crop = try allocator.alloc(Camera, width * height);
    errdefer allocator.free(crop);
    const rows = 128;
    const temp = try allocator.alloc([3]f32, rows * width);
    defer allocator.free(temp);
    var y: usize = 0;
    while (y < height) : (y += rows) {
        const n = @min(rows, height - y);
        if (warp.warpRows(camera.ptr, frame.width, frame.height, left, top, temp.ptr, y, n, &lens, &vignette, compression) != 0)
            return error.InvalidLensCorrection;
        for (crop[y * width ..][0 .. n * width], temp[0 .. n * width]) |*pixel, value| {
            inline for (0..3) |c| pixel[c] = scaleWhite(value[c]);
        }
    }
    return crop;
}

test "ZR white scaling rounds half to even and saturates after shading" {
    try std.testing.expectEqual(7688, scaleWhite(7442));
    try std.testing.expectEqual(23062, scaleWhite(22326));
    try std.testing.expectEqual(15375, scaleWhite(14884));
    try std.testing.expectEqual(65535, scaleWhite(65535));
}

test "ZR controls require matched levels, gains and active even-power shading" {
    var info: [216]u8 = @splat(0);
    info[8] = 3;
    dng.field(&info, 10, .little, 6, 7, 116, 50);
    dng.field(&info, 22, .little, 9, 7, 36, 166);
    dng.field(&info, 34, .little, 10, 7, 14, 202);
    const v = info[50..166];
    @memcpy(v[0..6], "0100\x01\x01");
    dng.zrPair(v, 8, 88474, 4096);
    v[16] = 8;
    for ([_]i32{ 4, 0, -3, 0, 2, 0, 1, 0, 16 }, 0..) |n, i| dng.zrPair(v, 20 + 8 * i, n, 16);
    dng.zrPair(v, 96, 3, 8);
    @memcpy(info[202..206], "0100");
    for ([_]i32{ 10, 8, 5, 5 }, 0..) |gain, i| {
        dng.zrPair(&info, 166 + 8 * i, gain, 5);
        std.mem.writeInt(u16, info[206 + 2 * i ..][0..2], 1008, .little);
    }

    const records = try dng.Ifd.init(&info, .little, 8);
    const layout = dng.ZrLayout{ .root = records, .raw = records, .records = records, .lens = std.mem.zeroes(Lens) };
    const input = try metadata(layout);
    try std.testing.expectEqual([3]f64{ 0.5, 1, 0.625 }, input.neutral);
    try std.testing.expectEqual([5]f64{ 1.0 / 16.0, 2.0 / 16.0, -3.0 / 16.0, 4.0 / 16.0, 3.0 / 8.0 }, input.vignette);
    try std.testing.expectError(error.InvalidDimensions, corrected(std.testing.allocator, &.{}, input.lens, input.vignette, .lossless));

    // Disabled shading, unsupported order, odd powers, normalisation and
    // mismatched green or black levels must all reject the capture.
    for ([_]usize{ 54, 66, 78, 94, 110, 126, 134, 190, 212 }) |offset| {
        info[offset] ^= 1;
        try std.testing.expectError(error.UnsupportedNef, metadata(layout));
        info[offset] ^= 1;
    }
    dng.zrPair(v, 96, 9, 8);
    try std.testing.expectError(error.UnsupportedNef, metadata(layout));
    dng.zrPair(v, 96, 1, 0);
    try std.testing.expectError(error.InvalidWarp, metadata(layout));
    info[18] = 49;
    try std.testing.expectError(error.InvalidOffset, metadata(layout));
}
