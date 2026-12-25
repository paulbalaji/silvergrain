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

// Per-site weights in units of 1/128 for red, green and blue. Index
// by absolute row and column distance. Transpose the second green.
// Apply to differences from the centre so a constant input is exact.
const phase_weights = [3][3][3]i32{
    .{ .{ 0, -24, 8 }, .{ -24, 16, -6 }, .{ 8, -6, 2 } },
    .{ .{ 0, 32, -20 }, .{ 36, -16, 12 }, .{ -20, 10, -8 } },
    .{ .{ 0, -10, 8 }, .{ -10, 16, -5 }, .{ 8, -5, 0 } },
};

fn corrected(centre: u16, low: u16, span: u16, small: i32, large: i32, phase: ?i32) u16 {
    if (low <= 18432 or centre == 65535) return centre;
    const weight = @as(f64, @floatFromInt(@min(low - 18432, 4096))) / 4096;
    // At large steps the two averages can nearly cancel even when
    // both are far from the centre. Check the full window as well.
    const contrast = @as(f64, @floatFromInt(@min(32768 -| span, 8192))) / 8192;
    if (phase) |sum| {
        // At half strength, the 512-code limiter bounds the step to 128.
        const change = @as(f64, @floatFromInt(sum)) / 128 * weight * contrast;
        const t = change / 512;
        const value = @as(f64, @floatFromInt(centre)) + 0.5 * change / (1 + t * t);
        const rounded = @import("warp_probe.zig").quantize(@min(65535, value));
        return if (rounded == 65535) centre else rounded;
    }
    // Take 1/4 of the 3x3 mean residual minus 3/16 of the 5x5
    // mean residual. Both sums include the centre.
    const change: f64 = @as(f64, @floatFromInt(100 * small - 27 * large - 225 * @as(i32, centre))) / 3600;
    const shift = weight * contrast * change * std.math.clamp((1024 - @abs(change)) / 768, 0, 1);
    const magnitude: i32 = @import("warp_probe.zig").quantize(@abs(shift));
    const value = @as(i32, centre) + (if (shift < 0) -magnitude else magnitude);
    return if (value > 0 and value < 65535) @intCast(value) else centre;
}

// Without the sensor shoulder, +1 EV leaves bright greys too light.
// Roll off up to 1024 codes after the midtone lift, fading back to
// unchanged white over the final 2048 codes.
fn plusOne(code: u16) u16 {
    const lifted = @import("canon_mono_detail.zig").midtones(code);
    if (lifted <= 49152) return lifted;
    const ramp: f64 = @floatFromInt(@min(8192, lifted - 49152, 4 * (65535 - lifted)));
    return @import("warp_probe.zig").quantize(@as(f64, @floatFromInt(lifted)) - ramp / 8);
}

const Mode = enum { sensor_shoulder, plus_one };

fn correctRows(pixels: [][4]u16, width: usize, mode: Mode, first: usize, end: usize) void {
    const height = pixels.len / width;
    for (first..end) |y| {
        const rows = taps(y, height);
        for (0..width) |x| {
            const cols = taps(x, width);
            const centre = &pixels[y * width + x];
            if (centre[0] <= 18432 or centre[0] == 65535) continue;
            const distances = [_]usize{ 2, 1, 0, 1, 2 };
            const weights = phase_weights[(x & 1) + (y & 1)];
            var sum: i32 = 0;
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
                    if (mode == .plus_one) {
                        const dy = distances[j];
                        const dx = distances[i];
                        const k = if (y & 1 == 0) weights[dy][dx] else weights[dx][dy];
                        sum += k * (@as(i32, code) - centre[0]);
                    }
                    large += code;
                    if (i > 0 and i < 4 and j > 0 and j < 4) {
                        small += code;
                        if (i == 2 or j == 2) low = @min(low, code);
                    }
                }
            }
            const adjusted = corrected(centre[0], low, maximum - minimum, small, large, if (mode == .plus_one) sum else null);
            centre[1] = if (mode == .plus_one) plusOne(adjusted) else adjusted;
        }
    }
}

/// Each strip reads only red, including the two-row halo at either
/// edge, and stages its own corrections in green. Wait for all reads
/// before replacing the original grey.
pub fn finish(pixels: [][4]u16, width: usize, mode: Mode) void {
    const height = pixels.len / width;
    std.debug.assert(width >= 3 and height >= 3 and pixels.len % width == 0);
    const workers = 8;
    var threads: [workers - 1]std.Thread = undefined;
    var started: usize = 0;
    const span = height / workers;
    if (!@import("builtin").single_threaded and span >= 8) {
        for (&threads, 0..) |*thread, i| {
            thread.* = std.Thread.spawn(.{}, correctRows, .{ pixels, width, mode, i * span, (i + 1) * span }) catch break;
            started += 1;
        }
    }
    // The caller takes the remainder, including any unstarted strips.
    correctRows(pixels, width, mode, started * span, height);
    for (threads[0..started]) |thread| thread.join();
    for (pixels) |*p| p.* = .{ p[1], p[1], p[1], p[3] };
}

test "Canon detail strips preserve Bayer phase and the original two-row halo" {
    const width = 13;
    const height = 75; // Nine rows per strip, then three extra in the last.
    var original: [width * height][4]u16 = undefined;
    for (&original, 0..) |*p, i| {
        const code: u16 = switch (i % 31) {
            0 => 65535,
            1 => 18432,
            else => @intCast(30000 + (i * 617 % 2071)),
        };
        p.* = .{ code, code, code, @intCast(i) };
    }
    for ([_]Mode{ .sensor_shoulder, .plus_one }) |mode| {
        var expected = original;
        correctRows(&expected, width, mode, 0, height);
        var actual = original;
        finish(&actual, width, mode);
        for (expected, actual) |p, out|
            try std.testing.expectEqual([4]u16{ p[1], p[1], p[1], p[3] }, out);
    }
}

test "Canon ISO 100 +1 EV without sensor shoulder preserves endpoints and grey order" {
    var previous: u16 = 0;
    for (0..65536) |i| {
        const code: u16 = @intCast(i);
        const out = plusOne(code);
        try std.testing.expect(out >= previous);
        try std.testing.expectEqual(code == 0, out == 0);
        try std.testing.expectEqual(code == 65535, out == 65535);
        if (code <= 24576) try std.testing.expectEqual(code, out);
        previous = out;
    }
    try std.testing.expectEqual(32768 + 384, plusOne(32768));
    try std.testing.expectEqual(49488, plusOne(49152));
    try std.testing.expectEqual(57344 - 1024, plusOne(57344));
    try std.testing.expectEqual(63487 - 1024, plusOne(63487));
    try std.testing.expectEqual(64511 - 512, plusOne(64511));
}

test "Canon ISO 100 +1 EV follows RGGB phase before applying both tone ramps" {
    for (0..4) |phase| {
        const centre = (4 + phase / 2) * 10 + 4 + phase % 2;
        const impulse = [_]u16{ 41639, 41554, 41554, 41584 };
        const offset = [_]u16{ 52866, 52974, 52965, 52872 };
        var pixels: [10 * 10][4]u16 = @splat(.{ 40960, 40960, 40960, 12345 });
        pixels[centre] = .{ 41216, 41216, 41216, 50000 };
        finish(&pixels, 10, .plus_one);
        const z = impulse[phase];
        try std.testing.expectEqual([4]u16{ z, z, z, 50000 }, pixels[centre]);
        @memset(&pixels, .{ 53248, 53248, 53248, 50000 });
        pixels[centre + 12] = .{ 55296, 55296, 55296, 50000 };
        finish(&pixels, 10, .plus_one);
        try std.testing.expectEqual(offset[phase], pixels[centre][0]);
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
    finish(&pixels, 9, .sensor_shoulder);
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
        finish(&copy, 7, .sensor_shoulder);
        try std.testing.expectEqual(v, copy[24][0]);
        if (v <= 18432) try std.testing.expectEqual(pixels[23], copy[23]);
    }
    for (pixels[0..21]) |*p| p.* = .{ 64000, 64000, 64000, 65535 };
    const original = pixels;
    finish(&pixels, 7, .sensor_shoulder);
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
