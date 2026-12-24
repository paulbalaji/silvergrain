//! Full-size, upright ISO 100 5D Mark IV Adobe Monochrome comparisons.
const std = @import("std");
const matrix = @import("dcp_matrix.zig");

/// Ignore isolated bright sites. The odd sampling stride visits every
/// Bayer phase on the same crop as the profile black estimator.
pub fn needsShoulder(camera: []const [3]u16, width: usize, neutral: [3]f64) bool {
    if (width <= 8 or camera.len % width != 0) return false;
    const height = camera.len / width;
    if (height <= 8) return false;
    var white = matrix.cameraWhite(neutral) catch return false;
    for (&white) |*v| v.* *= 65535;
    const cols = 1 + (width - 9) / 17;
    const rows = 1 + (height - 9) / 17;
    var over: usize = 0;
    for (0..rows) |y| {
        const first = (8 + 17 * y) * width + 8;
        for (0..cols) |x| {
            const pixel = camera[first + 17 * x];
            // A sensor-clipped triplet carries no channel detail to recover.
            // White on a plane one code above the common black maps to 65530.
            if (@min(pixel[0], pixel[1], pixel[2]) >= 65530) continue;
            for (pixel, white) |code, limit| {
                if (@as(f64, @floatFromInt(code)) > limit) {
                    over += 1;
                    break;
                }
            }
        }
    }
    return enough(over, rows * cols);
}

fn enough(over: usize, sites: usize) bool {
    return 100 * over >= sites;
}

fn taps(i: usize, n: usize) [5]usize {
    return .{
        if (i < 2) 2 - i else i - 2,
        if (i == 0) 1 else i - 1,
        i,
        if (i + 1 == n) n - 2 else i + 1,
        if (i + 2 >= n) 2 * n - 4 - i else i + 2,
    };
}

fn corrected(centre: u16, low: u16, span: u16, small: i32, large: i32) u16 {
    if (low <= 18432 or centre == 65535) return centre;
    // Take 1/4 of the 3x3 mean residual minus 3/16 of the 5x5
    // mean residual. Both sums include the centre.
    const change: f64 = @as(f64, @floatFromInt(100 * small - 27 * large - 225 * @as(i32, centre))) / 3600;
    const weight = @as(f64, @floatFromInt(@min(low - 18432, 4096))) / 4096;
    // At large steps the two averages can nearly cancel even when
    // both are far from the centre. Check the full window as well.
    const contrast = @as(f64, @floatFromInt(@min(32768 -| span, 8192))) / 8192;
    const shift = weight * contrast * change * std.math.clamp((1024 - @abs(change)) / 768, 0, 1);
    const magnitude: i32 = @import("warp_probe.zig").quantize(@abs(shift));
    const value = @as(i32, centre) + (if (shift < 0) -magnitude else magnitude);
    return if (value > 0 and value < 65535) @intCast(value) else centre;
}

/// Workers have finished. Read the unmodified grey from red and
/// stage the correction in green so no second frame is needed.
pub fn finish(pixels: [][4]u16, width: usize) void {
    const height = pixels.len / width;
    std.debug.assert(width >= 3 and height >= 3 and pixels.len % width == 0);
    for (0..height) |y| {
        const rows = taps(y, height);
        for (0..width) |x| {
            const cols = taps(x, width);
            const centre = &pixels[y * width + x];
            if (centre[0] <= 18432 or centre[0] == 65535) continue;
            var small: i32 = 0;
            var large: i32 = 0;
            var low = centre[0];
            var minimum = centre[0];
            var maximum = centre[0];
            for (rows, 0..) |r, j| {
                const row = pixels[r * width ..][0..width];
                for (cols, 0..) |c, i| {
                    const code = row[c][0];
                    minimum = @min(minimum, code);
                    maximum = @max(maximum, code);
                    large += code;
                    if (i > 0 and i < 4 and j > 0 and j < 4) {
                        small += code;
                        if (i == 2 or j == 2) low = @min(low, code);
                    }
                }
            }
            centre[1] = corrected(centre[0], low, maximum - minimum, small, large);
        }
    }
    for (pixels) |*p| {
        p[0] = p[1];
        p[2] = p[1];
    }
}

test "one percent of sampled sites must exceed balanced white" {
    const width = 9 + 17 * 100;
    var pixels: [width * 9][3]u16 = @splat(.{ 21845, 65535, 21845 });
    const neutral = [3]f64{ 1, 3, 1 };
    // 101 samples. Equality, off-grid values, and two channels at
    // the same site all leave the count below two.
    pixels[8 * width + 9] = @splat(65535);
    pixels[8 * width + 8] = .{ 65535, 65535, 65529 };
    try std.testing.expect(!needsShoulder(&pixels, width, neutral));
    pixels[pixels.len - 1][0] += 1;
    try std.testing.expect(needsShoulder(&pixels, width, neutral));
    pixels[8 * width + 8][2] = 65530;
    try std.testing.expect(!needsShoulder(&pixels, width, neutral));
    try std.testing.expect(!needsShoulder(&pixels, width, .{ 1, 0, 1 }));
}

test "detail reads the original grey across rows, reflects the border and preserves alpha" {
    var pixels: [9 * 9][4]u16 = @splat(.{ 30000, 30000, 30000, 65535 });
    pixels[0] = .{ 30900, 30900, 30900, 50000 };
    pixels[4 * 9 + 4] = .{ 30900, 30900, 30900, 65535 };
    finish(&pixels, 9);
    // Both isolated impulses see one copy of the extra 900 in
    // each window. A neighbour at distance two sees only the outer sum.
    try std.testing.expectEqual([4]u16{ 30862, 30862, 30862, 50000 }, pixels[0]);
    try std.testing.expectEqual(@as(u16, 30862), pixels[40][0]);
    try std.testing.expectEqual(@as(u16, 29993), pixels[42][0]);
    try std.testing.expectEqual(pixels[38], pixels[42]);
    for (pixels) |p| try std.testing.expect(p[0] == p[1] and p[0] == p[2]);
}

test "detail guards adjacent shadows, endpoints and large displacements" {
    var pixels: [7 * 7][4]u16 = @splat(.{ 30000, 30000, 30000, 65535 });
    for ([_]u16{ 0, 18432, 65535 }) |v| {
        var copy = pixels;
        copy[24] = .{ v, v, v, 65535 };
        finish(&copy, 7);
        try std.testing.expectEqual(v, copy[24][0]);
        if (v <= 18432) try std.testing.expectEqual(pixels[23], copy[23]);
    }
    for (pixels[0..21]) |*p| p.* = .{ 64000, 64000, 64000, 65535 };
    const original = pixels;
    finish(&pixels, 7);
    try std.testing.expectEqual(original, pixels);
}

test "the upright crop crosses the one percent threshold at sample 1043" {
    // Use the actual number of columns and rows, without allocating
    // an entire RGB16 camera plane for a sampling test.
    const sites: usize = (1 + @divTrunc(6720 - 9, 17)) * (1 + @divTrunc(4480 - 9, 17));
    try std.testing.expectEqual(104280, sites);
    try std.testing.expect(!enough(1042, sites));
    try std.testing.expect(enough(1043, sites));
    try std.testing.expect(enough(1, 100));
}
