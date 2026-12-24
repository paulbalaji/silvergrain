//! Offline demosaic for the Q3's unrotated 14-bit RGGB active area.
//! Malvar, He and Cutler, "High-Quality Linear Interpolation for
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
pub fn demosaic(raw: []const u16, width: usize, height: usize, output: [][3]u16) !void {
    if (width < 2 or height < 2 or raw.len != output.len or
        raw.len % width != 0 or raw.len / width != height) return error.InvalidDimensions;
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
            const diagonal: i32 = rows[1][left] + rows[1][right] + rows[3][left] + rows[3][right];
            const measured = scale(16 * c);
            const pixel = &output[y * width + x];
            if ((x ^ y) & 1 == 0) {
                const green = scale(8 * c + 4 * (horizontal + vertical) - 2 * (far_h + far_v));
                const opposite = scale(12 * c + 4 * diagonal - 3 * (far_h + far_v));
                pixel.* = if (y & 1 == 0) .{ measured, green, opposite } else .{ opposite, green, measured };
            } else {
                const base = 10 * c - 2 * diagonal;
                const h = scale(base + 8 * horizontal - 2 * far_h + far_v);
                const v = scale(base + 8 * vertical - 2 * far_v + far_h);
                pixel.* = if (y & 1 == 0) .{ h, measured, v } else .{ v, measured, h };
            }
        }
    }
}

const testing = std.testing;

test "flat RGGB colour extends through mirrored borders and the smallest tile" {
    const tile = [_]u16{ 1024, 8192, 8192, 15000 };
    var raw: [6 * 5]u16 = undefined;
    for (&raw, 0..) |*sample, i| sample.* = tile[(i / 6 % 2) * 2 + i % 2];
    var rgb: [raw.len][3]u16 = undefined;
    try demosaic(&raw, 6, 5, &rgb);
    const expected = [3]u16{ 2114, 31712, 59824 };
    for (rgb) |pixel| try testing.expectEqual(expected, pixel);
    try demosaic(&tile, 2, 2, rgb[0..4]);
    for (rgb[0..4]) |pixel| try testing.expectEqual(expected, pixel);
}

test "measured sites, directional green-site estimates and clipped corners" {
    const raw = [_]u16{ 1, 513, 1012, 2400, 16383, 700, 540, 8192, 1234 };
    var rgb: [9][3]u16 = undefined;
    try demosaic(&raw, 3, 3, &rgb);
    const expected = [_][3]u16{
        .{ 0, 2300, 63135 },    .{ 1800, 4, 55467 },      .{ 2065, 1205, 65535 },
        .{ 0, 7796, 63259 },    .{ 763, 10072, 65535 },   .{ 0, 776, 56239 },
        .{ 116, 19594, 65295 }, .{ 11298, 31712, 65535 }, .{ 2981, 17190, 65535 },
    };
    try testing.expectEqual(expected, rgb);
}

test "invalid dimensions, overlapping storage and invalid samples leave output intact" {
    var raw = [_]u16{ 512, 512, 512, 512 };
    var rgb: [4][3]u16 = @splat(@splat(1000));
    const original = rgb;
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, 1, 4, &rgb));
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, 0, 0, &rgb));
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, std.math.maxInt(usize), 2, &rgb));
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, 2, 2, rgb[0..3]));
    try testing.expectError(error.OverlappingBuffers, demosaic(std.mem.bytesAsSlice(u16, std.mem.asBytes(&rgb))[1..5], 2, 2, &rgb));
    for ([_]u16{ 0, 16384 }) |bad| {
        raw[3] = bad;
        try testing.expectError(error.InvalidSample, demosaic(&raw, 2, 2, &rgb));
    }
    try testing.expectEqual(original, rgb);
}
