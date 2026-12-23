const std = @import("std");

const lanes = 16;
const Bytes = @Vector(lanes, u8);
const Values = @Vector(lanes, i16);
const Squares = @Vector(lanes, i32);
const max_square = (4 * 255) * (4 * 255);

inline fn load(p: [*]const u8) Values {
    return @as(Bytes, p[0..lanes].*);
}

inline fn laplacian(p: [*]const u8, stride: usize) Values {
    const horizontal = load(p - 1) + load(p + 1);
    const vertical = load(p - stride) + load(p + stride);
    return horizontal + vertical - load(p) * @as(Values, @splat(4));
}

inline fn square(v: Values) Squares {
    const wide: Squares = v;
    return wide * wide;
}

inline fn edge(a: u8, b: u8) i64 {
    return @as(i64, a) - b;
}

/// Variance of the four-neighbour Laplacian, excluding the outermost pixels.
/// Rows may have padding. The last row only needs width bytes.
pub export fn sg_focus(pixels: ?[*]const u8, byte_count: usize, width: usize, height: usize, stride: usize, result: ?*f64) i32 {
    const p = pixels orelse return 1;
    const out = result orelse return 1;
    if (stride < width) return 1;
    if (width != 0 and height != 0) {
        if (byte_count < width or height - 1 > (byte_count - width) / stride) return 1;
        if (@intFromPtr(p) > std.math.maxInt(usize) - ((height - 1) * stride + width - 1)) return 1;
    }
    if (width <= 2 or height <= 2) {
        out.* = 0;
        return 0;
    }
    // The byte span check also bounds the number of interior pixels.
    const count = (width - 2) * (height - 2);
    if (count > std.math.maxInt(u64) / max_square) return 1;

    // Summed second differences telescope to the differences at either edge.
    // This leaves only the sum of squares to accumulate in the inner loop.
    var sum: i64 = 0;
    const bottom = (height - 1) * stride;
    for (1..width - 1) |x| {
        sum += edge(p[x], p[stride + x]) + edge(p[bottom + x], p[bottom - stride + x]);
    }

    var squared: u64 = 0;
    const blocks = (width - 2) / lanes;
    const tail = (width - 2) % lanes;
    const tail_mask = std.simd.iota(u8, lanes) >= @as(Bytes, @splat(@intCast(lanes - tail)));
    for (1..height - 1) |y| {
        const row = p + y * stride;
        sum += edge(row[0], row[1]) + edge(row[width - 1], row[width - 2]);
        if (blocks == 0) {
            for (1..width - 1) |x| {
                const value = edge(row[x - 1], row[x]) + edge(row[x + 1], row[x]) +
                    edge((row - stride)[x], row[x]) + edge((row + stride)[x], row[x]);
                squared += @intCast(value * value);
            }
            continue;
        }

        var block: usize = 0;
        while (block < blocks) {
            // At most 2048 full vectors and one masked tail fit in signed 32-bit lanes.
            const end = block + @min(blocks - block, 2048);
            var acc: Squares = @splat(0);
            while (block < end) : (block += 1) {
                acc += square(laplacian(row + 1 + block * lanes, stride));
            }
            if (block == blocks and tail != 0) {
                const last = laplacian(row + (width - 1 - lanes), stride);
                acc += square(@select(i16, tail_mask, last, @as(Values, @splat(0))));
            }
            squared += @intCast(@reduce(.Add, @as(@Vector(lanes, i64), acc)));
        }
    }
    const n: f64 = @floatFromInt(count);
    const mean = @as(f64, @floatFromInt(sum)) / n;
    out.* = @as(f64, @floatFromInt(squared)) / n - mean * mean;
    return 0;
}

fn checkReference(p: []const u8, width: usize, height: usize, stride: usize) !void {
    var sum: f64 = 0;
    var squared: f64 = 0;
    for (1..height - 1) |y| {
        for (1..width - 1) |x| {
            const i = y * stride + x;
            const value: f64 = @floatFromInt(@as(i32, p[i - 1]) + p[i + 1] + p[i - stride] + p[i + stride] - 4 * @as(i32, p[i]));
            sum += value;
            squared += value * value;
        }
    }
    const n: f64 = @floatFromInt((width - 2) * (height - 2));
    const expected = squared / n - (sum / n) * (sum / n);
    var actual: f64 = -1;
    try std.testing.expectEqual(0, sg_focus(p.ptr, p.len, width, height, stride, &actual));
    try std.testing.expectEqual(expected, actual);
}

test "reject null, short, invalid stride or overflowing spans without writing" {
    const p: [12]u8 = @splat(0);
    const max = std.math.maxInt(usize);
    var result: f64 = -1;
    try std.testing.expectEqual(1, sg_focus(null, p.len, 3, 3, 3, &result));
    try std.testing.expectEqual(1, sg_focus(&p, p.len, 3, 3, 3, null));
    try std.testing.expectEqual(1, sg_focus(&p, p.len, 3, 3, 2, &result));
    try std.testing.expectEqual(1, sg_focus(&p, 10, 3, 3, 4, &result));
    try std.testing.expectEqual(1, sg_focus(&p, 0, 1, 1, 1, &result));
    try std.testing.expectEqual(1, sg_focus(&p, max, 3, 3, max, &result));
    try std.testing.expectEqual(1, sg_focus(&p, max, 3, max, 3, &result));
    try std.testing.expectEqual(1, sg_focus(&p, max, 1, 2, max - 1, &result));
    if (@bitSizeOf(usize) == 64) {
        try std.testing.expectEqual(1, sg_focus(&p, max, 10_000_000, 10_000_000, 10_000_000, &result));
    }
    try std.testing.expectEqual(-1, result);
}

test "zero or one interior sample has no variance" {
    const p = [_]u8{ 255, 0, 63, 1, 255, 255, 40, 70, 0 };
    for (0..4) |width| {
        for (0..4) |height| {
            var result: f64 = -1;
            try std.testing.expectEqual(0, sg_focus(&p, width * height, width, height, width, &result));
            try std.testing.expectEqual(0, result);
        }
    }
}

test "constant and alternating frames produce known variance" {
    var p: [512 * 512]u8 = @splat(201);
    var result: f64 = -1;
    try std.testing.expectEqual(0, sg_focus(&p, p.len, 512, 512, 512, &result));
    try std.testing.expectEqual(0, result);
    for (&p, 0..) |*value, i| value.* = if ((i + i / 512) % 2 == 0) 255 else 0;
    try std.testing.expectEqual(0, sg_focus(&p, p.len, 512, 512, 512, &result));
    try std.testing.expectEqual(@as(f64, max_square), result);
}

test "match scalar reference on unaligned, padded and partial rows" {
    var p: [4096]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(19);
    prng.random().bytes(&p);
    for (3..89) |width| {
        for ([_]usize{ 3, 4, 13, 31 }) |height| {
            for ([_]usize{ 0, 1, 9 }) |padding| {
                const stride = width + padding;
                const count = (height - 1) * stride + width;
                try checkReference(p[1..][0..count], width, height, stride);
            }
        }
    }
}

test "maximal contrast at and beyond a vector accumulation boundary" {
    const widest = lanes * 2051 + 2;
    var p: [widest * 5]u8 = undefined;
    for ([_]usize{ lanes * 2048 + 2, lanes * 2049 + 1, widest }) |width| {
        for (&p, 0..) |*value, i| value.* = if ((i % width + i / width) % 2 == 0) 255 else 0;
        try checkReference(&p, width, 5, width);
    }
}
