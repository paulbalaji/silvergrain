//! Offline Highlights/Shadows experiment. No production renderer imports this module.
const std = @import("std");

const Moments = @Vector(2, f64);

// The mean and variance of sqrt(Y) give an edge-aware base in a roughly
// perceptual domain. Keep the original sample for detail and for black.
fn tone(y: f32, mean: f64, variance: f64, highlights: f64, shadows: f64) f32 {
    if (y == 0) return 0;
    const value: f64 = y;
    const lightness = @sqrt(value);
    // A uniform window uses its mean. On a high-contrast boundary move
    // back towards the centre sample to limit halos.
    const base = lightness + (mean - lightness) / (1 + 8 * variance);
    // Give highlights one stop of range at white. Shadows get up to
    // two stops, tapering to zero at white. The shadow mask halves
    // at one eighth of full luminance. Apply gain to the original detail.
    const level = base * base;
    const shadow_weight = 1 / (1 + 64 * level * level);
    const gain = @exp2(highlights * level + 2 * shadows * (1 - value) * shadow_weight);
    // A soft shoulder avoids a new hard clipping boundary on positive edits.
    const result = if (gain > 1)
        value * gain / (1 + value * (gain - 1))
    else
        value * gain;
    return @floatCast(std.math.clamp(result, 0, 1));
}

fn update(columns: []Moments, row: []const f32, sign: f64) void {
    for (columns, row) |*column, y| {
        column.* += Moments{ sign * @sqrt(@as(f64, y)), sign * y };
    }
}

/// Contiguous linear luminance in [0,1], controls in [-100,100]. Updates
/// in place on success. Invalid input or allocation failure leaves Y intact.
pub export fn sg_local_tone(data: ?[*]f32, width: usize, height: usize, highlights: f32, shadows: f32) i32 {
    @setFloatMode(.strict);
    const ptr = data orelse return 1;
    const count = std.math.mul(usize, width, height) catch return 1;
    if (count == 0 or count > std.math.maxInt(usize) / @sizeOf(Moments)) return 1;
    if (!(@abs(highlights) <= 100 and @abs(shadows) <= 100)) return 1;
    const source = ptr[0..count];
    for (source) |y| if (!(y >= 0 and y <= 1)) return 1;
    if (highlights == 0 and shadows == 0) return 0;

    // One sliding box over both moments. Clip the footprint at the frame
    // boundary and divide by the exact number of contributing pixels.
    const allocator = std.heap.page_allocator;
    const columns = allocator.alloc(Moments, width) catch return 1;
    defer allocator.free(columns);
    @memset(columns, @splat(0));
    const output = allocator.alloc(f32, count) catch return 1;
    defer allocator.free(output);
    const radius = @min(width, height) / 10;
    for (0..radius) |y| update(columns, source[y * width ..][0..width], 1);
    for (0..height) |y| {
        if (y > radius) update(columns, source[(y - radius - 1) * width ..][0..width], -1);
        if (y + radius < height) update(columns, source[(y + radius) * width ..][0..width], 1);
        const rows = @min(height, y + radius + 1) - (y -| radius);
        var sum: Moments = @splat(0);
        for (columns[0..radius]) |column| sum += column;
        for (0..width) |x| {
            if (x > radius) sum -= columns[x - radius - 1];
            if (x + radius < width) sum += columns[x + radius];
            const cols = @min(width, x + radius + 1) - (x -| radius);
            const n: f64 = @floatFromInt(rows * cols);
            const mean = sum[0] / n;
            const variance = @max(0, sum[1] / n - mean * mean);
            const i = y * width + x;
            output[i] = tone(source[i], mean, variance, @as(f64, highlights) / 100, @as(f64, shadows) / 100);
        }
    }
    @memcpy(source, output);
    return 0;
}

const testing = std.testing;

test "invalid data and controls leave the entire buffer alone" {
    var y = [_]f32{ 0.1, 0.25, 1, 0.75 };
    const original = y;
    try testing.expectEqual(0, sg_local_tone(&y, 2, 2, 0, 0));
    try testing.expectEqualSlices(f32, &original, &y);
    try testing.expectEqual(1, sg_local_tone(null, 2, 2, 0, 0));
    try testing.expectEqual(1, sg_local_tone(&y, 0, 2, 30, 20));
    try testing.expectEqual(1, sg_local_tone(&y, std.math.maxInt(usize), 2, 30, 20));
    try testing.expectEqual(1, sg_local_tone(&y, 2, 2, -101, 20));
    try testing.expectEqual(1, sg_local_tone(&y, 2, 2, 30, std.math.nan(f32)));
    try testing.expectEqualSlices(f32, &original, &y);
    for ([_]f32{ -0.1, 1.01, std.math.nan(f32), std.math.inf(f32) }) |invalid| {
        y[3] = invalid;
        try testing.expectEqual(1, sg_local_tone(&y, 2, 2, -50, 20));
        try testing.expectEqualSlices(f32, original[0..3], y[0..3]);
    }
}

test "extreme controls preserve black and monotonicity on a single row" {
    for ([_]f32{ -100, 0, 100 }) |h| {
        for ([_]f32{ -100, 0, 100 }) |s| {
            var y: [257]f32 = undefined;
            for (&y, 0..) |*v, i| v.* = @as(f32, @floatFromInt(i)) / 256;
            try testing.expectEqual(0, sg_local_tone(&y, y.len, 1, h, s));
            try testing.expectEqual(0, y[0]);
            for (y[1..], y[0..256]) |v, prev| try testing.expect(v >= prev and v <= 1);
            if (h >= 0) try testing.expectEqual(1, y[256]);
        }
    }
}

test "all borders of a constant field match its centre" {
    var y: [43 * 29]f32 = @splat(0.18);
    try testing.expectEqual(0, sg_local_tone(&y, 43, 29, -50, 0));
    try testing.expect(y[0] > 0 and y[0] < 0.18);
    for (y) |v| try testing.expectApproxEqAbs(y[0], v, 1e-6);
}

fn patchCentre(comptime size: usize, field: f32, h: f32, s: f32) !f32 {
    var y: [size * size]f32 = @splat(field);
    const start = size / 2 - size / 20;
    for (start..size - start) |row| @memset(y[row * size + start ..][0 .. size - 2 * start], 0.36);
    try testing.expectEqual(0, sg_local_tone(&y, size, size, h, s));
    return y[(size / 2) * size + size / 2];
}

test "a surround changes the patch in the same direction at two scales" {
    for ([_][2]f32{ .{ -50, 0 }, .{ 0, 50 } }) |controls| {
        const h, const s = controls;
        const dark = try patchCentre(80, 0, h, s);
        const light = try patchCentre(80, 1, h, s);
        try testing.expect(dark > light);
        if (h < 0) try testing.expect(dark < 0.36);
        if (s > 0) try testing.expect(light > 0.36);
        try testing.expectApproxEqAbs(dark, try patchCentre(160, 0, h, s), 0.005);
        try testing.expectApproxEqAbs(light, try patchCentre(160, 1, h, s), 0.005);
    }
}

test "strong edges reduce the influence of the window mean" {
    const flat = tone(0.36, 0.6, 0, -0.5, 0);
    const edge = tone(0.36, 0.8, 0.04, -0.5, 0);
    const unweighted = tone(0.36, 0.8, 0, -0.5, 0);
    try testing.expect(unweighted < edge and edge < flat);
}

test "sliding statistics match direct windows at borders and in the interior" {
    const width = 27;
    const height = 21;
    const radius = 2;
    var values: [width * height]f32 = undefined;
    for (&values, 0..) |*v, i| v.* = @as(f32, @floatFromInt(i % 17)) / 16;
    const input = values;
    try testing.expectEqual(0, sg_local_tone(&values, width, height, -50, 50));
    for (values, 0..) |v, i| {
        const x = i % width;
        const y = i / width;
        var sum: f64 = 0;
        var squares: f64 = 0;
        var count: f64 = 0;
        for (y -| radius..@min(height, y + radius + 1)) |row| {
            for (x -| radius..@min(width, x + radius + 1)) |col| {
                const value: f64 = input[row * width + col];
                sum += @sqrt(value);
                squares += value;
                count += 1;
            }
        }
        const mean = sum / count;
        const expected = tone(input[i], mean, squares / count - mean * mean, -0.5, 0.5);
        try testing.expectApproxEqAbs(expected, v, 1e-6);
    }
}
