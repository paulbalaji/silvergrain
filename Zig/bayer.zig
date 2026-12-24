//! Offline demosaic for the Q3's unrotated 14-bit RGGB active area.
//! Green reconstruction follows Malvar, He and Cutler, "High-Quality Linear Interpolation for
//! Demosaicing of Bayer-Patterned Color Images" (ICASSP 2004).
const std = @import("std");

const black = 512;
const white = 16383;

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
fn scale(value: i32) u16 {
    const span = 16 * (white - black);
    const signal: i64 = std.math.clamp(value - 16 * black, 0, span);
    return @intCast(@divTrunc(signal * 65535 + span / 2, span));
}

/// Raw and camera RGB must be disjoint and hold exactly width × height pixels.
/// Reject defect markers until the decoder handles FixBadPixels.
pub fn demosaic(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    if (width < 2 or height < 2 or raw.len != output.len or
        raw.len % width != 0 or raw.len / width != height) return error.InvalidDimensions;
    // Q3 AsShotNeutral is normalized to green.
    if (neutral[1] != 1) return error.InvalidNeutral;
    for (neutral) |v| if (!(v > 0 and v <= 1)) return error.InvalidNeutral;
    const src = @intFromPtr(raw.ptr);
    const dst = @intFromPtr(output.ptr);
    const overlaps = if (src <= dst)
        dst - src < std.mem.sliceAsBytes(raw).len
    else
        src - dst < std.mem.sliceAsBytes(output).len;
    if (overlaps) return error.OverlappingBuffers;
    for (raw) |sample| if (sample == 0 or sample > white) return error.InvalidSample;

    for (0..height) |y| {
        var rows: [5][]const u16 = undefined;
        for (neighbors(y, height), &rows) |j, *row| row.* = raw[j * width ..][0..width];
        for (0..width) |x| {
            const left2, const left, _, const right, const right2 = neighbors(x, width);
            const c: i32 = rows[2][x];
            const horizontal: i32 = rows[2][left] + rows[2][right];
            const vertical: i32 = rows[1][x] + rows[3][x];
            const far_h: i32 = rows[2][left2] + rows[2][right2];
            const far_v: i32 = rows[0][x] + rows[4][x];
            const measured = scale(16 * c);
            const pixel = &output[y * width + x];
            if ((x ^ y) & 1 == 0) {
                const green = scale(8 * c + 4 * (horizontal + vertical) - 2 * (far_h + far_v));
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
                pixel[2 - row] = estimate(output, neutral, pixel[1], 2 - row, .{
                    above + l, above + r, below + l, below + r,
                });
            } else {
                pixel[row] = estimate(output, neutral, pixel[1], row, .{ mid + l, mid + r });
                pixel[2 - row] = estimate(output, neutral, pixel[1], 2 - row, .{ above + x, below + x });
            }
        }
    }
}

fn estimate(rgb: []const [3]u16, neutral: [3]f64, green: i32, channel: usize, indices: anytype) u16 {
    var sum: f64 = 0;
    inline for (indices) |i| {
        const delta: f64 = @floatFromInt(green - rgb[i][1]);
        sum += @as(f64, @floatFromInt(rgb[i][channel])) + neutral[channel] * delta;
    }
    return @intFromFloat(@round(std.math.clamp(sum / indices.len, 0, 65535)));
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
        try testing.expectEqual(scale(@as(i32, raw[i]) * 16), pixel[c]);
    }
}
