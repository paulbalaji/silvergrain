//! Controlled lossless α7 IV ISO 12800 neutral and Adobe Color only.
//! Restore local Lab detail after the Look, on the upright RGGB crop.
const std = @import("std");
const sdr = @import("sdr_profile.zig");
const scene = @import("import_scene.zig");
const mirror = @import("canon_sensor_detail.zig").mirror;
const Pixel = [4]u16;
const Lab = [3]f64;
const Vec = @Vector(3, f64);
const Response = @Vector(6, f64);

// Fit from the public +1 EV Adobe Color comparison in raw-profiles.md.
// Each group uses three rows for differences in L*, a*, b*. Each row
// predicts Lab at L* 25 and 75. Coefficients are in units of 1/1024.
const red = [_]Response{
    .{ -137, -38, 134, -22, -30, 51 },
    .{ 85, -173, 294, 14, -307, 422 },
    .{ 11, 167, -160, 17, -30, 268 },
    .{ 6, 316, -70, 40, -114, 264 },
    .{ -8, 128, -66, -64, 108, -9 },
    .{ 12, -12, 71, -35, 85, -2 },
    .{ -163, 301, -444, 57, -9, -334 },
    .{ 12, 69, 99, -30, 138, 243 },
    .{ 31, -59, 157, -21, 113, 127 },
    .{ 338, -496, 449, 99, 86, 10 },
    .{ -13, 153, -32, 43, 297, -225 },
    .{ -37, -10, 127, 35, -58, 226 },
    .{ -75, 130, -29, -38, -129, 4 },
    .{ -4, 4, -19, -32, -91, 16 },
    .{ 6, 24, -73, 2, 0, -37 },
};
const green = [_]Response{
    .{ -2, 136, 258, -72, -282, 501 },
    .{ 10, -26, 52, -9, -42, 47 },
    .{ 18, 73, -5, -4, -5, 65 },
    .{ 27, -3, -4, 20, 36, 3 },
    .{ 6, 31, -4, 4, -11, -3 },
    .{ 2, 8, 34, -3, -6, 55 },
    .{ -2, -178, 214, 107, -384, 507 },
    .{ 20, 70, 45, -15, -31, 210 },
    .{ 13, 89, -48, -1, 33, 98 },
    .{ -80, 77, -129, -133, 695, -384 },
    .{ -10, 33, 56, -3, 167, 68 },
    .{ 10, -17, 69, 22, 40, 134 },
    .{ 90, -15, -53, 178, -219, -155 },
    .{ -8, 26, 3, 3, 64, 59 },
    .{ -7, -55, 41, 11, -3, 86 },
    .{ 9, 67, -71, -68, 28, -157 },
    .{ 13, 17, 27, 8, -8, -10 },
    .{ 5, 9, 54, -3, 2, -16 },
    .{ 108, 16, 111, 153, 39, 48 },
    .{ -13, 36, -34, -12, 102, -6 },
    .{ -16, -77, 24, 2, 48, 95 },
    .{ -79, 70, 12, -149, -38, 68 },
    .{ 32, -52, 24, 21, -53, -25 },
    .{ 13, 45, -32, -3, -11, -35 },
};
const blue = [_]Response{
    .{ -135, 53, 79, -199, 123, 212 },
    .{ -22, -10, 156, -34, -163, 406 },
    .{ -35, 220, -171, -35, 142, 36 },
    .{ 133, -118, 26, 110, -297, -92 },
    .{ 30, -1, 31, 55, -92, 99 },
    .{ 30, -70, 137, 42, -86, 130 },
    .{ 60, 135, 228, 1, 563, 196 },
    .{ 12, 92, 23, 44, -13, 130 },
    .{ 31, -8, 103, 29, -10, 120 },
    .{ 69, 91, -23, 55, 53, 42 },
    .{ -2, 67, -53, -17, 407, -185 },
    .{ 11, -106, 113, 1, 17, 269 },
    .{ 8, -93, 93, -57, -17, -177 },
    .{ 2, -33, 6, -18, -49, -6 },
    .{ 2, 34, -59, 7, 2, -96 },
};

const Estimate = struct {
    lab: Lab,
    light: f64,
    amount: f64,
};

fn estimate(rows: [5][]const Lab, i: usize, comptime row: usize, comptime col: usize) Estimate {
    const weights = if (row != col) &green else if (row == 0) &red else &blue;
    const centre: Vec = rows[2][i];
    var mean = centre[0];
    var response: Response = @splat(0);
    comptime var k = 0;
    @setEvalBranchQuota(20000);
    // Reflect offsets about each axis. Red and blue pool exchanged
    // axes too. Orient the second green to match the first.
    inline for (0..3) |y| {
        inline for (0..3) |x| {
            if (x + y == 0 or (row == col and y > x)) continue;
            var sum: Vec = @splat(0);
            comptime var count = 0;
            inline for (0..5) |v| {
                const dy = if (v < 2) 2 - v else v - 2;
                inline for (0..5) |u| {
                    const dx = if (u < 2) 2 - u else u - 2;
                    const match = dy == y and dx == x;
                    const transposed = dy == x and dx == y;
                    if (if (row == col) match or transposed else if (row == 1) transposed else match) {
                        sum += @as(Vec, rows[v][i - 2 + u]);
                        count += 1;
                    }
                }
            }
            mean += sum[0];
            const d = sum / @as(Vec, @splat(@floatFromInt(count))) - centre;
            inline for (0..3) |c| response += @as(Response, @splat(d[c])) * weights[k + c];
            k += 3;
        }
    }

    const t = std.math.clamp(mean / (25 * 50) - 0.5, 0, 1);
    const amount = std.math.clamp(centre[0] / 20, 0, 1);
    var lab: Lab = undefined;
    inline for (0..3) |c| {
        const d = ((1 - t) * response[c] + t * response[c + 3]) / 1024;
        lab[c] = centre[c] + amount * d / (1 + d * d / 256);
    }
    const f = (lab[0] + 16) / 116;
    const light = if (lab[0] > 8) f * f * f else (f - 4.0 / 29.0) * (108.0 / 841.0);
    return .{ .lab = lab, .light = light, .amount = amount };
}

fn restore(lab: *Lab, centre: Estimate, other: Estimate) void {
    const dy = (centre.light - other.light) / 0.00031;
    const da = centre.lab[1] - other.lab[1];
    const db = centre.lab[2] - other.lab[2];
    const length = (da * da + db * db) / 0.09;
    const squared = dy * dy;
    const y_gain = 0.25 / (1 + squared * squared * squared);
    const colour_gain = 0.7 / (1 + length * length * length);
    lab[0] += (centre.lab[0] - other.lab[0]) * y_gain;
    lab[1] += da * colour_gain;
    lab[2] += db * colour_gain;
}

fn encode(original: Pixel, point: Estimate, adjusted: Lab) Pixel {
    var lab: Lab = undefined;
    for (0..3) |c| lab[c] = point.lab[c] + point.amount * (adjusted[c] - point.lab[c]);
    var result = original;
    for (scene.fromLab(lab), 0..) |v, c| {
        if (original[c] == 0 or original[c] == 65535) return original;
        result[c] = sdr.proPhoto(v);
        if (result[c] == 0 or result[c] == 65535) return original;
    }
    return result;
}

// Five source rows feed the phase estimates. Delay the write by one
// more row so both sides of each axial pair read unmodified estimates.
pub fn finish(allocator: std.mem.Allocator, frame: []Pixel, width: usize) !void {
    const height = frame.len / width;
    const table = try allocator.create([65536]f64);
    defer allocator.destroy(table);
    sdr.decodeTable(table);
    const pitch = width + 4;
    const source = try allocator.alloc(Lab, 5 * pitch);
    defer allocator.free(source);
    const points = try allocator.alloc(Estimate, 3 * width);
    defer allocator.free(points);
    for (0..height + 3) |next| {
        if (next < height) {
            const row = source[next % 5 * pitch ..][0..pitch];
            for (frame[next * width ..][0..width], row[2..][0..width]) |p, *dst| {
                dst.* = scene.toLab(sdr.decodePixel(table, p[0..3].*));
            }
            for ([_]usize{ 0, 1, width + 2, width + 3 }) |i| row[i] = row[2 + mirror(i, 2, width)];
        }
        if (next < 2) continue;
        if (next < height + 2) {
            const y = next - 2;
            var rows: [5][]const Lab = undefined;
            for (&rows, 0..) |*row, j| row.* = source[mirror(y + j, 2, height) % 5 * pitch ..][0..pitch];
            for (points[y % 3 * width ..][0..width], 0..) |*dst, x| {
                dst.* = switch ((y & 1) * 2 + (x & 1)) {
                    inline 0...3 => |phase| estimate(rows, x + 2, phase / 2, phase % 2),
                    else => unreachable,
                };
            }
        }
        if (next < 3) continue;
        const y = next - 3;
        const row = points[y % 3 * width ..][0..width];
        for (frame[y * width ..][0..width], row, 0..) |*p, point, x| {
            var lab = point.lab;
            if (x != 0) restore(&lab, point, row[x - 1]);
            if (x + 1 < width) restore(&lab, point, row[x + 1]);
            if (y != 0) restore(&lab, point, points[(y - 1) % 3 * width + x]);
            if (y + 1 < height) restore(&lab, point, points[(y + 1) % 3 * width + x]);
            p.* = encode(p.*, point, lab);
        }
    }
}

test "Sony colour preserves constant fields, clipped pixels and alpha" {
    var frame: [99]Pixel = @splat(.{ 8192, 24576, 32768, 123 });
    const before = frame;
    try finish(std.testing.allocator, &frame, 11);
    try std.testing.expectEqualSlices(Pixel, &before, &frame);
    const point = Estimate{ .lab = .{ 50, 0, 0 }, .light = 0.18, .amount = 1 };
    const original = frame[0];
    try std.testing.expectEqual(original, encode(original, point, .{ 50, -200, 0 }));
    try std.testing.expectEqual(original, encode(original, point, .{ 50, 0, -200 }));
}

test "Sony colour matches the four phases, reflected borders and final buffered rows" {
    var frame: [11 * 9]Pixel = undefined;
    for (&frame, 0..) |*p, i| {
        for (0..3) |c| p[c] = @intCast(2500 + i * (i + 37 * c) * 53 % 31000);
        p[3] = @intCast(i);
    }
    frame[38][0] = 0;
    frame[81][2] = 65535;
    const original = frame;
    try finish(std.testing.allocator, &frame, 11);
    try std.testing.expectEqual(original[38], frame[38]);
    try std.testing.expectEqual(original[81], frame[81]);
    for (original, frame) |a, b| try std.testing.expectEqual(a[3], b[3]);
    try std.testing.expectEqual(Pixel{ 2377, 2181, 2527, 0 }, frame[0]);
    try std.testing.expectEqual(Pixel{ 2813, 4396, 6385, 1 }, frame[1]);
    try std.testing.expectEqual(Pixel{ 11224, 3596, 26226, 12 }, frame[12]);
    try std.testing.expectEqual(Pixel{ 22062, 21955, 20175, 31 }, frame[31]);
    try std.testing.expectEqual(Pixel{ 27527, 30880, 2933, 48 }, frame[48]);
    try std.testing.expectEqual(Pixel{ 19372, 8101, 24155, 57 }, frame[57]);
    try std.testing.expectEqual(Pixel{ 29562, 13257, 29773, 87 }, frame[87]);
    try std.testing.expectEqual(Pixel{ 17946, 24191, 28435, 98 }, frame[98]);
}

test "Sony colour restores weak steps from unmodified adjacent estimates" {
    var frame: [99]Pixel = @splat(@splat(65535));
    for (&frame, 0..) |*p, i| {
        for (0..3) |c| p[c] = @intCast(13000 + i * (i + 11 * c) * 17 % 157);
    }
    try finish(std.testing.allocator, &frame, 11);
    try std.testing.expectEqual(Pixel{ 13000, 12990, 12949, 65535 }, frame[0]);
    try std.testing.expectEqual(Pixel{ 13103, 13060, 13082, 65535 }, frame[4]);
    try std.testing.expectEqual(Pixel{ 13017, 13022, 13036, 65535 }, frame[26]);
    try std.testing.expectEqual(Pixel{ 13126, 13026, 13084, 65535 }, frame[33]);
    try std.testing.expectEqual(Pixel{ 13089, 13002, 13091, 65535 }, frame[54]);
    try std.testing.expectEqual(Pixel{ 13101, 13036, 13149, 65535 }, frame[97]);
}
