//! Read the temporary unpacked sensor and Canon tables from Scripts/r6-probe.cpp.
//! Constants here describe the measured ISO 100 R6 Mark III controls only.
const std = @import("std");
const mosaic = @import("r6_mosaic.zig");
const Geometry = @import("r6_geometry.zig").Geometry;

const magic = "SGR6RAW1";
const color_start = magic.len + 6;
const lens_start = color_start + 3778 * 2;
const raster_start = lens_start + 1500;
const samples = mosaic.sensor_width * mosaic.sensor_height;

pub const Frame = struct {
    cal: mosaic.Calibration,
    geometry: Geometry,
    raster: []align(1) const u16,

    pub fn copySensor(frame: Frame, allocator: std.mem.Allocator) ![]u16 {
        const raw = try allocator.alloc(u16, frame.raster.len);
        errdefer allocator.free(raw);
        for (raw, frame.raster) |*dest, value| {
            if (value > 16383) return error.InvalidSample;
            dest.* = value;
        }
        return raw;
    }
};

pub fn read(data: []const u8) !Frame {
    if (data.len != raster_start + 2 * samples or !std.mem.startsWith(u8, data, magic))
        return error.InvalidProbe;
    const gains = std.mem.bytesAsSlice(u16, data[magic.len..color_start]);
    const color = std.mem.bytesAsSlice(u16, data[color_start..lens_start]);
    const lens = std.mem.bytesAsSlice(u16, data[lens_start..raster_start]);
    return .{
        .cal = try calibration(gains[0], gains[1], color),
        .geometry = try optics(gains[2], lens),
        .raster = std.mem.bytesAsSlice(u16, data[raster_start..]),
    };
}

fn calibration(red: u16, blue: u16, c: []align(1) const u16) !mosaic.Calibration {
    // Canon ColorData v66 stores As Shot and Daylight in RGGB order.
    if (c[0] != 66 or c[105] != red or c[108] != blue or
        c[106] != 1024 or c[107] != 1024 or c[111] != 1024 or c[112] != 1024)
        return error.InvalidColor;
    for ([_]u16{ red, blue, c[110], c[113] }) |gain| {
        if (gain < 1024 or gain > 16383) return error.InvalidColor;
    }
    // Model daylight reference inferred from the paired conversions.
    // The profile signature and baseline are assumptions of this recipe.
    return .{
        .neutral = .{ 1024 / float(red), 1, 1024 / float(blue) },
        .diagonal = .{ @round(1938e4 / float(c[110])) / 1e4, 1, @round(1736e4 / float(c[113])) / 1e4 },
        .signature = "com.adobe",
        .baseline = 0.26,
    };
}

fn float(n: u16) f64 {
    return @floatFromInt(n);
}

fn optics(mm: u16, lens: []align(1) const u16) !Geometry {
    const n: usize = switch (mm) {
        20 => 12,
        45 => 23,
        50 => 17,
        else => return error.UnsupportedLens,
    };
    if (lens[0] != 20484 or lens[1] != 1500 or lens[2] != 352 or lens[598] != mm or
        lens[195] != 6960 or lens[196] != 4640 or lens[243] != n or lens[522] != 0)
        return error.InvalidTable;

    // Fit radial *displacement* in both channels with the same four
    // odd powers of radius. The table scale, one-sided limit and radius
    // normalization are empirical, independent of focus and aperture.
    var rows: [4][6]f64 = @splat(@splat(0));
    for (0..n) |i| {
        const radius = lens[522 + i];
        if (radius > 4600 or (i > 0 and radius <= lens[521 + i])) return error.InvalidTable;
        const x = float(radius) / 4103.070466567;
        var basis: [6]f64 = undefined;
        basis[0] = x;
        for (1..4) |j| basis[j] = basis[j - 1] * x * x;
        for ([_]usize{ 476, 499 }, 4..) |offset, j| {
            const delta = float(lens[offset + i]) - 16384;
            if (@abs(delta) > 2048 or (i == 0 and delta != 0)) return error.InvalidTable;
            basis[j] = x * @min(delta, 450) / (16383 * 500);
        }
        for (&rows, basis[0..4]) |*row, weight| {
            for (row, basis) |*v, b| v.* += b * weight;
        }
    }
    if (lens[522 + n - 1] < 4000) return error.InvalidTable;
    // Solve the two normal equations together. Reject degenerate tables.
    for (0..4) |i| {
        const pivot = rows[i][i];
        if (pivot < 1e-8) return error.InvalidTable;
        for (rows[i][i..]) |*v| v.* /= pivot;
        for (&rows, 0..) |*row, j| {
            if (i == j) continue;
            const scale = row[i];
            for (row[i..], rows[i][i..]) |*v, b| v.* -= scale * b;
        }
    }
    var planes: [3][4]f64 = @splat(.{ 1, 0, 0, 0 });
    for (rows, 0..) |row, i| {
        if (@abs(row[4]) > 0.01 or @abs(row[5]) > 0.01) return error.InvalidTable;
        planes[0][i] += row[4];
        planes[2][i] += row[5];
    }
    return .{ .planes = planes, .wide = mm == 20, .radius = std.math.hypot(@as(f64, 3492), 2332) };
}

test "R6 probe requires matching As Shot gains and daylight calibration" {
    var color: [114]u16 = @splat(1024);
    color[0] = 66;
    color[105] = 2048;
    color[108] = 1536;
    color[110] = 2000;
    color[113] = 1800;
    const cal = try calibration(2048, 1536, &color);
    try std.testing.expectEqual([3]f64{ 0.5, 1, 2.0 / 3.0 }, cal.neutral);
    try std.testing.expectEqual([3]f64{ 0.969, 1, 0.9644 }, cal.diagonal);
    try std.testing.expectError(error.InvalidColor, calibration(2047, 1536, &color));
    color[113] = 0;
    try std.testing.expectError(error.InvalidColor, calibration(2048, 1536, &color));
    try std.testing.expectError(error.InvalidProbe, read(magic));
}

test "R6 probe fits signed lateral displacement and rejects inconsistent tables" {
    var lens: [750]u16 = @splat(0);
    lens[0] = 20484;
    lens[1] = 1500;
    lens[2] = 352;
    lens[195] = 6960;
    lens[196] = 4640;
    lens[243] = 12;
    lens[598] = 20;
    for (0..12) |i| {
        lens[522 + i] = @intCast(370 * i);
        lens[476 + i] = @intCast(16384 + 55 * i);
        lens[499 + i] = @intCast(16384 - 65 * i);
    }
    const g = try optics(20, &lens);
    try std.testing.expect(g.wide);
    // Independent least squares on the synthetic ramps above.
    const expected = [3][4]f64{
        .{ 1.00000838879659, 0.00015737077045, -0.00017148790540, 0.00006043201973 },
        .{ 1, 0, 0, 0 },
        .{ 0.99998628909828, -0.00014687660695, 0.00012363473585, -0.00005130674963 },
    };
    for (g.planes, expected) |a, b| {
        for (a, b) |actual, want| try std.testing.expectApproxEqAbs(want, actual, 1e-13);
    }
    try std.testing.expectError(error.UnsupportedLens, optics(24, &lens));
    try std.testing.expectError(error.InvalidTable, optics(45, &lens));
    lens[523] = 0;
    try std.testing.expectError(error.InvalidTable, optics(20, &lens));
    lens[523] = 370;
    lens[243] = 24;
    try std.testing.expectError(error.InvalidTable, optics(20, &lens));
}

test "R6 probe preserves highlights up to the 14-bit limit" {
    const alloc = std.testing.allocator;
    var frame = Frame{ .geometry = undefined, .cal = undefined, .raster = &.{ 13995, 16383 } };
    const raw = try frame.copySensor(alloc);
    defer alloc.free(raw);
    try std.testing.expectEqual(@as(u16, 16383), raw[1]);
    frame.raster = &.{ 512, 16384 };
    try std.testing.expectError(error.InvalidSample, frame.copySensor(alloc));
}
