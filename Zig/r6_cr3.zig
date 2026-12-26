//! Per-frame CR3 calibration from Canon ColorData and lens samples.
const std = @import("std");
const mosaic = @import("r6_mosaic.zig");
const Geometry = @import("r6_geometry.zig").Geometry;
const container = @import("r6_container.zig");
const identity = @import("r6_identity.zig");
const crx = @import("r6_crx.zig");

pub const Frame = struct {
    cal: mosaic.Calibration,
    geometry: Geometry,
    planes: crx.Planes,
    lens: []align(1) const u16,
};

pub fn read(data: []const u8) !Frame {
    const boxes = try container.parse(data);
    const camera = try identity.read(boxes);
    var cal = try calibration(camera.levels, camera.neutral, std.mem.bytesAsSlice(u16, boxes.color));
    cal.rotated = camera.rotated;
    return .{
        .cal = cal,
        .geometry = try optics(camera.lens, std.mem.bytesAsSlice(u16, boxes.lens)),
        .planes = try crx.parse(boxes.raw),
        .lens = std.mem.bytesAsSlice(u16, boxes.lens),
    };
}

fn calibration(levels: identity.Levels, neutral: [3]f64, c: []align(1) const u16) !mosaic.Calibration {
    if (c[111] != 1024 or c[112] != 1024) return error.InvalidColor;
    for ([_]u16{ c[110], c[113] }) |gain| {
        if (gain < 1024 or gain > 16383) return error.InvalidColor;
    }
    // Model daylight reference inferred from the paired conversions.
    // The profile signature and baseline are assumptions of this recipe.
    return .{
        .neutral = neutral,
        .diagonal = .{ @round(1938e4 / float(c[110])) / 1e4, 1, @round(1736e4 / float(c[113])) / 1e4 },
        .signature = "com.adobe",
        .levels = levels,
        .baseline = levels.baseline(),
    };
}

fn float(n: u16) f64 {
    return @floatFromInt(n);
}

fn optics(spec: identity.Lens, lens: []align(1) const u16) !Geometry {
    const mm = spec.mm;
    const n = spec.knots;
    if (n < 4 or n > 23) return error.InvalidTable;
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
            // The RF85mm F1.4 reaches -2697 in the outer blue knots.
            const lower: f64 = if (spec.id == 328 and offset == 499) -3072 else -2048;
            if (delta < lower or delta > 2048 or (i == 0 and delta != 0)) return error.InvalidTable;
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

test "R6 calibrates from the daylight gains independently of As Shot" {
    var color: [114]u16 = @splat(1024);
    const neutral = [3]f64{ 0.5, 1, 2.0 / 3.0 };
    color[110] = 2000;
    color[113] = 1800;
    const cal = try calibration(.base, neutral, &color);
    try std.testing.expectEqual([3]f64{ 0.5, 1, 2.0 / 3.0 }, cal.neutral);
    try std.testing.expectEqual([3]f64{ 0.969, 1, 0.9644 }, cal.diagonal);
    color[113] = 0;
    try std.testing.expectError(error.InvalidColor, calibration(.base, neutral, &color));
}

test "R6 CR3 fits signed lateral displacement and rejects inconsistent tables" {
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
    const g = try optics(identity.lenses[0], &lens);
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
    try std.testing.expectError(error.InvalidTable, optics(identity.lenses[1], &lens));
    lens[523] = 0;
    try std.testing.expectError(error.InvalidTable, optics(identity.lenses[0], &lens));
    lens[523] = 370;
    lens[243] = 24;
    try std.testing.expectError(error.InvalidTable, optics(identity.lenses[0], &lens));

    // Only the RF85mm F1.4 blue channel needs the larger displacement.
    const portrait = identity.lenses[3];
    lens[598] = portrait.mm;
    lens[243] = portrait.knots;
    for (0..portrait.knots) |i| {
        lens[522 + i] = @intCast(340 * i);
        lens[476 + i] = 16384;
        lens[499 + i] = @intCast(16384 - 225 * i);
    }
    _ = try optics(portrait, &lens);
    lens[476 + 12] = 16384 - 2700;
    try std.testing.expectError(error.InvalidTable, optics(portrait, &lens));
    lens[476 + 12] = 16384;
    lens[499 + 12] = 16384 - 3073;
    try std.testing.expectError(error.InvalidTable, optics(portrait, &lens));
}
