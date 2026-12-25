//! Offline GR III preview from the original RGGB mosaic, before EXIF rotation.
const std = @import("std");
const dng = @import("gr3_dng.zig");

pub const width: usize = 2048;
pub const height: usize = 1366;
const origin = (dng.top + dng.crop_y) * dng.sensor_width + dng.left + dng.crop_x;

const Axis = struct {
    first: usize,
    weights: [4]f32,

    // Each footprint spans just under three photosites. Compute the four
    // possible overlaps in integer units so the crop endpoints stay exact.
    fn init(i: usize, size: usize, extent: usize) Axis {
        const first = i * extent / size;
        const low = i * extent % size;
        const high = low + extent;
        var weights: [4]f32 = undefined;
        for (&weights, 0..) |*weight, k| {
            const overlap = @min(high, (k + 1) * size) -| @max(low, k * size);
            weight.* = @as(f32, @floatFromInt(overlap)) / @as(f32, @floatFromInt(extent));
        }
        return .{ .first = first, .weights = weights };
    }
};

const Colour = struct {
    area: f32 = 0,
    measured: f32 = 0,
    guide: f32 = 0,

    // Move the mean colour to the footprint's green level. Estimate
    // the local colour/green slope without applying white balance.
    fn at(c: Colour, green: f32) f32 {
        const slope = std.math.clamp(c.measured / @max(c.guide, 1), 0, 1);
        return (c.measured + slope * (green * c.area - c.guide)) / c.area;
    }
};

const Mosaic = struct {
    sensor: []const u16,
    black: u16,
    white: u16,
    scale: f32,

    fn init(sensor: []const u16, black: u16, white: u16) Mosaic {
        return .{
            .sensor = sensor,
            .black = black,
            .white = white,
            .scale = 65535.0 / @as(f32, @floatFromInt(white - black)),
        };
    }

    inline fn signal(m: Mosaic, i: usize) f32 {
        return @floatFromInt(@min(m.sensor[i], m.white) -| m.black);
    }

    // Weight each green pair by the inverse of its own gradient.
    // The fixed 64-code floor (1/256 of the 14-bit range) limits
    // directional bias from small fluctuations in flat areas.
    inline fn greenAt(m: Mosaic, comptime stride: usize, i: usize) f32 {
        const l = m.signal(i - 1);
        const r = m.signal(i + 1);
        const u = m.signal(i - stride);
        const d = m.signal(i + stride);
        const dh = 64 + @abs(l - r);
        const dv = 64 + @abs(u - d);
        return ((l + r) * dv + (u + d) * dh) / (2 * (dh + dv));
    }

    // first addresses the footprint's upper left site. The even crop
    // origin preserves RGGB phase. Green interpolation can read one
    // extra site on each side, still inside the active area.
    fn pixel(m: Mosaic, comptime stride: usize, first: usize, col: Axis, rows: Axis) [3]u16 {
        var green: f32 = 0;
        var colour: [2]Colour = .{ .{}, .{} };
        for (rows.weights, 0..) |wy, y| {
            const row = first + y * stride;
            const sy = rows.first + y;
            for (col.weights, 0..) |wx, x| {
                const weight = wy * wx;
                if (weight == 0) continue;
                const i = row + x;
                if ((sy ^ (col.first + x)) & 1 != 0) {
                    green += weight * m.signal(i);
                } else {
                    const guide = weight * m.greenAt(stride, i);
                    green += guide;
                    const c = &colour[sy & 1];
                    c.area += weight;
                    c.measured += weight * m.signal(i);
                    c.guide += guide;
                }
            }
        }
        const rgb = [3]f32{ colour[0].at(green), green, colour[1].at(green) };
        var result: [3]u16 = undefined;
        for (&result, rgb) |*code, value| code.* = @intFromFloat(@round(std.math.clamp(value * m.scale, 0, 65535)));
        return result;
    }
};

/// The caller supplies a decoded, validated full sensor and a separate
/// width × height camera RGB16 destination in sensor order.
pub fn reduce(sensor: []const u16, black: u16, white: u16, out: [][3]u16) void {
    std.debug.assert(sensor.len == dng.sensor_width * dng.sensor_height and white > black);
    std.debug.assert(out.len == width * height);
    const m = Mosaic.init(sensor, black, white);
    var columns: [width]Axis = undefined;
    for (&columns, 0..) |*col, x| col.* = Axis.init(x, width, dng.width);
    for (0..height) |y| {
        const rows = Axis.init(y, height, dng.height);
        const row = origin + rows.first * dng.sensor_width;
        for (&columns, out[y * width ..][0..width]) |col, *dst| {
            dst.* = m.pixel(dng.sensor_width, row + col.first, col, rows);
        }
    }
}

test "GR III preview preserves flat RGGB colour and clips all supported sensor levels" {
    // Four possible sites per axis plus one neighbour on either side.
    var patch: [6 * 6]u16 = undefined;
    for (dng.levels) |pair| {
        const black, const white = pair;
        const m = Mosaic.init(&patch, black, white);
        const expected_green = 6000.0 * 65535.0 / @as(f64, @floatFromInt(white - black));
        for ([_]usize{ 0, 2 }) |x| {
            const col = Axis.init(x, width, dng.width);
            for ([_]usize{ 0, 2 }) |y| {
                const rows = Axis.init(y, height, dng.height);
                const flat = [3]u16{ 0, black + 6000, 16383 };
                for (&patch, 0..) |*site, i| {
                    const phase = ((col.first + i % 6 + 1) & 1) + ((rows.first + i / 6 + 1) & 1);
                    site.* = flat[phase];
                }
                const pixel = m.pixel(6, 7, col, rows);
                try std.testing.expectEqual(0, pixel[0]);
                try std.testing.expectApproxEqAbs(expected_green, @as(f64, @floatFromInt(pixel[1])), 1);
                try std.testing.expectEqual(65535, pixel[2]);
            }
        }
    }
}

test "GR III preview favours the flatter green pair without discarding the other axis" {
    // After black subtraction the pair means are 2016 and 1056.
    // A 64-code vertical gradient gives the flat horizontal pair twice the weight.
    var patch = [_]u16{ 0, 1088, 0, 2080, 0, 2080, 0, 1152, 0 };
    const m = Mosaic.init(&patch, 64, 16314);
    try std.testing.expectEqual(@as(f32, 1696), m.greenAt(3, 4));
    patch[1] = 1120;
    patch[7] = 1120;
    try std.testing.expectEqual(@as(f32, 1536), m.greenAt(3, 4));
}

test "GR III preview follows an affine signal through the first and last footprints" {
    try std.testing.expectEqual(40 * 6112 + 68, origin);
    var patch: [6 * 6]u16 = undefined;
    const m = Mosaic.init(&patch, 64, 16314);
    for ([_]usize{ 0, 2, width / 2, width - 1 }) |x| {
        const col = Axis.init(x, width, dng.width);
        for ([_]usize{ 0, 2, height / 2, height - 1 }) |y| {
            const rows = Axis.init(y, height, dng.height);
            for (&patch, 0..) |*site, i| {
                site.* = @intCast(64 + 1000 + col.first + i % 6 + 2 * (rows.first + i / 6) - 3);
            }
            const sx = (@as(f64, @floatFromInt(x)) + 0.5) * 6000 / 2048 - 0.5;
            const sy = (@as(f64, @floatFromInt(y)) + 0.5) * 4000 / 1366 - 0.5;
            const expected = (1000 + sx + 2 * sy) * 65535 / (16314 - 64);
            for (m.pixel(6, 7, col, rows)) |code| {
                try std.testing.expectApproxEqAbs(expected, @as(f64, @floatFromInt(code)), 1);
            }
        }
    }
}
