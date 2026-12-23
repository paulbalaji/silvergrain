// Tone curve sampling and lookup table for Sources/Grain/Curves.swift.
const std = @import("std");
const entries = 1024;
const float_count = entries * 3;
const curve_total = 5;

pub const Point = extern struct { x: f64, y: f64 };

fn tangent(slope: f64, other: f64) f64 {
    @setFloatMode(.strict);
    return if (slope * other > 0) 2 * slope * other / (slope + other) else 0;
}

// Harmonic tangents flatten at changes of direction so a steep segment cannot
// cause colour reversals. Evaluation order is part of the output contract.
fn sample(points: []const Point, input: f64) f64 {
    @setFloatMode(.strict);
    var right: usize = 0;
    while (right < points.len and !(points[right].x >= input)) right += 1;
    if (right == 0 or right == points.len) {
        if (points.len == 0) return if (input <= 0) 0 else 1;
        return if (input <= 0) points[0].y else points[points.len - 1].y;
    }
    const a = points[right - 1];
    const b = points[right];
    const width = b.x - a.x;
    if (!(width > 0)) return a.y;
    const t = (input - a.x) / width;
    const slope = (b.y - a.y) / width;
    var start = slope;
    var end = slope;
    if (right > 1) {
        const left = points[right - 2];
        start = tangent(slope, (a.y - left.y) / (a.x - left.x));
    }
    if (right + 1 < points.len) {
        const next = points[right + 1];
        end = tangent(slope, (next.y - b.y) / (next.x - b.x));
    }
    return a.y + (b.y - a.y) * t * t * (3 - 2 * t) +
        width * t * (1 - t) * ((1 - t) * start - t * end);
}

// Knot order is not checked: dragging within a crowded curve can legally
// produce coincident or crossed neighbours, which sample() tolerates.
fn finite(points: []const Point) bool {
    for (points) |p| {
        if (!std.math.isFinite(p.x) or !std.math.isFinite(p.y)) return false;
    }
    return true;
}

fn knots(points: ?[*]const Point, count: usize) ?[]const Point {
    if (count == 0) return @as([]const Point, &.{});
    const first = points orelse return null;
    if (count > (std.math.maxInt(usize) - @intFromPtr(first)) / @sizeOf(Point)) return null;
    const result = first[0..count];
    return if (finite(result)) result else null;
}

fn overlaps(a: usize, a_span: usize, b: usize, b_span: usize) bool {
    return a < b + b_span and b < a + a_span;
}

pub export fn sg_curve_sample(points: ?[*]const Point, count: usize, input: f64, result: ?*f64) i32 {
    const dest = result orelse return 1;
    const curve = knots(points, count) orelse return 1;
    dest.* = sample(curve, input);
    return 0;
}

pub export fn sg_curve_lut(
    points: ?[*]const Point,
    point_count: usize,
    counts: ?[*]const usize,
    curve_count: usize,
    out: ?[*]f32,
    out_count: usize,
) i32 {
    const lengths = counts orelse return 1;
    const dest = out orelse return 1;
    if (curve_count != curve_total or out_count != float_count) return 1;
    const all = knots(points, point_count) orelse return 1;
    const output = @intFromPtr(dest);
    const output_span = float_count * @sizeOf(f32);
    const length_start = @intFromPtr(lengths);
    const length_span = curve_total * @sizeOf(usize);
    if (output > std.math.maxInt(usize) - output_span or length_start > std.math.maxInt(usize) - length_span) return 1;
    if (overlaps(length_start, length_span, output, output_span)) return 1;
    if (all.len > 0 and overlaps(@intFromPtr(all.ptr), all.len * @sizeOf(Point), output, output_span)) return 1;

    var curves: [curve_total][]const Point = undefined;
    var offset: usize = 0;
    for (&curves, lengths[0..curve_total]) |*curve, length| {
        if (length > all.len - offset) return 1;
        curve.* = all[offset..][0..length];
        offset += length;
    }
    if (offset != all.len) return 1;

    for (0..entries) |i| {
        const x = @as(f64, @floatFromInt(i)) / (entries - 1);
        const y = sample(curves[1], if (curves[0].len == 0) x else sample(curves[0], x));
        for (curves[2..], 0..) |channel, c| dest[3 * i + c] = @floatCast(sample(channel, y));
    }
    return 0;
}

const linear = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 1, .y = 1 } };

fn value(points: []const Point, input: f64) !f64 {
    var result: f64 = undefined;
    try std.testing.expectEqual(0, sg_curve_sample(points.ptr, points.len, input, &result));
    return result;
}

test "linear curve is the identity and inputs outside the graph use endpoints" {
    for (0..256) |i| {
        const x = @as(f64, @floatFromInt(i)) / 255;
        try std.testing.expectApproxEqAbs(x, try value(&linear, x), 1e-14);
    }
    const lifted = [_]Point{ .{ .x = 0, .y = 0.25 }, .{ .x = 1, .y = 0.75 } };
    for ([_]f64{ -1, 0 }) |x| try std.testing.expectEqual(@as(f64, 0.25), try value(&lifted, x));
    for ([_]f64{ 1, 2, std.math.nan(f64) }) |x| try std.testing.expectEqual(@as(f64, 0.75), try value(&lifted, x));
    var result: f64 = undefined;
    try std.testing.expectEqual(0, sg_curve_sample(null, 0, 0, &result));
    try std.testing.expectEqual(@as(f64, 0), result);
    try std.testing.expectEqual(0, sg_curve_sample(null, 0, 0.5, &result));
    try std.testing.expectEqual(@as(f64, 1), result);
}

test "harmonic tangent gives exact segment midpoints" {
    // Segment slopes 0.5 and 1.5 share the tangent 2 * 0.5 * 1.5 / 2 = 0.75.
    const curve = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 0.5, .y = 0.25 }, .{ .x = 1, .y = 1 } };
    try std.testing.expectEqual(@as(f64, 0.109375), try value(&curve, 0.25));
    try std.testing.expectEqual(@as(f64, 0.25), try value(&curve, 0.5));
    try std.testing.expectEqual(@as(f64, 0.578125), try value(&curve, 0.75));
}

test "steep segment never reverses tones" {
    const curve = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 0.5, .y = 0.05 }, .{ .x = 0.51, .y = 0.95 }, .{ .x = 1, .y = 1 } };
    var previous: f64 = 0;
    for (0..1001) |i| {
        const y = try value(&curve, @as(f64, @floatFromInt(i)) / 1000);
        try std.testing.expect(y >= previous and y <= 1);
        previous = y;
    }
}

test "table keeps channel order and skips neutral regions" {
    const flat = [_]Point{
        .{ .x = 0, .y = 0 },    .{ .x = 1, .y = 1 },
        .{ .x = 0, .y = 0.25 }, .{ .x = 1, .y = 0.25 },
        .{ .x = 0, .y = 0.5 },  .{ .x = 1, .y = 0.5 },
        .{ .x = 0, .y = 0 },    .{ .x = 1, .y = 1 },
    };
    const lengths = [_]usize{ 0, 2, 2, 2, 2 };
    var table: [float_count]f32 = undefined;
    try std.testing.expectEqual(0, sg_curve_lut(&flat, flat.len, &lengths, lengths.len, &table, table.len));
    for (0..entries) |i| {
        try std.testing.expectEqualSlices(f32, &.{ 0.25, 0.5 }, table[3 * i ..][0..2]);
        try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(i)) / 1023, table[3 * i + 2], 0.000001);
    }
}

test "regions feed composite before the channel curves" {
    const regions = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 0.25, .y = 0.5 }, .{ .x = 1, .y = 1 } };
    const composite = [_]Point{ .{ .x = 0, .y = 0.125 }, .{ .x = 1, .y = 0.5 } };
    const red = [_]Point{ .{ .x = 0, .y = 1 }, .{ .x = 0.375, .y = 0.25 }, .{ .x = 1, .y = 0 } };
    const all = regions ++ composite ++ red ++ linear ++ linear;
    const lengths = [_]usize{ regions.len, composite.len, red.len, 2, 2 };
    var table: [float_count]f32 = undefined;
    try std.testing.expectEqual(0, sg_curve_lut(&all, all.len, &lengths, lengths.len, &table, table.len));
    for (0..entries) |i| {
        const x = @as(f64, @floatFromInt(i)) / 1023;
        const y = try value(&composite, try value(&regions, x));
        try std.testing.expectEqual(@as(f32, @floatCast(try value(&red, y))), table[3 * i]);
        try std.testing.expectEqual(@as(f32, @floatCast(try value(&linear, y))), table[3 * i + 1]);
    }
}

test "bad arguments leave output untouched" {
    var points = linear ++ linear ++ linear ++ linear;
    const lengths = [_]usize{ 0, 2, 2, 2, 2 };
    const short = [_]usize{ 0, 2, 2, 2, 1 };
    const long = [_]usize{ 0, 2, 2, 2, std.math.maxInt(usize) };
    var table: [float_count]f32 = undefined;
    @memset(&table, -1);
    var result: f64 = -1;
    try std.testing.expectEqual(1, sg_curve_sample(null, 2, 0.5, &result));
    try std.testing.expectEqual(1, sg_curve_sample(&points, 2, 0.5, null));
    try std.testing.expectEqual(1, sg_curve_lut(null, 8, &lengths, 5, &table, table.len));
    try std.testing.expectEqual(1, sg_curve_lut(&points, 8, null, 5, &table, table.len));
    try std.testing.expectEqual(1, sg_curve_lut(&points, 8, &lengths, 5, null, table.len));
    try std.testing.expectEqual(1, sg_curve_lut(&points, 8, &lengths, 4, &table, table.len));
    try std.testing.expectEqual(1, sg_curve_lut(&points, 8, &lengths, 5, &table, table.len - 1));
    try std.testing.expectEqual(1, sg_curve_lut(&points, 8, &short, 5, &table, table.len));
    try std.testing.expectEqual(1, sg_curve_lut(&points, 8, &long, 5, &table, table.len));
    points[1].y = std.math.nan(f64);
    try std.testing.expectEqual(1, sg_curve_sample(&points, 2, 0.5, &result));
    try std.testing.expectEqual(1, sg_curve_lut(&points, 8, &lengths, 5, &table, table.len));
    try std.testing.expectEqual(@as(f64, -1), result);
    for (table) |v| try std.testing.expectEqual(-1, v);
}
