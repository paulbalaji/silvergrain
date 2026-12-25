// Standalone, three-colour camera profiles (DNG 1.7.1, chapters 4 and 6).
// Strings and table data borrow the input for the lifetime of the profile.
const std = @import("std");
const Endian = std.lang.Endian;

pub const Profile = struct {
    model: []const u8 = "",
    name: []const u8 = "",
    calibration_signature: []const u8 = "",
    matrix1: ?[9]f64 = null,
    matrix2: ?[9]f64 = null,
    forward1: ?[9]f64 = null,
    forward2: ?[9]f64 = null,
    illuminant1: ?u16 = null,
    illuminant2: ?u16 = null,
    map1: ?Table = null,
    map2: ?Table = null,
    look: ?Table = null,
    curve: ?Curve = null,
    disable_black: bool = false,
    exposure_offset: f64 = 0, // BaselineExposureOffset in EV, separate from the RAW baseline.
};

pub const Table = struct {
    hues: usize,
    sats: usize,
    vals: usize,
    srgb: bool,
    bytes: []const u8,
    endian: Endian,

    // Hue shift in degrees, saturation multiplier, value multiplier.
    pub fn at(self: Table, h: usize, s: usize, v: usize) [3]f64 {
        std.debug.assert(h < self.hues and s < self.sats and v < self.vals);
        const offset = ((v * self.hues + h) * self.sats + s) * 12;
        return triple(self.bytes[offset..][0..12], self.endian);
    }

    inline fn triple(data: *const [12]u8, endian: Endian) [3]f64 {
        return .{ float(data, endian), float(data[4..], endian), float(data[8..], endian) };
    }

    // Saturation is the fastest varying axis. Read its two knots together,
    // repeating the final knot at full saturation without crossing a hue row.
    pub inline fn saturationPair(self: Table, h: usize, s: usize, v: usize) [2][3]f64 {
        std.debug.assert(h < self.hues and s < self.sats and v < self.vals);
        if (s == self.sats - 1) return @splat(self.at(h, s, v));
        const offset = ((v * self.hues + h) * self.sats + s) * 12;
        const data = self.bytes[offset..][0..24];
        return .{ triple(data[0..12], self.endian), triple(data[12..24], self.endian) };
    }
};

fn int(comptime T: type, bytes: []const u8, endian: Endian) T {
    return std.mem.readInt(T, bytes[0..@sizeOf(T)], endian);
}

fn float(bytes: []const u8, endian: Endian) f32 {
    return @bitCast(int(u32, bytes, endian));
}

fn region(data: []const u8, offset: usize, length: usize) ![]const u8 {
    if (offset < 8 or offset > data.len or length > data.len - offset) return error.InvalidOffset;
    return data[offset..][0..length];
}

const Entry = struct {
    kind: u16,
    bytes: []const u8,
    endian: Endian,

    fn string(self: Entry) ![]const u8 {
        if (self.kind != 1 and self.kind != 2) return error.InvalidString;
        const end = std.mem.findScalar(u8, self.bytes, 0) orelse return error.InvalidString;
        const value = self.bytes[0..end];
        if (end + 1 != self.bytes.len or !std.unicode.utf8ValidateSlice(value)) return error.InvalidString;
        return value;
    }

    fn signedRational(self: Entry, i: usize) !f64 {
        const n = int(i32, self.bytes[i * 8 ..], self.endian);
        const d = int(i32, self.bytes[i * 8 + 4 ..], self.endian);
        if (d == 0) return error.InvalidRational;
        return @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(d));
    }

    fn matrix(self: Entry) ![9]f64 {
        if (self.kind != 10 or self.bytes.len != 72) return error.UnsupportedMatrix;
        var values: [9]f64 = undefined;
        for (&values, 0..) |*value, i| value.* = try self.signedRational(i);
        return values;
    }

    fn illuminant(self: Entry) !u16 {
        if (self.kind != 3 or self.bytes.len != 2) return error.InvalidIlluminant;
        const light = int(u16, self.bytes, self.endian);
        if (light == 255) return error.UnsupportedIlluminant;
        return light;
    }

    fn binaryFlag(self: Entry) !bool {
        if (self.kind != 4 or self.bytes.len != 4) return error.InvalidEncoding;
        return switch (int(u32, self.bytes, self.endian)) {
            0 => false,
            1 => true,
            else => error.InvalidEncoding,
        };
    }

    fn dimensions(self: Entry) ![3]usize {
        if (self.kind != 4 or self.bytes.len != 12) return error.InvalidDimensions;
        return .{
            int(u32, self.bytes, self.endian),
            int(u32, self.bytes[4..], self.endian),
            int(u32, self.bytes[8..], self.endian),
        };
    }
};

/// Borrowed ProfileToneCurve tag in the profile's byte order.
pub const Curve = struct {
    bytes: []const u8,
    endian: Endian,

    pub fn count(self: Curve) usize {
        return self.bytes.len / 8;
    }

    pub fn at(self: Curve, i: usize) [2]f64 {
        std.debug.assert(i < self.count());
        const pair = self.bytes[i * 8 ..];
        return .{ float(pair, self.endian), float(pair[4..], self.endian) };
    }

    pub fn validate(self: Curve) !void {
        if (self.count() < 2 or self.bytes.len % 8 != 0) return error.InvalidCurve;
        var previous: f64 = -1;
        for (0..self.count()) |i| {
            const x, const y = self.at(i);
            if (!(x > previous and x <= 1 and y >= 0 and y <= 1)) return error.InvalidCurve;
            if (i == 0 and (x != 0 or y != 0)) return error.InvalidCurve;
            // DNG 1.7.1 specifies (1, 1) for SDR. Some standalone profiles
            // reach white earlier, which dng_tone_curve::IsValid permits.
            if (i + 1 == self.count() and y != 1) return error.InvalidCurve;
            previous = x;
        }
    }
};

fn table(entry: ?Entry, dims: ?[3]usize, srgb: bool) !?Table {
    const e = entry orelse return null;
    const h, const s, const v = dims orelse return error.InvalidDimensions;
    if (h == 0 or s < 2 or v == 0 or e.kind != 11) return error.InvalidDimensions;
    const count = try std.math.mul(usize, try std.math.mul(usize, h, s), v);
    if (try std.math.mul(usize, count, 12) != e.bytes.len) return error.InvalidDimensions;
    for (0..count) |i| {
        const data = e.bytes[i * 12 ..];
        for (0..3) |j| {
            const x = float(data[j * 4 ..], e.endian);
            if (!std.math.isFinite(x)) return error.InvalidTable;
            if (j == 2 and i % s == 0 and x != 1) return error.InvalidTable;
        }
    }
    return .{ .hues = h, .sats = s, .vals = v, .srgb = srgb, .bytes = e.bytes, .endian = e.endian };
}

pub fn parse(data: []const u8) !Profile {
    if (data.len < 8) return error.InvalidHeader;
    const endian: Endian = if (std.mem.eql(u8, data[0..4], "IIRC"))
        .little
    else if (std.mem.eql(u8, data[0..4], "MMCR"))
        .big
    else
        return error.InvalidHeader;
    const offset = int(u32, data[4..], endian);
    const count: usize = int(u16, try region(data, offset, 2), endian);
    const ifd = try region(data, offset, 6 + count * 12);
    if (int(u32, ifd[ifd.len - 4 ..], endian) != 0) return error.UnsupportedDirectory;

    var result = Profile{};
    var maps: ?[3]usize = null;
    var looks: ?[3]usize = null;
    var first: ?Entry = null;
    var second: ?Entry = null;
    var look: ?Entry = null;
    var map_srgb = false;
    var look_srgb = false;
    var seen = std.StaticBitSet(65536).empty;
    for (0..count) |i| {
        const row = ifd[2 + i * 12 ..][0..12];
        const tag = int(u16, row, endian);
        if (seen.isSet(tag)) return error.DuplicateTag;
        seen.set(tag);
        const kind = int(u16, row[2..], endian);
        const width: usize = switch (kind) {
            1, 2, 6, 7 => 1,
            3, 8 => 2,
            4, 9, 11, 13 => 4,
            5, 10, 12 => 8,
            else => return error.UnsupportedType,
        };
        const length = try std.math.mul(usize, width, int(u32, row[4..], endian));
        if (length == 0) return error.InvalidCount;
        const bytes = if (length <= 4) row[8..][0..length] else blk: {
            const start = int(u32, row[8..], endian);
            const payload = try region(data, start, length);
            if (start < offset + ifd.len and start + length > offset) return error.InvalidOffset;
            break :blk payload;
        };
        const entry = Entry{ .kind = kind, .bytes = bytes, .endian = endian };
        switch (tag) {
            50708 => result.model = try entry.string(),
            50721 => result.matrix1 = try entry.matrix(),
            50722 => result.matrix2 = try entry.matrix(),
            50778 => result.illuminant1 = try entry.illuminant(),
            50779 => result.illuminant2 = try entry.illuminant(),
            50932 => result.calibration_signature = try entry.string(),
            50936 => result.name = try entry.string(),
            50937 => maps = try entry.dimensions(),
            50938 => first = entry,
            50939 => second = entry,
            50940 => {
                if (kind != 11) return error.InvalidCurve;
                const curve = Curve{ .bytes = bytes, .endian = endian };
                try curve.validate();
                result.curve = curve;
            },
            50964 => result.forward1 = try entry.matrix(),
            50965 => result.forward2 = try entry.matrix(),
            50981 => looks = try entry.dimensions(),
            50982 => look = entry,
            51107 => map_srgb = try entry.binaryFlag(),
            51108 => look_srgb = try entry.binaryFlag(),
            51109 => {
                if (kind != 10 or length != 8) return error.InvalidRational;
                result.exposure_offset = try entry.signedRational(0);
            },
            51110 => result.disable_black = try entry.binaryFlag(),
            52529, 52531, 52532, 52537 => return error.UnsupportedThirdIlluminant,
            52551 => {
                if (kind != 7 or length != 8 or int(u16, bytes, endian) != 1 or int(u16, bytes[2..], endian) != 0)
                    return error.UnsupportedDynamicRange;
                if (!std.math.isFinite(float(bytes[4..], endian))) return error.InvalidDynamicRange;
            },
            else => {},
        }
    }
    if (result.matrix1 == null) return error.MissingColorMatrix;
    if (result.matrix2 != null) {
        if ((result.illuminant1 orelse 0) == 0 or (result.illuminant2 orelse 0) == 0) return error.InvalidIlluminant;
    } else if (result.forward2 != null or result.illuminant2 != null or second != null) return error.MissingColorMatrix;
    if ((maps != null and first == null) or (looks != null and look == null)) return error.InvalidDimensions;
    result.map1 = try table(first, maps, map_srgb);
    result.map2 = try table(second, maps, map_srgb);
    result.look = try table(look, looks, look_srgb);
    return result;
}

fn put(bytes: []u8, pos: usize, value: u32, endian: Endian) void {
    std.mem.writeInt(u32, bytes[pos..][0..4], value, endian);
}

fn fixture(endian: Endian) [416]u8 {
    var bytes: [416]u8 = @splat(0);
    @memcpy(bytes[0..4], if (endian == .little) "IIRC" else "MMCR");
    put(&bytes, 4, 8, endian);
    // tag, TIFF type, element count, offset or inline data
    const rows = [_][4]u32{
        .{ 50708, 2, 6, 208 },
        .{ 50721, 10, 9, 216 },
        .{ 50722, 10, 9, 216 },
        .{ 50778, 3, 1, 17 },
        .{ 50779, 3, 1, 21 },
        .{ 50936, 1, 4, 0 },
        .{ 50937, 4, 3, 288 },
        .{ 50938, 11, 24, 300 },
        .{ 50939, 11, 24, 300 },
        .{ 50940, 11, 4, 400 },
        .{ 50964, 10, 9, 216 },
        .{ 50965, 10, 9, 216 },
        .{ 50981, 4, 3, 288 },
        .{ 50982, 11, 24, 300 },
        .{ 51107, 4, 1, 1 },
        .{ 51108, 4, 1, 0 },
    };
    std.mem.writeInt(u16, bytes[8..10], rows.len, endian);
    for (rows, 0..) |row, i| {
        const r = bytes[10 + i * 12 ..][0..12];
        std.mem.writeInt(u16, r[0..2], @intCast(row[0]), endian);
        std.mem.writeInt(u16, r[2..4], @intCast(row[1]), endian);
        put(r, 4, row[2], endian);
        if (row[1] == 3) std.mem.writeInt(u16, r[8..10], @intCast(row[3]), endian) else put(r, 8, row[3], endian);
    }
    @memcpy(bytes[78..82], "RGB\x00");
    @memcpy(bytes[208..214], "Model\x00");
    for (0..9) |i| {
        put(&bytes, 216 + i * 8, if (i % 4 == 0) 2 else 0xffffffff, endian);
        put(&bytes, 220 + i * 8, 2, endian);
    }
    for (0..3) |i| put(&bytes, 288 + i * 4, 2, endian);
    for (0..8) |i| {
        put(&bytes, 300 + i * 12, @bitCast(@as(f32, @floatFromInt(i))), endian);
        put(&bytes, 304 + i * 12, @bitCast(@as(f32, 0.75)), endian);
        put(&bytes, 308 + i * 12, @bitCast(@as(f32, 1)), endian);
    }
    put(&bytes, 408, @bitCast(@as(f32, 1)), endian);
    put(&bytes, 412, @bitCast(@as(f32, 1)), endian);
    return bytes;
}

test "DCP reads both byte orders, signed matrices, independent encodings and saturation-first triples" {
    for ([_]Endian{ .little, .big }) |endian| {
        const bytes = fixture(endian);
        const p = try parse(&bytes);
        try std.testing.expectEqualStrings("Model", p.model);
        try std.testing.expectEqualStrings("RGB", p.name);
        try std.testing.expectEqual(17, p.illuminant1.?);
        try std.testing.expectEqual(21, p.illuminant2.?);
        try std.testing.expectEqual(-0.5, p.matrix1.?[1]);
        try std.testing.expectEqual(1, p.matrix2.?[8]);
        try std.testing.expectEqual(p.matrix1.?, p.forward1.?);
        try std.testing.expectEqual(p.matrix2.?, p.forward2.?);
        try std.testing.expect(p.curve != null and p.map1.?.srgb and p.map2.?.srgb and !p.look.?.srgb);
        try std.testing.expectEqual([3]f64{ 5, 0.75, 1 }, p.map1.?.at(0, 1, 1));
        try std.testing.expectEqual([3]f64{ 2, 0.75, 1 }, p.map2.?.at(1, 0, 0));
        try std.testing.expectEqual([3]f64{ 7, 0.75, 1 }, p.look.?.at(1, 1, 1));
        try std.testing.expect(p.look.?.bytes.ptr == bytes[300..].ptr);
        const look = p.look.?;
        for (0..look.vals) |v| {
            for (0..look.hues) |h| {
                for (0..look.sats) |s| {
                    const pair = look.saturationPair(h, s, v);
                    try std.testing.expectEqual(look.at(h, s, v), pair[0]);
                    try std.testing.expectEqual(look.at(h, @min(s + 1, look.sats - 1), v), pair[1]);
                }
            }
        }
    }
}

test "BaselineExposureOffset is one signed rational in EV and defaults to zero" {
    for ([_]Endian{ .little, .big }) |endian| {
        var bytes = fixture(endian);
        try std.testing.expectEqual(0.0, (try parse(&bytes)).exposure_offset);
        // Replace the optional LookTable encoding with a pointer to the fixture's -1/2 rational.
        std.mem.writeInt(u16, bytes[190..192], 51109, endian);
        std.mem.writeInt(u16, bytes[192..194], 10, endian);
        put(&bytes, 198, 224, endian);
        try std.testing.expectEqual(-0.5, (try parse(&bytes)).exposure_offset);
        put(&bytes, 198, 216, endian);
        try std.testing.expectEqual(1.0, (try parse(&bytes)).exposure_offset);
        put(&bytes, 194, 2, endian);
        try std.testing.expectError(error.InvalidRational, parse(&bytes));
        put(&bytes, 194, 1, endian);
        put(&bytes, 198, 400, endian);
        try std.testing.expectError(error.InvalidRational, parse(&bytes));
        std.mem.writeInt(u16, bytes[192..194], 5, endian);
        put(&bytes, 198, 216, endian);
        try std.testing.expectError(error.InvalidRational, parse(&bytes));
    }
}

test "DCP accepts early white only with a complete output range and increasing inputs" {
    for ([_]Endian{ .little, .big }) |endian| {
        var bytes = fixture(endian);
        put(&bytes, 408, @bitCast(@as(f32, 0.75)), endian);
        const profile = try parse(&bytes);
        try std.testing.expect(profile.curve != null);
        try std.testing.expectEqual(2, profile.curve.?.count());
        try std.testing.expectEqual([2]f64{ 0.75, 1 }, profile.curve.?.at(1));
        for ([_]usize{ 400, 404, 412 }) |offset| {
            var bad = bytes;
            put(&bad, offset, @bitCast(@as(f32, 0.5)), endian);
            try std.testing.expectError(error.InvalidCurve, parse(&bad));
        }
        for ([_]f32{ 0, 1.25, std.math.nan(f32) }) |x| {
            put(&bytes, 408, @bitCast(x), endian);
            try std.testing.expectError(error.InvalidCurve, parse(&bytes));
        }
    }
}

test "DCP single matrix with no optional fields" {
    var bytes = fixture(.little);
    std.mem.writeInt(u16, bytes[8..10], 1, .little);
    @memcpy(bytes[10..22], bytes[22..34]);
    put(&bytes, 22, 0, .little);
    const p = try parse(bytes[0..288]);
    try std.testing.expectEqual(-0.5, p.matrix1.?[1]);
    try std.testing.expect(p.matrix2 == null and p.illuminant1 == null and p.forward1 == null);
    try std.testing.expect(p.map1 == null and p.map2 == null and p.look == null and p.curve == null);
    try std.testing.expect(p.model.len == 0 and p.name.len == 0);
}

test "DCP rejects truncation, bad offsets and counts, invalid numbers and unsupported profiles" {
    const bytes = fixture(.little);
    for (0..bytes.len) |n| {
        if (parse(bytes[0..n])) |_| return error.AcceptedTruncation else |_| {}
    }
    const cases = [_]struct { offset: usize, value: u32, expected: anyerror }{
        .{ .offset = 0, .value = 42, .expected = error.InvalidHeader },
        .{ .offset = 4, .value = 0xffffffff, .expected = error.InvalidOffset },
        .{ .offset = 18, .value = 10, .expected = error.InvalidOffset },
        .{ .offset = 22, .value = 10 << 16 | 50708, .expected = error.DuplicateTag },
        .{ .offset = 26, .value = 12, .expected = error.UnsupportedMatrix },
        .{ .offset = 30, .value = 0xffffffff, .expected = error.InvalidOffset },
        .{ .offset = 98, .value = 23, .expected = error.InvalidDimensions },
        .{ .offset = 186, .value = 2, .expected = error.InvalidEncoding },
        .{ .offset = 202, .value = 8, .expected = error.UnsupportedDirectory },
        .{ .offset = 212, .value = 0x41414141, .expected = error.InvalidString },
        .{ .offset = 220, .value = 0, .expected = error.InvalidRational },
        .{ .offset = 288, .value = 0xffffffff, .expected = error.InvalidDimensions },
        .{ .offset = 292, .value = 1, .expected = error.InvalidDimensions },
        .{ .offset = 300, .value = 0x7fc00000, .expected = error.InvalidTable },
        .{ .offset = 304, .value = 0x7f800000, .expected = error.InvalidTable },
        .{ .offset = 308, .value = 0, .expected = error.InvalidTable },
    };
    for (cases) |case| {
        var bad = bytes;
        put(&bad, case.offset, case.value, .little);
        try std.testing.expectError(case.expected, parse(&bad));
    }
}
