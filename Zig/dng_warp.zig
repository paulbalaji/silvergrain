// Detect mandatory DNG or NEF geometry without decoding pixels. Only visit IFD0
// and its direct SubIFDs, never follow arbitrary directory chains.
const std = @import("std");
const zr_lens = @import("zr_lens.zig");
const dcp = @import("dcp.zig");
const Endian = std.lang.Endian;

pub fn word(bytes: []const u8, order: Endian) u32 {
    return std.mem.readInt(u32, bytes[0..4], order);
}

pub fn short(bytes: []const u8, order: Endian) u16 {
    return std.mem.readInt(u16, bytes[0..2], order);
}

pub fn region(data: []const u8, offset: usize, size: usize) ![]const u8 {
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

// The renderer accepts a narrower range of layouts than the preset conflict check.
pub const Ifd = struct {
    data: []const u8,
    order: Endian,
    rows: []const [12]u8,

    pub fn init(data: []const u8, order: Endian, offset: usize) !Ifd {
        const rows = try entries(data, order, offset);
        var previous: u16 = 0;
        for (rows) |*row| {
            const tag = short(row, order);
            if (tag <= previous) return error.InvalidDirectory;
            previous = tag;
        }
        return .{ .data = data, .order = order, .rows = rows };
    }

    fn find(self: Ifd, tag: u16) ?*const [12]u8 {
        for (self.rows) |*row| {
            if (short(row, self.order) == tag) return row;
        }
        return null;
    }

    pub fn read(self: Ifd, tag: u16, comptime kind: u16, comptime count: u32) ![]const u8 {
        const row = self.find(tag) orelse return error.MissingTag;
        if (short(row[2..], self.order) != kind or word(row[4..], self.order) != count)
            return error.InvalidDirectory;
        const size = count * @as(usize, switch (kind) {
            1, 2, 7 => 1,
            3, 8 => 2,
            4, 11 => 4,
            5, 10 => 8,
            else => unreachable,
        });
        return if (size <= 4) row[8..][0..size] else region(self.data, word(row[8..], self.order), size);
    }

    pub fn matches(self: Ifd, tag: u16, comptime expected: []const u16) !bool {
        const bytes = try self.read(tag, 3, expected.len);
        for (expected, 0..) |value, i| if (short(bytes[i * 2 ..], self.order) != value) return false;
        return true;
    }

    pub fn unit(self: Ifd, tag: u16, comptime expected: []const u32) !bool {
        if (self.find(tag) == null) return true;
        const bytes = try self.read(tag, 5, expected.len);
        for (expected, 0..) |value, i| {
            const den = word(bytes[i * 8 + 4 ..], self.order);
            if (den == 0 or word(bytes[i * 8 ..], self.order) != value * den) return false;
        }
        return true;
    }
};

const Q3 = struct { root: Ifd, raw: Ifd, orientation: u16 };

fn q3Layout(data: []const u8) !Q3 {
    const order = try byteOrder(data);
    const main = try Ifd.init(data, order, word(data[4..], order));
    const version = try main.read(50706, 1, 4);
    const orientation = short(try main.read(274, 3, 1), order);
    if (version[0] != 1 or version[1] < 3 or (orientation != 1 and orientation != 8) or
        !std.mem.eql(u8, try main.read(272, 2, 9), "LEICA Q3\x00") or
        !std.mem.eql(u8, try main.read(50708, 2, 9), "LEICA Q3\x00") or
        word(try main.read(254, 4, 1), order) != 1) return error.UnsupportedDng;

    // Accept only the verified 60 MP Bayer layout. Do not apply this to
    // linear DNGs, digital zoom crops or other Q3 resolution modes.
    const children = try main.read(330, 4, 3);
    const raw = try Ifd.init(data, order, word(children, order));
    for (1..3) |i| {
        const extra = try Ifd.init(data, order, word(children[i * 4 ..], order));
        if (word(try extra.read(254, 4, 1), order) != 1) return error.UnsupportedDng;
    }
    if (word(try raw.read(254, 4, 1), order) != 0 or
        word(try raw.read(256, 4, 1), order) != 9536 or word(try raw.read(257, 4, 1), order) != 6344 or
        !try raw.matches(262, &.{32803}) or !try raw.matches(277, &.{1}) or
        !try raw.matches(33421, &.{ 2, 2 }) or !std.mem.eql(u8, try raw.read(33422, 1, 4), "\x00\x01\x01\x02") or
        !try raw.matches(50829, &.{ 0, 0, 6344, 9536 }) or !try raw.matches(50719, &.{ 4, 4 }) or
        !try raw.matches(50720, &.{ 9520, 6336 }) or !try raw.unit(50718, &.{ 1, 1 }) or
        !try raw.unit(50780, &.{1}) or !try raw.unit(51125, &.{ 0, 0, 1, 1 }) or
        raw.find(274) != null or raw.find(50710) != null or raw.find(51009) != null) return error.UnsupportedDng;
    if (raw.find(51008) != null) {
        const first = try raw.read(51008, 7, 28);
        // The only companion opcode observed is FixBadPixelsConstant.
        if (word(first, .big) != 1 or word(first[4..], .big) != 4 or word(first[8..], .big) != 0x01030000 or
            word(first[12..], .big) != 0 or word(first[16..], .big) != 8)
            return error.UnsupportedDng;
    }
    return .{ .root = main, .raw = raw, .orientation = orientation };
}

// Original sensor order, before defect correction, black subtraction or crop.
pub fn q3Strip(data: []const u8) ![]const u8 {
    const raw = (try q3Layout(data)).raw;
    if (!try raw.matches(258, &.{14}) or !try raw.matches(259, &.{7}) or
        word(try raw.read(278, 4, 1), raw.order) != 6344 or
        raw.find(324) != null or raw.find(325) != null or
        raw.find(50974) != null or raw.find(50975) != null or raw.find(52547) != null or
        (raw.find(50711) != null and !try raw.matches(50711, &.{1}))) return error.UnsupportedDng;
    const offset = word(try raw.read(273, 4, 1), raw.order);
    const count = word(try raw.read(279, 4, 1), raw.order);
    return region(data, offset, count);
}

// Import requires ISO for noise reduction. Controlled Q3 SDR uses it for
// interpolation when available. The calibrated replay neutral ignores it.
pub fn q3ImportIso(data: []const u8) !u16 {
    return importIso((try q3Layout(data)).root);
}

pub export fn sg_q3_profile_supported(bytes: [*]const u8, len: usize) bool {
    const data = bytes[0..len];
    const iso = q3ImportIso(data) catch return false;
    _ = q3Geometry(data) catch return false;
    _ = q3Calibration(data) catch return false;
    // A strip outside the file is damage, not another layout.
    _ = q3Strip(data) catch |err| if (err != error.InvalidOffset) return false;
    return iso >= 100 and iso <= 500;
}

pub fn importIso(root: Ifd) !u16 {
    const offset = word(try root.read(34665, 4, 1), root.order);
    const exif = try Ifd.init(root.data, root.order, offset);
    const iso = short(try exif.read(34855, 3, 1), root.order);
    if (iso == 0 or iso == 65535) return error.UnsupportedDng;
    return iso;
}

pub const Q3Calibration = struct {
    profile: dcp.Profile,
    neutral: [3]f64,
};

fn q3Matrix(root: Ifd, tag: u16) ![9]f64 {
    const bytes = try root.read(tag, 10, 9);
    var matrix: [9]f64 = undefined;
    for (&matrix, 0..) |*value, i| {
        const num: i32 = @bitCast(word(bytes[8 * i ..], root.order));
        const den: i32 = @bitCast(word(bytes[8 * i + 4 ..], root.order));
        if (den <= 0) return error.UnsupportedDng;
        value.* = @as(f64, @floatFromInt(num)) / @as(f64, @floatFromInt(den));
        if (@abs(value.*) > 4 or (i % 4 == 0 and value.* <= 0)) return error.UnsupportedDng;
    }
    return matrix;
}

// Offline probe only. Accept the observed rectangular RGGB levels and
// unadjusted two-illuminant calibration independently of warp eligibility.
pub fn q3Calibration(data: []const u8) !Q3Calibration {
    const layout = try q3Layout(data);
    const raw = layout.raw;
    const root = layout.root;
    const order = raw.order;
    if (!try raw.matches(50711, &.{1}) or !try raw.matches(50713, &.{ 2, 2 }) or
        !try raw.matches(50714, &.{ 512, 512, 512, 512 }) or
        word(try raw.read(50717, 4, 1), order) != 16383 or
        (raw.find(50733) != null and word(try raw.read(50733, 4, 1), order) != 0)) return error.UnsupportedDng;
    // No linearisation table or horizontal/vertical black deltas.
    for ([_]u16{ 50712, 50715, 50716 }) |tag| if (raw.find(tag) != null) return error.UnsupportedDng;
    const op = try raw.read(51008, 7, 28);
    if (word(op[20..], .big) != 0 or word(op[24..], .big) != 0) return error.UnsupportedDng;

    // The probe uses only the embedded ColorMatrix pair. Decline other
    // calibration, white balance, profile tables and baseline adjustments.
    for (root.rows) |*row| switch (short(row, order)) {
        50723...50727, 50729, 50739, 50831...50834, 50879 => return error.UnsupportedDng,
        50933, 50934, 50937...50940, 50964, 50965, 50981, 50982, 51109, 51110 => return error.UnsupportedDng,
        52525, 52529...52534, 52537, 52538, 52543, 52544 => return error.UnsupportedDng,
        else => {},
    };
    const light1 = short(try root.read(50778, 3, 1), order);
    const light2 = short(try root.read(50779, 3, 1), order);
    const baseline = try root.read(50730, 10, 1);
    if (word(baseline, order) != 0 or @as(i32, @bitCast(word(baseline[4..], order))) <= 0 or
        !try root.unit(50731, &.{1}) or !try root.unit(50732, &.{1}) or !try root.unit(50734, &.{1}) or
        light1 != 17 or light2 != 21) return error.UnsupportedDng;

    const bytes = try root.read(50728, 5, 3);
    var neutral: [3]f64 = undefined;
    for (&neutral, 0..) |*value, i| {
        const num = word(bytes[8 * i ..], order);
        const den = word(bytes[8 * i + 4 ..], order);
        if (num == 0 or num > den) return error.UnsupportedDng;
        value.* = @as(f64, @floatFromInt(num)) / @as(f64, @floatFromInt(den));
        if (value.* < 0.001) return error.UnsupportedDng;
    }
    if (neutral[1] != 1) return error.UnsupportedDng;
    return .{
        .profile = .{
            .matrix1 = try q3Matrix(root, 50721),
            .matrix2 = try q3Matrix(root, 50722),
            .illuminant1 = light1,
            .illuminant2 = light2,
        },
        .neutral = neutral,
    };
}

// WarpRectilinear uses indices inside the larger, unrotated active area.
// Apple decodes the default crop in upright orientation.
fn q3Geometry(data: []const u8) ![17]f64 {
    const layout = try q3Layout(data);
    const raw = layout.raw;
    const orientation = layout.orientation;
    const list = try raw.read(51022, 7, 184);
    if (!try required(list, 3) or word(list, .big) != 1 or
        word(list[12..], .big) != 0) return error.InvalidWarp;
    var result: [17]f64 = undefined;
    const params = list[24..];
    for (0..3) |i| {
        const k = result[5 + i * 4 ..][0..4];
        for (0..6) |j| {
            const value: f64 = @bitCast(std.mem.readInt(u64, params[(i * 6 + j) * 8 ..][0..8], .big));
            if (j < 4) k[j] = value else if (value != 0) return error.InvalidWarp;
        }
        // Conservative bounds for an inward, non-folding map on [0,1].
        // The kernel ROI assumes a decreasing scale between 0.88 and 1.
        if (k[0] > 1 or k[1] > 0 or 2 * k[2] + 3 * @max(0, k[3]) > 0 or
            k[0] + k[1] + k[2] + k[3] < 0.88 or
            k[0] + 3 * k[1] + 5 * k[2] + 7 * @min(0, k[3]) <= 0) return error.InvalidWarp;
    }
    for (0..2) |axis| {
        const center: f64 = @bitCast(std.mem.readInt(u64, params[144 + axis * 8 ..][0..8], .big));
        if (center != 0.5) return error.InvalidCenter;
    }
    const cx = 9536 / 2 - 4;
    const cy = 6344 / 2 - 4;
    result[0..4].* = if (orientation == 1) .{ 9520, 6336, cx, cy } else .{ 6336, 9520, cy, 9520 - 1 - cx };
    result[4] = std.math.hypot(@as(f64, 9536 / 2), @as(f64, 6344 / 2));
    return result;
}

pub export fn sg_q3_geometry(bytes: [*]const u8, len: usize, values: *[17]f64) bool {
    values.* = q3Geometry(bytes[0..len]) catch return false;
    return true;
}

// Nikon ZR lossless, upright full frame. A required correction alone does
// not imply that the metadata or the decoder crop match this lens model.
pub fn zrRatio(bytes: []const u8, offset: usize) !f64 {
    const num = std.mem.readInt(i32, bytes[offset..][0..4], .little);
    const den = std.mem.readInt(i32, bytes[offset + 4 ..][0..4], .little);
    if (den <= 0) return error.InvalidWarp;
    return @as(f64, @floatFromInt(num)) / @as(f64, @floatFromInt(den));
}

pub const ZrLayout = struct { root: Ifd, raw: Ifd, records: Ifd, lens: zr_lens.Lens };

pub fn zrLayout(data: []const u8) !ZrLayout {
    if (try byteOrder(data) != .little) return error.UnsupportedNef;
    const main = try Ifd.init(data, .little, word(data[4..], .little));
    if (main.find(50706) != null or !try main.matches(274, &.{1}) or
        !std.mem.eql(u8, try main.read(272, 2, 9), "NIKON ZR\x00") or
        word(try main.read(254, 4, 1), .little) != 1) return error.UnsupportedNef;
    const children = try main.read(330, 4, 6);
    const raw = try Ifd.init(data, .little, word(children[4..], .little));
    for (0..6) |i| {
        if (i == 1) continue;
        const preview = try Ifd.init(data, .little, word(children[4 * i ..], .little));
        if (word(try preview.read(254, 4, 1), .little) != 1) return error.UnsupportedNef;
    }
    if (word(try raw.read(254, 4, 1), .little) != 0 or
        word(try raw.read(256, 4, 1), .little) != 6064 or word(try raw.read(257, 4, 1), .little) != 4040 or
        !try raw.matches(258, &.{14}) or !try raw.matches(259, &.{34713}) or
        !try raw.matches(262, &.{32803}) or !try raw.matches(277, &.{1}) or raw.find(274) != null or
        !try raw.matches(33421, &.{ 2, 2 }) or !std.mem.eql(u8, try raw.read(33422, 1, 4), "\x00\x01\x01\x02"))
        return error.UnsupportedNef;

    const info = try raw.read(0xc7d5, 7, 976);
    if (!std.mem.startsWith(u8, info, "Nikon\x00\x01\x03\x00\x00II*\x00\x08\x00\x00\x00")) return error.UnsupportedNef;
    const records = try Ifd.init(info[10..], .little, 8);
    const d = try records.read(5, 7, 84);
    const ca = try records.read(7, 7, 104);
    const shift = try records.read(8, 7, 24);
    const crop = try records.read(11, 7, 14);
    const compression = try records.read(13, 7, 8);
    if (!std.mem.startsWith(u8, d, "0100\x03\x01") or !std.mem.startsWith(u8, ca, "0100\x01\x02") or
        !std.mem.startsWith(u8, shift, "0100") or !std.mem.startsWith(u8, compression, "0100\x03\x00") or
        !std.mem.startsWith(u8, crop, "0100") or short(crop[4..], .little) != 8 or short(crop[6..], .little) != 4 or
        short(crop[8..], .little) != 6048 or short(crop[10..], .little) != 4032 or
        d[16] != 4 or ca[16] != 3 or ca[52] != 3 or
        try zrRatio(d, 8) != 88474.0 / 4096.0 or try zrRatio(ca, 8) != 88474.0 / 4096.0 or
        try zrRatio(d, 44) != 0 or try zrRatio(d, 52) != 0 or try zrRatio(ca, 36) != 0 or try zrRatio(ca, 72) != 0)
        return error.UnsupportedNef;

    const scale = try zrRatio(d, 64);
    if (scale <= -1) return error.InvalidWarp;
    const lens = zr_lens.Lens{
        .shift = .{ try zrRatio(shift, 4), try zrRatio(shift, 12) },
        .radial = .{ 1 / (1 + scale), try zrRatio(d, 36), try zrRatio(d, 28), try zrRatio(d, 20) },
        .red = .{ try zrRatio(ca, 44), try zrRatio(ca, 28), try zrRatio(ca, 20) },
        .blue = .{ try zrRatio(ca, 80), try zrRatio(ca, 64), try zrRatio(ca, 56) },
    };
    return .{ .root = main, .raw = raw, .records = records, .lens = lens };
}

fn zrRectilinear(lens: zr_lens.Lens) ![17]f64 {
    if (@abs(lens.shift[0]) > 64 or @abs(lens.shift[1]) > 64 or
        lens.radial[0] < 1 or lens.radial[0] > 1.1 or lens.radial[1] >= 0 or lens.radial[2] < 0)
        return error.InvalidWarp;
    for ([_][3]f64{ lens.red, lens.blue }) |terms| {
        // For 0 <= r <= 1, r^3 <= r^2. The correction is a convex
        // combination of these three sums even when terms cancel.
        const partial = terms[0] + terms[1];
        if (@max(@abs(terms[0]), @abs(partial), @abs(partial + terms[2])) > 0.0012)
            return error.InvalidWarp;
    }

    const map = zr_lens.project(lens, 6064, 4040, 6048, 4032);
    const cx = map.cx - 8;
    const cy = map.cy - 4;
    // The short edge is always nearer than either long-axis boundary.
    // Allow for pixel centres and the last complete preview row.
    const edge = (@min(cy, 4032 - cy) - 2) / map.radius;
    var values: [17]f64 = undefined;
    values[0..5].* = .{ 6048, 4032, cx, cy, map.radius };
    for (map.planes, 0..) |p, i| {
        // Bound the actual projected scale and radial derivative over
        // squared radius [0,1]. Limit edge extension to about one pixel.
        if (p[1] + 2 * @max(0, p[2]) + 3 * @max(0, p[3]) > 0 or
            p[0] > 1.1 or zr_lens.scale(p, 1) < 0.89 or
            p[0] + 3 * p[1] + 5 * @min(0, p[2]) + 7 * @min(0, p[3]) <= 0 or
            zr_lens.scale(p, edge * edge) > 1.0005) return error.InvalidWarp;
        values[5 + 4 * i ..][0..4].* = p;
    }
    return values;
}

pub export fn sg_zr_rectilinear(bytes: [*]const u8, len: usize, values: *[17]f64) bool {
    const layout = zrLayout(bytes[0..len]) catch return false;
    values.* = zrRectilinear(layout.lens) catch return false;
    return true;
}

pub fn zrPair(data: []u8, offset: usize, num: i32, den: u32) void {
    put(data, offset, @bitCast(num), .little);
    put(data, offset + 4, den, .little);
}

pub fn zrFixture() [248 + 976]u8 {
    var data: [248 + 976]u8 = @splat(0);
    @memcpy(data[0..4], "II*\x00");
    put(&data, 4, 8, .little);
    data[8] = 4;
    field(&data, 10, .little, 254, 4, 1, 1);
    field(&data, 22, .little, 272, 2, 9, 64);
    field(&data, 34, .little, 274, 3, 1, 1);
    field(&data, 46, .little, 330, 4, 6, 76);
    @memcpy(data[64..73], "NIKON ZR\x00");
    for (0..6) |i| put(&data, 76 + 4 * i, if (i == 1) 120 else 100, .little);
    data[100] = 1;
    field(&data, 102, .little, 254, 4, 1, 1);
    data[120] = 10;
    field(&data, 122, .little, 254, 4, 1, 0);
    field(&data, 134, .little, 256, 4, 1, 6064);
    field(&data, 146, .little, 257, 4, 1, 4040);
    field(&data, 158, .little, 258, 3, 1, 14);
    field(&data, 170, .little, 259, 3, 1, 34713);
    field(&data, 182, .little, 262, 3, 1, 32803);
    field(&data, 194, .little, 277, 3, 1, 1);
    field(&data, 206, .little, 33421, 3, 2, 0x00020002);
    field(&data, 218, .little, 33422, 1, 4, 0x02010100);
    field(&data, 230, .little, 0xc7d5, 7, 976, 248);
    @memcpy(data[248..262], "Nikon\x00\x01\x03\x00\x00II*\x00");
    const info = data[258..];
    put(info, 4, 8, .little);
    info[8] = 5;
    field(info, 10, .little, 5, 7, 84, 80);
    field(info, 22, .little, 7, 7, 104, 164);
    field(info, 34, .little, 8, 7, 24, 268);
    field(info, 46, .little, 11, 7, 14, 292);
    field(info, 58, .little, 13, 7, 8, 306);
    @memcpy(info[80..86], "0100\x03\x01");
    @memcpy(info[164..170], "0100\x01\x02");
    @memcpy(info[268..272], "0100");
    @memcpy(info[292..296], "0100");
    @memcpy(info[306..312], "0100\x03\x00");
    put(info, 296, 0x00040008, .little);
    put(info, 300, 4032 * 65536 + 6048, .little);
    info[96] = 4;
    info[180] = 3;
    info[216] = 3;
    zrPair(info, 88, 88474, 4096);
    zrPair(info, 172, 88474, 4096);
    zrPair(info, 272, -1, 2);
    zrPair(info, 280, 1, 4);
    for ([_]i32{ -1, 6, -12, 0, 0 }, 0..) |n, i| zrPair(info, 100 + 8 * i, n, 64);
    zrPair(info, 144, -1, 32);
    for ([_]i32{ 1, 2, 0, 3, 4, 5, 0, 6 }, 0..) |n, i| zrPair(info, 184 + 8 * i + (i / 4) * 4, n, 65536);
    return data;
}

test "ZR geometry requires upright lossless capture and bounded per-channel map" {
    var data = zrFixture();
    const info = data[258..];
    var result: [17]f64 = undefined;
    try std.testing.expect(sg_zr_rectilinear(&data, data.len, &result));
    try std.testing.expectEqual([2]f64{ 6048, 4032 }, result[0..2].*);
    try std.testing.expectApproxEqAbs(3023.499917532575, result[2], 1e-10);
    try std.testing.expectApproxEqAbs(2016.250061896509, result[3], 1e-10);
    try std.testing.expectApproxEqAbs(1.03125857275280, result[5], 1e-12);
    try std.testing.expectApproxEqAbs(1.03121153983034, result[9], 1e-12);
    try std.testing.expectApproxEqAbs(1.03130516443355, result[13], 1e-12);
    // Larger shifts occur in lossless frames. Reject both infeasible
    // shifts and a single channel that would sample beyond the crop.
    zrPair(info, 272, 45, 1);
    try std.testing.expect(sg_zr_rectilinear(&data, data.len, &result));
    try std.testing.expectApproxEqAbs(3024 + 45.0 * 6064.0 / 6063.0, result[2], 1e-10);
    zrPair(info, 272, 65, 1);
    try std.testing.expect(!sg_zr_rectilinear(&data, data.len, &result));
    zrPair(info, 272, -1, 2);
    zrPair(info, 208, 1, 32);
    try std.testing.expect(!sg_zr_rectilinear(&data, data.len, &result));
    zrPair(info, 208, 3, 65536);
    const sentinel: [17]f64 = @splat(-99);
    result = sentinel;
    for (0..data.len) |len| try std.testing.expect(!sg_zr_rectilinear(&data, len, &result));
    // Orientation, model, subfile, mosaic, directory length, correction
    // flags, unbounded scale, zero denominator, CA order, shift and crop.
    for ([_]usize{
        42,        64,        110,       142,       166,       226,       234, 258 + 84, 258 + 100, 258 + 276, 258 + 144,
        258 + 168, 258 + 200, 258 + 216, 258 + 273, 258 + 296, 258 + 310,
    }) |offset| {
        data[offset] ^= 2;
        try std.testing.expect(!sg_zr_rectilinear(&data, data.len, &result));
        try std.testing.expectEqual(sentinel, result);
        data[offset] ^= 2;
    }
}

test "ZR bounds the composed mapping, allowing opposing colour coefficients" {
    var lens = zr_lens.Lens{
        .shift = .{ 11, 26 },
        .radial = .{ 1.053, -0.236, 0.123, -0.011 },
        .red = .{ 0.00045, -0.00055, 0.00023 },
        .blue = @splat(0),
    };
    _ = try zrRectilinear(lens);
    lens.shift[1] = 60;
    try std.testing.expectError(error.InvalidWarp, zrRectilinear(lens));
    lens.shift[1] = 0;
    lens.radial[1] = -0.13;
    try std.testing.expectError(error.InvalidWarp, zrRectilinear(lens));
    lens.radial[1] = -0.5;
    try std.testing.expectError(error.InvalidWarp, zrRectilinear(lens));
}

fn put(data: []u8, offset: usize, value: u32, order: Endian) void {
    std.mem.writeInt(u32, data[offset..][0..4], value, order);
}

pub fn field(data: []u8, offset: usize, order: Endian, tag: u16, kind: u16, count: u32, value: u32) void {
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

fn q3Fixture() [520]u8 {
    var b: [520]u8 = @splat(0);
    @memcpy(b[0..4], "II*\x00");
    put(&b, 4, 8, .little);
    b[8] = 6;
    field(&b, 10, .little, 254, 4, 1, 1);
    field(&b, 22, .little, 272, 2, 9, 92);
    field(&b, 34, .little, 274, 3, 1, 1);
    field(&b, 46, .little, 330, 4, 3, 298);
    field(&b, 58, .little, 50706, 1, 4, 0x401);
    field(&b, 70, .little, 50708, 2, 9, 92);
    put(&b, 298, 144, .little);
    put(&b, 302, 104, .little);
    put(&b, 306, 124, .little);
    @memcpy(b[92..101], "LEICA Q3\x00");
    for ([_]usize{ 104, 124 }) |i| {
        b[i] = 1;
        field(&b, i + 2, .little, 254, 4, 1, 1);
    }
    b[144] = 11;
    field(&b, 146, .little, 254, 4, 1, 0);
    field(&b, 158, .little, 256, 4, 1, 9536);
    field(&b, 170, .little, 257, 4, 1, 6344);
    field(&b, 182, .little, 262, 3, 1, 32803);
    field(&b, 194, .little, 277, 3, 1, 1);
    field(&b, 206, .little, 33421, 3, 2, (2 << 16) | 2);
    field(&b, 218, .little, 33422, 1, 4, 0x02010100);
    field(&b, 230, .little, 50719, 3, 2, (4 << 16) | 4);
    field(&b, 242, .little, 50720, 3, 2, (6336 << 16) | 9520);
    field(&b, 254, .little, 50829, 3, 4, 284);
    put(&b, 288, (9536 << 16) | 6344, .little);
    field(&b, 266, .little, 51022, 7, 184, 336);
    put(&b, 336, 1, .big);
    put(&b, 340, 1, .big);
    put(&b, 344, 0x01030000, .big);
    put(&b, 352, 164, .big);
    put(&b, 356, 3, .big);
    for ([_]f64{ -0.04, -0.05, -0.06 }, 0..) |v, i| {
        put(&b, 360 + i * 48, 0x3ff00000, .big);
        std.mem.writeInt(u64, b[368 + i * 48 ..][0..8], @bitCast(v), .big);
    }
    put(&b, 504, 0x3fe00000, .big);
    put(&b, 512, 0x3fe00000, .big);
    return b;
}

test "Q3 upright optical centre and per-channel radial mapping" {
    var b = q3Fixture();
    var geometry: [17]f64 = undefined;
    try std.testing.expect(sg_q3_geometry(&b, b.len, &geometry));
    try std.testing.expectEqualSlices(f64, &.{ 9520, 6336, 4764, 3168 }, geometry[0..4]);
    try std.testing.expectApproxEqAbs(5726.72751229, geometry[4], 1e-7);
    b[42] = 8;
    try std.testing.expect(sg_q3_geometry(&b, b.len, &geometry));
    try std.testing.expectEqualSlices(f64, &.{ 6336, 9520, 3168, 4755 }, geometry[0..4]);
    try std.testing.expectEqualSlices(f64, &.{ 1, -0.04, 0, 0, 1, -0.05, 0, 0, 1, -0.06, 0, 0 }, geometry[5..]);
}

test "Q3 declines unsupported crops, orientations, opcodes and unbounded maps without output" {
    const original = q3Fixture();
    var out: [17]f64 = @splat(42);
    const before = out;
    for (0..original.len) |n| try std.testing.expect(!sg_q3_geometry(&original, n, &out));
    for ([_]usize{ 22, 30, 42, 50, 298, 92, 166, 190, 226, 238, 250, 288, 270, 339, 343, 351, 359, 392, 504 }) |offset| {
        var b = original;
        b[offset] ^= 2;
        try std.testing.expect(!sg_q3_geometry(&b, b.len, &out));
    }
    for ([_]f64{ 0.01, -0.121, std.math.inf(f64), std.math.nan(f64) }) |v| {
        var b = original;
        std.mem.writeInt(u64, b[368..376], @bitCast(v), .big);
        try std.testing.expect(!sg_q3_geometry(&b, b.len, &out));
    }
    try std.testing.expectEqualSlices(f64, &before, &out);
}

test "Q3 probe reads one bounded 14-bit strip without changing warp eligibility" {
    var b: [724]u8 = @splat(0);
    b[0..520].* = q3Fixture();
    try std.testing.expectError(error.MissingTag, q3Strip(&b));
    // Move the raw IFD after the warp to make room for strip fields.
    put(&b, 298, 520, .little);
    b[520] = 16;
    @memcpy(b[522..558], b[146..182]);
    field(&b, 558, .little, 258, 3, 1, 14);
    field(&b, 570, .little, 259, 3, 1, 7);
    @memcpy(b[582..594], b[182..194]);
    field(&b, 594, .little, 273, 4, 1, 720);
    @memcpy(b[606..618], b[194..206]);
    field(&b, 618, .little, 278, 4, 1, 6344);
    field(&b, 630, .little, 279, 4, 1, 4);
    @memcpy(b[642..714], b[206..278]);
    @memcpy(b[720..], "\xff\xd8\xff\xd9");
    try std.testing.expectEqualSlices(u8, b[720..], try q3Strip(&b));
    try std.testing.expectError(error.InvalidOffset, q3Strip(b[0..723]));
    try std.testing.expectEqual(try q3Geometry(&q3Fixture()), try q3Geometry(&b));
    for ([_]usize{ 558, 570, 618 }) |row| {
        var other = b;
        other[row + 8] ^= 1;
        try std.testing.expectError(error.UnsupportedDng, q3Strip(&other));
    }
    // Substitute optional tags for the unused warp. Sensor order must be
    // rectangular and free from row, column or subtile reordering.
    for ([_]u16{ 50974, 50975, 52547 }) |tag| {
        var other = b;
        field(&other, 702, .little, tag, 4, 1, 2);
        try std.testing.expectError(error.UnsupportedDng, q3Strip(&other));
    }
    @memmove(b[678..714], b[666..702]);
    field(&b, 666, .little, 50711, 3, 1, 2);
    try std.testing.expectError(error.UnsupportedDng, q3Strip(&b));
    field(&b, 666, .little, 50711, 3, 1, 1);
    try std.testing.expectEqualSlices(u8, b[720..], try q3Strip(&b));
    field(&b, 630, .little, 279, 4, 2, 4);
    try std.testing.expectError(error.InvalidDirectory, q3Strip(&b));
}

pub fn q3CalibrationFixture() [1092]u8 {
    var b: [1092]u8 = @splat(0);
    b[0..520].* = q3Fixture();
    // Extend IFD0 and its first SubIFD after the existing fixture.
    put(&b, 4, 520, .little);
    b[520] = 12;
    @memcpy(b[522..594], b[10..82]);
    field(&b, 594, .little, 50721, 10, 9, 916);
    field(&b, 606, .little, 50722, 10, 9, 988);
    field(&b, 618, .little, 50728, 5, 3, 1060);
    field(&b, 630, .little, 50730, 10, 1, 1084);
    field(&b, 642, .little, 50778, 3, 1, 17);
    field(&b, 654, .little, 50779, 3, 1, 21);
    put(&b, 298, 680, .little);
    b[680] = 16;
    @memcpy(b[682..766], b[146..230]);
    field(&b, 766, .little, 50711, 3, 1, 1);
    field(&b, 778, .little, 50713, 3, 2, (2 << 16) | 2);
    field(&b, 790, .little, 50714, 3, 4, 880);
    field(&b, 802, .little, 50717, 4, 1, 16383);
    @memcpy(b[814..850], b[230..266]);
    field(&b, 850, .little, 51008, 7, 28, 888);
    @memcpy(b[862..874], b[266..278]);
    for ([_]usize{ 880, 884 }) |i| put(&b, i, (512 << 16) | 512, .little);
    put(&b, 888, 1, .big);
    put(&b, 892, 4, .big);
    put(&b, 896, 0x01030000, .big);
    put(&b, 904, 8, .big);
    for ([_]usize{ 916, 988 }) |base| {
        for (0..9) |i| {
            put(&b, base + 8 * i, if (i % 4 == 0) 4 else 0, .little);
            put(&b, base + 8 * i + 4, 4, .little);
        }
    }
    put(&b, 924, 0xffffffff, .little); // -1/4
    for ([_]u32{ 2, 4, 3 }, 0..) |n, i| {
        put(&b, 1060 + 8 * i, n, .little);
        put(&b, 1064 + 8 * i, 4, .little);
    }
    put(&b, 1088, 100, .little);
    return b;
}

test "Q3 desktop profiles require ISO 100 to 500 without restricting calibration" {
    var data: [1110]u8 = @splat(0);
    data[0..1092].* = q3CalibrationFixture();
    try std.testing.expectError(error.MissingTag, q3ImportIso(&data));
    try std.testing.expect(!sg_q3_profile_supported(&data, data.len));
    // Move the raw directory two bytes to leave room for IFD0's next pointer.
    @memmove(data[682..880], data[680..878]);
    put(&data, 298, 682, .little);
    data[680] = 0;
    data[520] = 13;
    @memmove(data[582..678], data[570..666]);
    field(&data, 570, .little, 34665, 4, 1, 1092);
    data[1092] = 1;
    // Append the raw directory with its strip fields. Export needs all of them.
    var file: [1376]u8 = @splat(0);
    file[0..1110].* = data;
    put(&file, 298, 1112, .little);
    file[1112] = 21;
    @memcpy(file[1114..1306], data[684..876]);
    for ([_][3]u32{ .{ 258, 3, 14 }, .{ 259, 3, 7 }, .{ 273, 4, 1366 }, .{ 278, 4, 6344 }, .{ 279, 4, 8 } }, 0..) |tag, i|
        field(&file, 1306 + 12 * i, .little, @intCast(tag[0]), @intCast(tag[1]), 1, tag[2]);
    const rows: *[21][12]u8 = @ptrCast(file[1114..1366]);
    std.mem.sort([12]u8, rows, {}, struct {
        fn before(_: void, x: [12]u8, y: [12]u8) bool {
            return short(&x, .little) < short(&y, .little);
        }
    }.before);
    for ([_]u16{ 99, 100, 250, 500, 501 }, [_]bool{ false, true, true, true, false }) |iso, supported| {
        field(&file, 1094, .little, 34855, 3, 1, iso);
        try std.testing.expectEqual(iso, try q3ImportIso(&file));
        try std.testing.expectEqual(supported, sg_q3_profile_supported(&file, file.len));
    }
    for ([_]u16{ 0, 65535 }) |bad| {
        field(&file, 1094, .little, 34855, 3, 1, bad);
        try std.testing.expectError(error.UnsupportedDng, q3ImportIso(&file));
        _ = try q3Calibration(&file);
    }
    field(&file, 1094, .little, 34855, 3, 1, 100);
    try std.testing.expect(sg_q3_profile_supported(&file, 1373)); // Truncated strip.
    for (rows) |*row| switch (short(row, .little)) {
        // Another bit depth, compression, strip layout or white level.
        258, 259, 278, 50717 => {
            row[8] ^= 1;
            defer row[8] ^= 1;
            try std.testing.expect(!sg_q3_profile_supported(&file, file.len));
        },
        else => {},
    };
    field(&file, 1094, .little, 34855, 3, 2, 100);
    try std.testing.expectError(error.InvalidDirectory, q3ImportIso(&file));
    field(&file, 1094, .little, 34855, 3, 1, 100);
    file[99] = '2'; // Wrong camera despite a supported ISO.
    try std.testing.expect(!sg_q3_profile_supported(&file, file.len));
}

test "Q3 calibration reads signed matrices and unsigned as-shot neutral" {
    const b = q3CalibrationFixture();
    const result = try q3Calibration(&b);
    try std.testing.expectEqual([3]f64{ 0.5, 1, 0.75 }, result.neutral);
    try std.testing.expectEqual([9]f64{ 1, -0.25, 0, 0, 1, 0, 0, 0, 1 }, result.profile.matrix1.?);
    try std.testing.expectEqual([9]f64{ 1, 0, 0, 0, 1, 0, 0, 0, 1 }, result.profile.matrix2.?);
    try std.testing.expectEqual(17, result.profile.illuminant1.?);
    try std.testing.expectEqual(21, result.profile.illuminant2.?);
    try std.testing.expectError(error.InvalidOffset, q3Calibration(b[0 .. b.len - 1]));
}

test "Q3 calibration refuses unsupported levels, phase, lighting and adjustments" {
    const original = q3CalibrationFixture();
    // CFA layout, repeat dimensions, a black site, white, bad value and Bayer phase.
    for ([_]usize{ 774, 786, 886, 810, 911, 915, 650, 662, 1084 }) |i| {
        var b = original;
        b[i] ^= 1;
        try std.testing.expectError(error.UnsupportedDng, q3Calibration(&b));
        try std.testing.expectEqual(try q3Geometry(&original), try q3Geometry(&b));
    }
    for ([_]usize{ 920, 992, 1060, 1064, 1088 }) |i| {
        var b = original;
        put(&b, i, 0, .little);
        try std.testing.expectError(error.UnsupportedDng, q3Calibration(&b));
    }
    // Implausible matrix coefficient, negative denominator, unnormalised
    // green and near-zero blue must not reach the white-point solver.
    for ([_][2]u32{ .{ 916, 17 }, .{ 992, 0xffffffff }, .{ 1068, 2 }, .{ 1080, 10000 } }) |change| {
        var b = original;
        put(&b, change[0], change[1], .little);
        try std.testing.expectError(error.UnsupportedDng, q3Calibration(&b));
    }
    for ([_]u16{ 50723, 50727, 50729, 50831, 50964, 51109, 52530 }) |tag| {
        var b = original;
        b[520] += 1;
        const i: usize = if (tag < 50728) 618 else if (tag < 50730) 630 else 666;
        @memmove(b[i + 12 .. 678], b[i..666]);
        field(&b, i, .little, tag, 3, 1, 1);
        try std.testing.expectError(error.UnsupportedDng, q3Calibration(&b));
    }
}
