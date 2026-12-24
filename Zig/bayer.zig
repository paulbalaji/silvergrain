//! Offline demosaic for unrotated 14-bit RGGB active areas.
//! Green reconstruction follows Malvar, He and Cutler, "High-Quality Linear Interpolation for
//! Demosaicing of Bayer-Patterned Color Images" (ICASSP 2004).
const std = @import("std");

const Levels = struct { black: comptime_int, white: comptime_int = 16383 };
const q3_levels = Levels{ .black = 512 };
const zr_levels = Levels{ .black = 1008 };
const gr3_levels = Levels{ .black = 64, .white = 16314 };

// Reflect about the outermost sample to preserve Bayer phase.
fn neighbors(i: usize, size: usize) [5]usize {
    if (size == 2) return .{ i, 1 - i, i, 1 - i, i };
    const right = size - 1 - i;
    return .{
        if (i < 2) 2 - i else i - 2,
        if (i == 0) 1 else i - 1,
        i,
        if (right == 0) i - 1 else i + 1,
        if (right < 2) size - 3 + right else i + 2,
    };
}

// The filters sum to 16. Subtract black and round once, after interpolation.
fn scale(comptime levels: Levels, value: i32) u16 {
    const span = 16 * (levels.white - levels.black);
    const signal: i64 = std.math.clamp(value - 16 * levels.black, 0, span);
    return @intCast(@divTrunc(signal * 65535 + span / 2, span));
}

/// Raw and camera RGB must be disjoint and hold exactly width × height pixels.
/// Reject defect markers until the decoder handles FixBadPixels.
pub fn demosaic(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    return interpolate(q3_levels, raw, width, height, output, neutral);
}

pub fn zr(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    return interpolate(zr_levels, raw, width, height, output, neutral);
}

pub fn gr3(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    return interpolate(gr3_levels, raw, width, height, output, neutral);
}

fn interpolate(comptime levels: Levels, raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    if (width < 2 or height < 2 or raw.len != output.len or
        raw.len % width != 0 or raw.len / width != height) return error.InvalidDimensions;
    // All supported layouts normalize camera neutral to green.
    if (neutral[1] != 1) return error.InvalidNeutral;
    for (neutral) |v| if (!(v >= 0.001 and v <= 1)) return error.InvalidNeutral;
    const src = @intFromPtr(raw.ptr);
    const dst = @intFromPtr(output.ptr);
    const overlaps = if (src <= dst)
        dst - src < std.mem.sliceAsBytes(raw).len
    else
        src - dst < std.mem.sliceAsBytes(output).len;
    if (overlaps) return error.OverlappingBuffers;
    for (raw) |sample| if (sample == 0 or sample > levels.white) return error.InvalidSample;

    for (0..height) |y| {
        var rows: [5][]const u16 = undefined;
        for (neighbors(y, height), &rows) |j, *row| row.* = raw[j * width ..][0..width];
        for (0..width) |x| {
            const left2, const left, _, const right, const right2 = neighbors(x, width);
            const c: i32 = rows[2][x];
            const measured = scale(levels, 16 * c);
            const pixel = &output[y * width + x];
            if ((x ^ y) & 1 == 0) {
                const h = Axis.init(rows[2][left], rows[2][right], rows[2][left2] + rows[2][right2]);
                const v = Axis.init(rows[1][x], rows[3][x], rows[0][x] + rows[4][x]);
                const interior = x >= 2 and y >= 2 and x + 2 < width and y + 2 < height;
                const green = greenEstimate(levels, c, if (y & 1 == 0) neutral[0] else neutral[2], h, v, interior);
                pixel.* = if (y & 1 == 0) .{ measured, green, 0 } else .{ 0, green, measured };
            } else {
                pixel.* = .{ 0, measured, 0 };
            }
        }
    }

    // Interpolate R-G and B-G in white-balanced units. Only the green
    // difference changes scale, leaving every measured channel untouched.
    for (0..height) |y| {
        const ys = neighbors(y, height);
        const above = ys[1] * width;
        const below = ys[3] * width;
        const mid = y * width;
        const row: usize = if (y & 1 == 0) 0 else 2;
        for (0..width) |x| {
            const xs = neighbors(x, width);
            const l = xs[1];
            const r = xs[3];
            const pixel = &output[mid + x];
            if ((x ^ y) & 1 == 0) {
                pixel[2 - row] = diagonal(levels, output, neutral, pixel.*, 2 - row, .{
                    above + l, above + r, below + l, below + r,
                });
            } else {
                pixel[row] = quantize(average(levels, output, neutral, pixel[1], row, .{ mid + l, mid + r }));
                pixel[2 - row] = quantize(average(levels, output, neutral, pixel[1], 2 - row, .{ above + x, below + x }));
            }
        }
    }
}

// Use the symmetric Malvar estimate near borders, at saturation and when
// the directional difference is consistent with sensor noise. Otherwise
// favour the smoother axis, comparing gradients in the measured channel.
const Axis = struct {
    greens: i32,
    far: i32,
    gradient: u32,

    fn init(a: i32, b: i32, far: i32) Axis {
        return .{ .greens = a + b, .far = far, .gradient = @abs(a - b) };
    }
};

fn greenEstimate(comptime levels: Levels, c: i32, n: f64, h: Axis, v: Axis, interior: bool) u16 {
    const base = 8 * c + 4 * (h.greens + v.greens) - 2 * (h.far + v.far);
    if (!interior or c == levels.white) return scale(levels, base);
    const h2: f64 = @floatFromInt(2 * c - h.far);
    const v2: f64 = @floatFromInt(2 * c - v.far);
    const dh = @as(f64, @floatFromInt(h.gradient)) * n + @abs(h2);
    const dv = @as(f64, @floatFromInt(v.gradient)) * n + @abs(v2);
    const green_sum: f64 = @floatFromInt(@max(0, h.greens + v.greens - 4 * levels.black));
    const colour_sum: f64 = @floatFromInt(@max(0, 4 * c + h.far + v.far - 8 * levels.black));
    const noise = @sqrt(4 + green_sum * n * n + colour_sum);
    const excess = @abs(dh - dv) - 3 * noise;
    if (excess <= 0) return scale(levels, base);

    const weight = excess / (dh + dv);
    const pair: f64 = @floatFromInt(if (dh < dv) h.greens else v.greens);
    const correction = if (dh < dv) h2 else v2;
    // The colour samples sit twice as far away as the green pair.
    // A smooth quadratic therefore needs one quarter of their curvature.
    // At a sharp step, blend back to the half-curvature edge estimate
    // using the Michelson contrast on the perpendicular axis.
    const across = if (dh < dv) v else h;
    const signal = @as(f64, @floatFromInt(@max(1, across.greens - 2 * levels.black)));
    const contrast = @min(1, @as(f64, @floatFromInt(across.gradient)) / signal);
    const directional = 8 * pair + 2 * (1 + contrast) * correction / n;
    const blended = (1 - weight) * @as(f64, @floatFromInt(base)) + weight * directional;
    return scale(levels, @intFromFloat(@round(std.math.clamp(blended, 0, 16 * levels.white))));
}

fn jump(a: [3]u16, b: [3]u16, c: usize, scale_g: f64) f64 {
    const colour: f64 = @floatFromInt(@as(i32, a[c]) - b[c]);
    const green: f64 = @floatFromInt(@as(i32, a[1]) - b[1]);
    return @abs(colour - scale_g * green);
}

// At a red or blue site, prefer the diagonal with the smaller change in
// white-balanced chroma. Leave clipped centres and low-contrast pairs alone.
fn diagonal(comptime levels: Levels, rgb: []const [3]u16, neutral: [3]f64, centre: [3]u16, c: usize, indices: [4]usize) u16 {
    const nw, const ne, const sw, const se = indices;
    const a = jump(rgb[nw], rgb[se], c, neutral[c]);
    const b = jump(rgb[ne], rgb[sw], c, neutral[c]);
    if (a != b and centre[2 - c] < 65535) {
        // Approximate shot noise in scaled camera codes. Use a four-code
        // floor and steer only on jumps beyond three estimated deviations.
        const signal: f64 = @floatFromInt(@as(u32, rgb[nw][c]) + rgb[ne][c] + rgb[sw][c] + rgb[se][c]);
        const noise = @sqrt(16 + signal * (65535.0 / @as(f64, levels.white - levels.black)) * (1 + neutral[c]) / 2);
        const wa = noise + @max(0, b - 3 * noise);
        const wb = noise + @max(0, a - 3 * noise);
        if (wa != wb) {
            const first = average(levels, rgb, neutral, centre[1], c, .{ nw, se });
            const second = average(levels, rgb, neutral, centre[1], c, .{ ne, sw });
            return quantize((wa * first + wb * second) / (wa + wb));
        }
    }
    const base = average(levels, rgb, neutral, centre[1], c, indices);
    if (centre[2 - c] == 65535) return quantize(base);
    const first = slopeCorrection(levels, rgb[nw], rgb[se], centre[1], c, neutral[c]);
    const second = slopeCorrection(levels, rgb[ne], rgb[sw], centre[1], c, neutral[c]);
    return quantize(base + (first + second) / 2);
}

// In scaled camera codes the three-sigma test is a comparison of
// integer products. The largest product is 65535² × 16250.
inline fn excessEnergy(comptime levels: Levels, a: u16, b: u16) i64 {
    const delta: i64 = @as(i32, b) - a;
    const sum: i64 = @as(i32, a) + b;
    return delta * delta * (levels.white - levels.black) - 9 * (16 * (levels.white - levels.black) + 65535 * sum);
}

// The usual colour-difference estimate fixes the colour versus green slope
// at the camera neutral. On a resolved edge, blend toward the observed
// slope only when the channels move together and green is bracketed.
// The target lies between the two measured colours.
inline fn slopeCorrection(comptime levels: Levels, a: [3]u16, b: [3]u16, green: i32, c: usize, n: f64) f64 {
    if (@min(excessEnergy(levels, a[1], b[1]), excessEnergy(levels, a[c], b[c])) <= 0) return 0;
    if ((a[1] < b[1]) != (a[c] < b[c]) or @min(a[c], b[c], a[1], b[1]) == 0 or @max(a[c], b[c], a[1], b[1]) == 65535 or
        green < @min(a[1], b[1]) or green > @max(a[1], b[1])) return 0;
    const scale16 = 65535.0 / @as(f64, levels.white - levels.black);
    const dg: f64 = @floatFromInt(@as(i32, b[1]) - a[1]);
    const dc: f64 = @floatFromInt(@as(i32, b[c]) - a[c]);
    const sum: f64 = @floatFromInt(@as(i32, a[1]) + b[1]);
    const variance = 16 + sum * scale16;
    const colour_sum: f64 = @floatFromInt(@as(i32, a[c]) + b[c]);
    const colour_variance = 16 + colour_sum * scale16;
    // Use the weaker channel for the blend.
    const strength = @min(@abs(dg) / @sqrt(variance), @abs(dc) / @sqrt(colour_variance));
    const offset = @as(f64, @floatFromInt(green)) - sum / 2;
    return (1 - 3 / strength) * (dc / dg - n) * offset;
}

fn quantize(value: f64) u16 {
    return @intFromFloat(@round(std.math.clamp(value, 0, 65535)));
}

inline fn average(comptime levels: Levels, rgb: []const [3]u16, neutral: [3]f64, green: i32, channel: usize, indices: anytype) f64 {
    var sum: f64 = 0;
    inline for (indices) |i| {
        const delta: f64 = @floatFromInt(green - rgb[i][1]);
        sum += @as(f64, @floatFromInt(rgb[i][channel])) + neutral[channel] * delta;
    }
    if (indices.len == 2) return sum / 2 + slopeCorrection(levels, rgb[indices[0]], rgb[indices[1]], green, channel, neutral[channel]);
    return sum / indices.len;
}

const testing = std.testing;
const test_neutral = [3]f64{ 0.5, 1, 0.625 };

test "flat RGGB colour extends through mirrored borders and the smallest tile" {
    const tile = [_]u16{ 1024, 8192, 8192, 15000 };
    var raw: [6 * 5]u16 = undefined;
    for (&raw, 0..) |*sample, i| sample.* = tile[(i / 6 % 2) * 2 + i % 2];
    var rgb: [raw.len][3]u16 = undefined;
    try demosaic(&raw, 6, 5, &rgb, test_neutral);
    const expected = [3]u16{ 2114, 31712, 59824 };
    for (rgb) |pixel| try testing.expectEqual(expected, pixel);
    try demosaic(&tile, 2, 2, rgb[0..4], test_neutral);
    for (rgb[0..4]) |pixel| try testing.expectEqual(expected, pixel);
}

test "measured sites, directional green-site estimates and clipped corners" {
    const raw = [_]u16{ 1, 513, 1012, 2400, 16383, 700, 540, 8192, 1234 };
    var rgb: [9][3]u16 = undefined;
    try demosaic(&raw, 3, 3, &rgb, test_neutral);
    const expected = [_][3]u16{
        .{ 0, 2300, 60678 },    .{ 158, 4, 59243 },      .{ 2065, 1205, 59993 },
        .{ 0, 7796, 64113 },    .{ 1290, 10072, 65535 }, .{ 0, 776, 59725 },
        .{ 116, 19594, 65535 }, .{ 8209, 31712, 65535 }, .{ 2981, 17190, 65535 },
    };
    try testing.expectEqual(expected, rgb);
}

test "invalid dimensions, overlapping storage and invalid samples leave output intact" {
    var raw = [_]u16{ 512, 512, 512, 512 };
    var rgb: [4][3]u16 = @splat(@splat(1000));
    const original = rgb;
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, 1, 4, &rgb, test_neutral));
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, 0, 0, &rgb, test_neutral));
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, std.math.maxInt(usize), 2, &rgb, test_neutral));
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, 2, 2, rgb[0..3], test_neutral));
    try testing.expectError(error.OverlappingBuffers, demosaic(std.mem.bytesAsSlice(u16, std.mem.asBytes(&rgb))[1..5], 2, 2, &rgb, test_neutral));
    try testing.expectError(error.InvalidNeutral, demosaic(&raw, 2, 2, &rgb, .{ 0.5, 0.5, 1 }));
    try testing.expectError(error.InvalidNeutral, demosaic(&raw, 2, 2, &rgb, .{ 0, 1, 1 }));
    try testing.expectError(error.InvalidNeutral, demosaic(&raw, 2, 2, &rgb, .{ 0.0001, 1, 1 }));
    for ([_]u16{ 0, 16384 }) |bad| {
        raw[3] = bad;
        try testing.expectError(error.InvalidSample, demosaic(&raw, 2, 2, &rgb, test_neutral));
    }
    try testing.expectEqual(original, rgb);
}

test "as-shot gains affect interpolation only at missing sites" {
    var raw: [11 * 8]u16 = undefined;
    for (&raw, 0..) |*v, i| v.* = @intCast(1 + ((i * 1237) % 16383));
    var rgb: [raw.len][3]u16 = undefined;
    try demosaic(&raw, 11, 8, &rgb, test_neutral);
    for (rgb, 0..) |pixel, i| {
        const c = (i / 11) % 2 + (i % 11) % 2;
        try testing.expectEqual(scale(q3_levels, @as(i32, raw[i]) * 16), pixel[c]);
    }
}

test "opposite colour follows the smooth diagonal only on a resolved edge" {
    var rgb = [_][3]u16{
        .{ 0, 10000, 1000 },  .{ 0, 10000, 1000 },
        .{ 0, 10000, 61000 }, .{ 0, 10000, 1000 },
    };
    const centre = [3]u16{ 20000, 10000, 0 };
    const edge = diagonal(q3_levels, &rgb, test_neutral, centre, 2, .{ 0, 1, 2, 3 });
    try testing.expect(edge > 1000 and edge < 2000);
    try testing.expectEqual(edge, diagonal(q3_levels, &rgb, test_neutral, centre, 2, .{ 1, 0, 3, 2 }));
    try testing.expectEqual(16000, diagonal(q3_levels, &rgb, test_neutral, .{ 65535, 10000, 0 }, 2, .{ 0, 1, 2, 3 }));
    rgb[2][2] = 1100;
    try testing.expectEqual(1025, diagonal(q3_levels, &rgb, test_neutral, centre, 2, .{ 0, 1, 2, 3 }));
}

test "green follows a resolved edge, retaining the symmetric estimate at borders and saturation" {
    const smooth = Axis.init(3000, 3000, 6000);
    const edge = Axis.init(3000, 15000, 6000);
    const along = greenEstimate(q3_levels, 3000, 0.5, smooth, edge, true);
    try testing.expectEqual(along, greenEstimate(q3_levels, 3000, 0.5, edge, smooth, true));
    try testing.expect(along >= scale(q3_levels, 16 * 3000) and along < scale(q3_levels, 16 * 3500));
    try testing.expectEqual(scale(q3_levels, 16 * 6000), greenEstimate(q3_levels, 3000, 0.5, smooth, edge, false));
    try testing.expectEqual(greenEstimate(q3_levels, q3_levels.white, 0.5, smooth, edge, false), greenEstimate(q3_levels, q3_levels.white, 0.5, smooth, edge, true));
    try testing.expectEqual(scale(q3_levels, 16 * 3000), greenEstimate(q3_levels, 3000, 0.5, smooth, smooth, true));
}

test "directional green scales curvature by the neutral and bounds large corrections" {
    const edge = Axis.init(3000, 3000, 30000);
    const peak = Axis.init(3000, 3000, 5900);
    const dip = Axis.init(3000, 3000, 6100);
    try testing.expect(greenEstimate(q3_levels, 3000, 0.001, peak, edge, true) < 65535);
    try testing.expectEqual(65535, greenEstimate(q3_levels, 3000, 0.001, Axis.init(3000, 3000, 5800), edge, true));
    try testing.expectEqual(0, greenEstimate(q3_levels, 3000, 0.001, dip, edge, true));
    const half = greenEstimate(q3_levels, 3000, 0.5, peak, edge, true);
    try testing.expect(half > greenEstimate(q3_levels, 3000, 1, peak, edge, true));
}

test "a resolved edge steers missing colour along either axis or diagonal" {
    const a = [3]u16{ 1000, 1000, 41000 };
    const b = [3]u16{ 41000, 41000, 1000 };
    const pair = [_][3]u16{ a, b };
    const v = average(q3_levels, &pair, test_neutral, 11000, 0, .{ 0, 1 });
    // A fixed slope gives 16000, direct interpolation gives 11000.
    try testing.expect(v > 11000 and v < 12000);
    try testing.expectEqual(v, average(q3_levels, &pair, test_neutral, 11000, 0, .{ 1, 0 }));
    const corners = [_][3]u16{ a, b, a, b };
    try testing.expectEqual(quantize(v), diagonal(q3_levels, &corners, test_neutral, .{ 0, 11000, 20000 }, 0, .{ 0, 1, 2, 3 }));
    try testing.expectEqual(16000, diagonal(q3_levels, &corners, test_neutral, .{ 0, 11000, 65535 }, 0, .{ 0, 1, 2, 3 }));
}

test "colour reversals, small jumps, clipping and extrapolation keep the neutral slope" {
    const a = [3]u16{ 1000, 1000, 41000 };
    const b = [3]u16{ 41000, 41000, 1000 };
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, b, 11000, 2, test_neutral[2]));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, .{ 41000, 1100, 0 }, 1050, 0, 0.5));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, .{ 1100, 41000, 0 }, 11000, 0, 0.5));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, .{ 65535, 41000, 0 }, 11000, 0, 0.5));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, b, 42000, 0, 0.5));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, b, 500, 0, 0.5));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, b, 21000, 0, 0.5));
}

test "integer noise gate matches the original threshold for every RGB16 pair sum" {
    // At a fixed sum both tests are monotone in the absolute difference.
    // Check the nearest attainable differences on either side of the boundary.
    inline for (.{ q3_levels, zr_levels, gr3_levels }) |levels| {
        for (0..2 * 65535 + 1) |sum| {
            const variance = 16 + @as(f64, @floatFromInt(sum)) * (65535.0 / @as(f64, levels.white - levels.black));
            const threshold = 9 * variance;
            const edge = @min(sum, 2 * 65535 - sum, @as(usize, @intFromFloat(@sqrt(threshold))));
            for (edge -| 1..edge + 3) |delta| {
                if (sum < delta or sum + delta > 2 * 65535 or (sum + delta) % 2 != 0) continue;
                const a: u16 = @intCast((sum - delta) / 2);
                const b: u16 = @intCast((sum + delta) / 2);
                try testing.expectEqual(@as(f64, @floatFromInt(delta * delta)) > threshold, excessEnergy(levels, a, b) > 0);
            }
        }
    }
}

test "ZR 14-bit sites subtract 1008 and clamp under-black" {
    const raw = [_]u16{ 1007, 1008, 1009, 16383 };
    var rgb: [4][3]u16 = undefined;
    try zr(&raw, 2, 2, &rgb, test_neutral);
    try testing.expectEqual(0, rgb[0][0]);
    try testing.expectEqual(0, rgb[1][1]);
    try testing.expectEqual(4, rgb[2][1]);
    try testing.expectEqual(65535, rgb[3][2]);
}

test "green follows a smooth quadratic until a high-contrast step crosses it" {
    // G(t) = 3000 + 100*t², with measured colour half of green.
    // Keep the perpendicular pair sum constant while changing its contrast.
    const smooth = Axis.init(3100, 3100, 3400);
    const flat = Axis.init(8000, 8000, 23000);
    const across = Axis.init(1000, 15000, 23000);
    const quadratic = greenEstimate(q3_levels, 1500, 0.5, smooth, flat, true);
    try testing.expectEqual(scale(q3_levels, 3000 * 16), quadratic);
    const green = greenEstimate(q3_levels, 1500, 0.5, smooth, across, true);
    try testing.expectEqual(green, greenEstimate(q3_levels, 1500, 0.5, across, smooth, true));
    try testing.expect(green > scale(q3_levels, 2900 * 16) and green < quadratic);
}

test "GR III uses the Ricoh black pedestal and DNG white" {
    const raw = [_]u16{ 64, 65, 8189, 16314 };
    var rgb: [4][3]u16 = undefined;
    try gr3(&raw, 2, 2, &rgb, test_neutral);
    try testing.expectEqual(0, rgb[0][0]);
    try testing.expectEqual(4, rgb[1][1]);
    try testing.expectEqual(32768, rgb[2][1]);
    try testing.expectEqual(65535, rgb[3][2]);
    try testing.expectError(error.InvalidSample, gr3(&.{ 64, 65, 8189, 16315 }, 2, 2, &rgb, test_neutral));
}

test "a narrow stripe with constant colour differences has no alternating tint along its length" {
    // A 1.5-pixel stripe covers one column fully and the next by half.
    // Moving it by one pixel exchanges red and blue sampling phases.
    const size = 16;
    var raw: [size * size]u16 = undefined;
    var rgb: [raw.len][3]u16 = undefined;
    for ([_]usize{ 1, size }) |along| {
        for (7..9) |start| {
            for (&raw, 0..) |*sample, i| {
                const x = i % size;
                const y = i / size;
                const across = if (along == 1) y else x;
                const green: u16 = if (across == start) 9600 else if (across == start + 1) 5600 else 1600;
                const channels = [3]u16{ green / 2 + 1200, green, green / 2 - 600 };
                sample.* = q3_levels.black + channels[(x & 1) + (y & 1)];
            }
            try demosaic(&raw, size, size, &rgb, .{ 0.5, 1, 0.5 });
            for (4..size - 4) |y| {
                for (4..size - 4) |x| {
                    const i = y * size + x;
                    const a = rgb[i];
                    const b = rgb[i - along];
                    for ([_]usize{ 0, 2 }) |c| {
                        const colour = @as(i32, a[c]) - b[c];
                        const green = @as(i32, a[1]) - b[1];
                        // Allow one sensor code of rounding at 2x gain.
                        try testing.expect(@abs(2 * colour - green) <= 8);
                    }
                }
            }
        }
    }
}
