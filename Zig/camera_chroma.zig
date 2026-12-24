//! Experimental chroma smoothing on unbalanced linear camera samples.
const std = @import("std");
const Pixel = [3]u16;
const Sum = @Vector(3, u32);

fn column(input: []const Pixel, width: usize, x: usize, first: usize, end: usize) Sum {
    var sum: Sum = @splat(0);
    for (first..end) |y| sum += input[y * width + x];
    return sum;
}

fn luminance(rgb: [3]f64, neutral: [3]f64) f64 {
    return 0.25 * rgb[0] / neutral[0] + 0.5 * rgb[1] / neutral[1] + 0.25 * rgb[2] / neutral[2];
}

fn quantize(value: f64) u16 {
    if (value >= 65535) return 65535;
    const lower: u16 = @intFromFloat(value);
    const fraction = value - @as(f64, @floatFromInt(lower));
    // Match numpy.rint at half-integer ties.
    return lower + @as(u16, @intFromBool(fraction > 0.5 or (fraction == 0.5 and lower % 2 == 1)));
}

fn validate(input: []const Pixel, output: []Pixel, width: usize, top: usize, neutral: [3]f64) !void {
    if (width == 0 or input.len == 0 or input.len % width != 0 or output.len % width != 0)
        return error.InvalidDimensions;
    const height = input.len / width;
    const rows = output.len / width;
    if (top > height or rows > height - top) return error.InvalidDimensions;
    for (neutral) |n| if (!(n > 0 and n <= 1) or !std.math.isFinite(65535 / n)) return error.InvalidNeutral;
    if (@max(neutral[0], neutral[1], neutral[2]) != 1) return error.InvalidNeutral;
}

const Triplet = @Vector(3, f64);

const ZrSample = struct {
    level: f64,
    detail: f64,
    chroma: Triplet,

    fn init(pixel: Pixel, neutral: Triplet) ZrSample {
        const raw: Triplet = @floatFromInt(@as(@Vector(3, u16), pixel));
        const rgb = raw / neutral;
        const level = (rgb[0] + 2 * rgb[1] + rgb[2]) / 4;
        return .{
            .level = level,
            .detail = rgb[0] / 8 + rgb[2] / 2,
            .chroma = (rgb - @as(Triplet, @splat(level))) / @as(Triplet, @splat(level + 64)),
        };
    }
};

/// Offline lossless ZR import. Work on white-scaled camera codes after
/// the lens correction. Two rows of halo suffice for both spatial scales.
pub fn zrDetail(input: []const Pixel, output: []Pixel, width: usize, top: usize, neutral: [3]f64) !void {
    try validate(input, output, width, top, neutral);
    for (neutral) |n| if (n < 0.001) return error.InvalidNeutral;
    const height = input.len / width;
    const allocator = std.heap.page_allocator;
    const scratch = try allocator.alloc(ZrSample, 5 * width);
    defer allocator.free(scratch);

    // Keep a rolling window of five white-balanced rows. Extend the
    // actual frame boundary by replicating its outermost samples.
    for (0..output.len / width + 4) |row| {
        const start = @min(height - 1, (top + row) -| 2) * width;
        for (scratch[row % 5 * width ..][0..width], input[start..][0..width]) |*dst, px|
            dst.* = ZrSample.init(px, neutral);
        if (row < 4) continue;
        const y = row - 4;
        var rows: [5][]const ZrSample = undefined;
        for (&rows, 0..) |*r, i| r.* = scratch[(y + i) % 5 * width ..][0..width];
        pixels: for (output[y * width ..][0..width], 0..) |*dst, x| {
            const pixel = input[(top + y) * width + x];
            dst.* = pixel;
            const codes: @Vector(3, u16) = pixel;
            const centre = rows[2][x];
            const floor = 1536;
            if (centre.level <= floor or @reduce(.Min, codes) == 0 or @reduce(.Max, codes) == 65535) continue;

            const taps = [5]f64{ 0, 1, 2, 1, 0 };
            var level: f64 = 0;
            var detail: f64 = 0;
            var fine: Triplet = @splat(0);
            var broad: Triplet = @splat(0);
            for (rows, 0..) |r, j| {
                for (taps, 0..) |tap, i| {
                    const sample = r[@min(width - 1, (x + i) -| 2)];
                    const w = tap * taps[j] / 16;
                    level += sample.level * w;
                    detail += sample.detail * w;
                    fine += sample.chroma * @as(Triplet, @splat(w));
                    broad += sample.chroma;
                }
            }
            // Transfer fine red and blue texture to brightness. Bound
            // the gain near sharp edges and fade it out in shadows.
            const k = centre.level + 64;
            const t = centre.detail / k - detail / (level + 64) + (centre.level - level) / (4 * (level + 64));
            const gain = t / @sqrt(1 + 128 * t * t);
            const weight = @min(1, (centre.level - floor) / floor);
            // Reduce high-frequency colour noise without losing as much
            // mid-frequency colour contrast as a single low-pass filter.
            const near = fine - centre.chroma;
            const far = broad / @as(Triplet, @splat(25)) - centre.chroma;
            const signal = @as(Triplet, @splat(centre.level)) + centre.chroma * @as(Triplet, @splat(k / 2));
            const change: [3]f64 = signal * @as(Triplet, @splat(gain)) + near * @as(Triplet, @splat(k / 2)) -
                far * @as(Triplet, @splat(3 * k / 16));
            var corrected: Pixel = undefined;
            for (&corrected, pixel, neutral, 0..) |*out, code, n, i| {
                const value = @as(f64, @floatFromInt(code)) + weight * n * change[i];
                if (!(value >= 1 and value <= 65534)) continue :pixels;
                out.* = quantize(value);
            }
            dst.* = corrected;
        }
    }
}

/// Filter a warped strip with a one-row halo. The four axial neighbours
/// together contribute at most half the chroma. Subtracting the balanced
/// luma difference preserves brightness detail before clipping and rounding.
pub fn cross(input: []const Pixel, output: []Pixel, width: usize, top: usize, neutral: [3]f64, green_detail: bool) !void {
    try validate(input, output, width, top, neutral);
    const wb: Triplet = neutral;
    for (output, top * width..) |*dst, i| {
        const pixel = input[i];
        const centre: Triplet = @floatFromInt(@as(@Vector(3, u16), pixel));
        const level = luminance(centre, neutral);
        // A small floor keeps the edge threshold useful in deep shadows.
        const threshold = 128 + 0.3 * level;
        var total: f64 = 4;
        var sum: Triplet = @splat(0);
        const x = i % width;
        const neighbours = [_]usize{
            if (x > 0) i - 1 else i,
            if (x + 1 < width) i + 1 else i,
            if (i >= width) i - width else i,
            if (i + width < input.len) i + width else i,
        };
        var colour_change: f64 = 0;
        for (neighbours) |index| {
            const other: Triplet = @floatFromInt(@as(@Vector(3, u16), input[index]));
            if (green_detail) {
                // Compare red and blue at matched green without dividing
                // by either pixel's green. Constant RGB ratios give zero.
                const diff = other * @as(Triplet, @splat(centre[1])) - centre * @as(Triplet, @splat(other[1]));
                colour_change = @max(colour_change, @reduce(.Max, @abs(diff)) / @max(1, centre[1] + other[1]));
            }
            const delta = other - centre;
            const chroma = delta / wb - @as(Triplet, @splat(luminance(delta, neutral)));
            const distance = @reduce(.Max, @abs(chroma)) / threshold;
            const weight = 1 / (1 + distance * distance);
            sum += chroma * @as(Triplet, @splat(weight));
            total += weight;
        }
        // Fade out over the last 5% to preserve clipped sensor channels
        // without a discontinuity at the final code.
        const strength = @min(1, (65535 - @reduce(.Max, centre)) / (0.05 * 65535));
        const result = centre + sum * @as(Triplet, @splat(strength / total)) * wb;
        inline for (0..3) |j| dst[j] = quantize(@max(0, result[j]));
        if (!green_detail) continue;

        // DHT green edges overshoot the neutral controls. Use the original
        // 3x3 binomial residual so the cross filter needs no extra halo.
        // Fade near black, strong colours and clipped neighbourhoods.
        const balanced = @as(Triplet, @floatFromInt(@as(@Vector(3, u16), dst.*))) / wb;
        const hi = @reduce(.Max, balanced);
        const lo = @reduce(.Min, balanced);
        if (lo > 256 and hi < 0.95 * 65535 and lo > hi * 0.25) {
            const weight = @min(1, 4 * lo / hi - 1) * @min(1, 9.5 - hi * (10.0 / 65535.0));
            var total_g: u32 = 0;
            var peak: u16 = 0;
            for ([_]usize{ neighbours[2], i, neighbours[3] }, [_]u32{ 1, 2, 1 }) |row, factor| {
                const left = if (x > 0) row - 1 else row;
                const right = if (x + 1 < width) row + 1 else row;
                total_g += factor * (@as(u32, input[left][1]) + 2 * @as(u32, input[row][1]) + input[right][1]);
                peak = @max(peak, input[left][1], input[row][1], input[right][1]);
            }
            const delta = @as(f64, @floatFromInt(total_g)) / 16 - centre[1];
            const contrast = delta / (128 + 0.25 * centre[1]);
            const gain = weight * @min(1, (lo - 256) / 256) * @min(1, @as(f64, @floatFromInt(65535 - peak)) / (0.05 * 65535));
            // Leave neutral pixels and constant-colour edges alone.
            // Allow four codes for rounding in either comparison.
            const limit = @max(0, @min((hi - lo - 4) * wb[1], 2 * (colour_change - 4)));
            const correction = gain * delta / (8 * (1 + contrast * contrast));
            const corrected = @as(f64, @floatFromInt(dst[1])) + std.math.clamp(correction, -limit, limit);
            const green = quantize(@max(0, corrected));
            if (green == dst[1]) continue;

            // Share half the relative change with red and blue. Leaving
            // them fixed can create colour fringes on high-contrast edges.
            const scale = 0.5 + 0.5 * @as(f64, @floatFromInt(green)) / @as(f64, @floatFromInt(dst[1]));
            inline for (.{ 0, 2 }) |j| dst[j] = quantize(@as(f64, @floatFromInt(dst[j])) * scale);
            dst[1] = green;
        }
    }
}

/// Write whole rows beginning at input row top into a separate buffer.
/// Include two rows of input above and below the output wherever available.
/// At frame edges the 5x5 mean uses only the available samples.
pub fn smooth(input: []const Pixel, output: []Pixel, width: usize, top: usize, neutral: [3]f64) !void {
    try validate(input, output, width, top, neutral);
    const height = input.len / width;
    const rows = output.len / width;
    for (top..top + rows) |y| {
        const first = y -| 2;
        const end = @min(y + 3, height);
        var sum: Sum = @splat(0);
        for (0..@min(2, width)) |x| sum += column(input, width, x, first, end);
        for (0..width) |x| {
            if (x >= 3) sum -= column(input, width, x - 3, first, end);
            if (x + 2 < width) sum += column(input, width, x + 2, first, end);
            const count: f64 = @floatFromInt((end - first) * (@min(width, x + 3) - (x -| 2)));
            const centre = input[y * width + x];
            var mean: [3]f64 = undefined;
            var current: [3]f64 = undefined;
            inline for (0..3) |i| {
                mean[i] = @as(f64, @floatFromInt(sum[i])) / count;
                current[i] = @floatFromInt(centre[i]);
            }
            const gain = (luminance(current, neutral) + 32) / (luminance(mean, neutral) + 32);
            for (&output[(y - top) * width + x], mean) |*v, m| v.* = quantize(m * gain);
        }
    }
}

const testing = std.testing;
const unity: [3]f64 = @splat(1);

test "partial windows and near-black regularization" {
    const input = [_]Pixel{ .{ 0, 0, 0 }, .{ 64, 64, 64 } };
    var out: [2]Pixel = undefined;
    try smooth(&input, &out, 2, 0, unity);
    try testing.expectEqual(Pixel{ 16, 16, 16 }, out[0]);
    try testing.expectEqual(Pixel{ 48, 48, 48 }, out[1]);
    try smooth(&input, &out, 1, 0, unity);
    try testing.expectEqual(Pixel{ 16, 16, 16 }, out[0]);
    try testing.expectEqual(2, quantize(2.5));
    try testing.expectEqual(4, quantize(3.5));
}

test "neutral weights and channel saturation" {
    const input = [_]Pixel{ .{ 128, 0, 0 }, .{ 0, 128, 0 } };
    var out: [2]Pixel = undefined;
    try smooth(&input, &out, 2, 0, .{ 0.5, 1, 1 });
    try testing.expectEqual(Pixel{ 64, 64, 0 }, out[0]);
    try testing.expectEqual(out[0], out[1]);
    try smooth(&.{ .{ 65535, 65535, 65535 }, .{ 65535, 0, 0 } }, &out, 2, 0, unity);
    try testing.expectEqual(65535, out[0][0]);
}

test "strip halos agree with the full frame" {
    const w = 7;
    var input: [w * 9]Pixel = undefined;
    for (&input, 0..) |*v, i| v.* = .{ @intCast(500 * i), @intCast(300 * i), @intCast(65000 - i * 700) };
    var full: [input.len]Pixel = undefined;
    var strips: [input.len]Pixel = undefined;
    inline for (.{ smooth, zrDetail }) |filter| {
        try filter(&input, &full, w, 0, unity);
        try filter(input[0 .. 5 * w], strips[0 .. 3 * w], w, 0, unity);
        try filter(input[w .. 8 * w], strips[3 * w .. 6 * w], w, 2, unity);
        try filter(input[4 * w ..], strips[6 * w ..], w, 2, unity);
        try testing.expectEqualSlices(Pixel, &full, &strips);
    }
}

test "reject invalid shape and camera neutral" {
    const input = [_]Pixel{.{ 0, 0, 0 }};
    var out: [1]Pixel = undefined;
    try testing.expectError(error.InvalidDimensions, smooth(&input, &out, 0, 0, unity));
    try testing.expectError(error.InvalidDimensions, smooth(&input, &out, 1, 1, unity));
    try testing.expectError(error.InvalidNeutral, smooth(&input, &out, 1, 0, .{ 1, 0, 1 }));
}

test "a constant-luminance impulse has a clipped 5x5 footprint" {
    var input: [36]Pixel = @splat(.{ 0, 5000, 0 });
    input[0] = .{ 10000, 0, 0 };
    var out: [36]Pixel = undefined;
    try smooth(&input, &out, 6, 0, unity);
    try testing.expectEqual(Pixel{ 1111, 4444, 0 }, out[0]); // 3x3
    try testing.expectEqual(Pixel{ 400, 4800, 0 }, out[2 * 6 + 2]);
    try testing.expectEqual(Pixel{ 0, 5000, 0 }, out[2 * 6 + 3]);
    try testing.expectEqual(Pixel{ 0, 5000, 0 }, out[35]);
}

test "cross preserves balanced brightness detail and the sensor ceiling" {
    const input = [_]Pixel{ .{ 0, 0, 0 }, .{ 100, 200, 150 }, .{ 200, 400, 300 } };
    var out: [3]Pixel = undefined;
    try cross(&input, &out, 1, 0, .{ 0.5, 1, 0.75 }, false);
    try testing.expectEqualSlices(Pixel, &input, &out);
    const clipped = [_]Pixel{ .{ 65535, 64000, 60000 }, .{ 64000, 64000, 64000 }, .{ 65534, 64000, 60000 } };
    try cross(&clipped, &out, 3, 0, unity, false);
    try testing.expectEqual(clipped[0], out[0]);
    try testing.expectEqual(clipped[2], out[2]);
}

test "cross uses axial neighbours and respects coloured edges" {
    var input: [9]Pixel = @splat(.{ 1000, 1000, 1000 });
    input[0] = .{ 3000, 0, 0 };
    input[4] = .{ 1100, 950, 1000 };
    var out: [9]Pixel = undefined;
    try cross(&input, &out, 3, 0, unity, false);
    try testing.expectEqual(Pixel{ 1051, 974, 1000 }, out[4]);
    input[4] = .{ 3000, 0, 1000 };
    try cross(&input, &out, 3, 0, unity, false);
    try testing.expect(out[4][0] > 2900);
    var strip: [3]Pixel = undefined;
    try cross(input[0..6], &strip, 3, 0, unity, false);
    try testing.expectEqualSlices(Pixel, out[0..3], &strip);
    try cross(input[3..], &strip, 3, 1, unity, false);
    try testing.expectEqualSlices(Pixel, out[6..], &strip);
}

test "green detail damps a nonneutral impulse with the same strip halo" {
    var input: [9]Pixel = @splat(.{ 9000, 10000, 9000 });
    input[4] = .{ 11000, 12000, 11000 };
    var out: [9]Pixel = undefined;
    try cross(&input, &out, 3, 0, unity, false);
    try testing.expectEqualSlices(Pixel, &input, &out);
    try cross(&input, &out, 3, 0, unity, true);
    try testing.expectEqual(Pixel{ 10930, 11848, 10930 }, out[4]);
    var strip: [3]Pixel = undefined;
    try cross(&input, &strip, 3, 1, unity, true);
    try testing.expectEqualSlices(Pixel, out[3..6], &strip);
    try cross(input[3..], &strip, 3, 1, unity, true);
    try testing.expectEqualSlices(Pixel, out[6..], &strip);

    // A clipped diagonal is outside the cross, but protects the whole
    // green neighbourhood from changes near highlight recovery.
    input[0][1] = 65535;
    try cross(&input, &out, 3, 0, unity, true);
    try testing.expectEqual(input[4], out[4]);
}

test "green detail leaves deep shadows and saturated colours alone" {
    const input = [_]Pixel{ .{ 200, 200, 200 }, .{ 500, 10000, 10000 }, .{ 64000, 64000, 64000 } };
    var before: [3]Pixel = undefined;
    var after: [3]Pixel = undefined;
    try cross(&input, &before, 3, 0, unity, false);
    try cross(&input, &after, 3, 0, unity, true);
    try testing.expectEqualSlices(Pixel, &before, &after);
}

test "green detail leaves balanced ramps, steps and impulses neutral" {
    const wb = [3]f64{ 0.439, 1, 0.615 };
    var input: [9 * 9]Pixel = undefined;
    for (0..3) |pattern| {
        for (&input, 0..) |*pixel, i| {
            const x = i % 9;
            const level: f64 = switch (pattern) {
                0 => @floatFromInt(10001 + 1173 * x),
                1 => if (x < 4) 10001 else 20003,
                else => if (i == 40) 20003 else 10001,
            };
            for (wb, 0..) |weight, c| pixel[c] = quantize(level * weight);
        }
        var before: [input.len]Pixel = undefined;
        var after: [input.len]Pixel = undefined;
        try cross(&input, &before, 9, 0, wb, false);
        try cross(&input, &after, 9, 0, wb, true);
        try testing.expectEqualSlices(Pixel, &before, &after);
    }
}

test "green detail preserves a coloured brightness step" {
    const input = [_]Pixel{ .{ 8000, 10000, 6000 }, .{ 8000, 10000, 6000 }, .{ 16000, 20000, 12000 }, .{ 16000, 20000, 12000 } };
    var before: [input.len]Pixel = undefined;
    var after: [input.len]Pixel = undefined;
    try cross(&input, &before, input.len, 0, unity, false);
    try cross(&input, &after, input.len, 0, unity, true);
    try testing.expectEqualSlices(Pixel, &before, &after);
}

test "ZR detail preserves flat colours, shadow codes and endpoints" {
    var input: [25]Pixel = @splat(.{ 5600, 11000, 3890 });
    var out: [25]Pixel = undefined;
    try zrDetail(&input, &out, 5, 0, .{ 0.45, 1, 0.63 });
    try testing.expectEqualSlices(Pixel, &input, &out);
    for ([_]Pixel{ .{ 1536, 1536, 1536 }, .{ 0, 15000, 8000 }, .{ 65000, 65535, 50000 }, .{ 65534, 65534, 65534 } }) |pixel| {
        input[12] = pixel;
        try zrDetail(&input, &out, 5, 0, unity);
        try testing.expectEqual(pixel, out[12]);
    }
    try testing.expectError(error.InvalidNeutral, zrDetail(&input, &out, 5, 0, .{ 1, 0.0001, 1 }));
    try testing.expectError(error.InvalidDimensions, zrDetail(&input, &out, 5, 1, unity));
}

test "ZR detail restores neutral texture and bounds the gain on steps" {
    var input: [25]Pixel = @splat(.{ 8000, 8000, 8000 });
    var out: [25]Pixel = undefined;
    input[12] = .{ 16000, 16000, 16000 };
    try zrDetail(&input, &out, 5, 0, unity);
    const v = out[12][0];
    try testing.expect(v > 16000 and v < 17600);
    try testing.expectEqual(Pixel{ v, v, v }, out[12]);
    try testing.expect(out[11][0] < 8000);
    try zrDetail(input[12..13], out[0..1], 1, 0, unity);
    try testing.expectEqual(input[12], out[0]);
}

test "ZR detail distinguishes red and blue texture at equal camera luminance" {
    var input: [25]Pixel = @splat(.{ 8000, 8000, 8000 });
    var out: [25]Pixel = undefined;
    // Only the broad correction sees this corner.
    input[0] = .{ 12000, 8000, 4000 };
    try zrDetail(&input, &out, 5, 0, unity);
    try testing.expectEqual(Pixel{ 7970, 8000, 8030 }, out[12]);

    input[0] = input[12];
    input[12] = .{ 12000, 8000, 4000 };
    try zrDetail(&input, &out, 5, 0, unity);
    try testing.expect(out[12][1] < 8000 and out[12][0] - out[12][2] < 8000);
    input[12] = .{ 4000, 8000, 12000 };
    try zrDetail(&input, &out, 5, 0, unity);
    try testing.expect(out[12][1] > 8000 and out[12][2] - out[12][0] < 8000);
}
