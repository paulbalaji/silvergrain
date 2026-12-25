//! Two separable 33-pixel box means over a caller-supplied reflected halo.
const std = @import("std");
pub const Pair = @Vector(2, f64);
pub const radius = 32;
const side = radius + 1;
const divisor: Pair = @splat(side);

/// Pack the valid rectangle at the front of the padded strip.
pub fn smooth(padded: []Pair, stride: usize) void {
    std.debug.assert(stride > 2 * radius and padded.len % stride == 0);
    var rows = padded.len / stride;
    std.debug.assert(rows > 2 * radius);
    var width = stride;
    for (0..2) |_| {
        // Column prefixes. Read them bottom-up so each earlier prefix
        // survives until its last use in a vertical difference.
        for (width..rows * width) |i| padded[i] += padded[i - width];
        var y = rows;
        while (y > radius) {
            y -= 1;
            const row = padded[y * width ..][0..width];
            var sum: Pair = @splat(0);
            for (row, 0..) |*v, x| {
                const above = if (y == radius) @as(Pair, @splat(0)) else padded[(y - side) * width + x];
                sum += (v.* - above) / divisor;
                v.* = sum;
            }
        }

        // The row prefixes start 32 rows ahead of the compact output.
        rows -= radius;
        const next = width - radius;
        for (0..rows) |r| {
            const row = padded[(r + radius) * width ..][0..width];
            const out = padded[r * next ..][0..next];
            out[0] = row[radius] / divisor;
            for (out[1..], row[side..], row[0 .. width - side]) |*v, right, left| v.* = (right - left) / divisor;
        }
        width = next;
    }
}

test "monochrome box means preserve a constant and pack the triangular impulse response" {
    const width = 69;
    var pixels: [width * 67]Pair = @splat(.{ 7, 0 });
    // Scale by the four divisors so every expected weight is integral.
    pixels[34 * width + 33][1] = 33 * 33 * 33 * 33;
    pixels[0][1] = 33 * 33 * 33 * 33;
    smooth(&pixels, width);
    for (0..3) |y| for (0..5) |x| {
        const dx = @max(x, 1) - @min(x, 1);
        const weight = (33 - dx) * (31 + y) + @as(usize, @intFromBool(x == 0 and y == 0));
        try std.testing.expectEqual(Pair{ 7, @floatFromInt(weight) }, pixels[5 * y + x]);
    };
}
