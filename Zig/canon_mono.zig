//! Full-size, upright ISO 100 5D Mark IV Adobe Monochrome comparisons.
const std = @import("std");
const matrix = @import("dcp_matrix.zig");
const enhanced = @import("enhanced_profile.zig");
const profile = @import("profile_render.zig");
const curves = @import("dcp_curve.zig");
const scene = @import("import_scene.zig");
const RGB = [3]f64;

// D50 gives blue very little weight after tone mapping. In the blue
// sector, blend in a grey projected from the synthetic hue chart before
// both curves. The fraction falls to zero at cyan and magenta.
pub fn project(look: enhanced.Look, response: *const profile.Response, linear: RGB) RGB {
    return projectMapped(look, response, look.map(linear));
}

fn projectMapped(look: enhanced.Look, response: *const profile.Response, mapped: RGB) RGB {
    const rgb = look.finish(curves.applyTone(mapped, response, profile.lookup));
    const red, const green, const blue = rgb;
    const next = @max(red, green);
    if (blue <= next or mapped[2] <= @max(mapped[0], mapped[1])) return rgb;

    // Normalise the blue sector to [0, 1]. Blue is one, the smaller
    // channel is zero and the middle channel selects one of two cubics.
    const low = @min(mapped[0], mapped[1]);
    const span = mapped[2] - low;
    const t = (@max(mapped[0], mapped[1]) - low) / span;
    const weight = if (mapped[0] > mapped[1])
        13 + 17 * t + t * (1 - t) * (13 - 28 * t)
    else
        13 + 59 * t + t * (1 - t) * (20 * t - 33);
    const y = low + span * (weight / 128);
    const early = look.finish(@as(RGB, @splat(profile.lookup(response, y))));
    const fraction = (blue - next) / (blue - @min(red, green));
    const base = scene.luminance(rgb);
    // Preserve the nearly clipped shoulder. Fade the correction
    // between 15/16 and 31/32 of linear D50 Y.
    const fade = std.math.clamp(31 - 32 * base, 0, 1);
    return @splat(base + (early[0] - base) * fraction * fade);
}

test "5D IV Monochrome mixes only excess blue and projects it before both curves" {
    const endian = @import("builtin").cpu.arch.endian();
    const entries = [_]f32{ 0, 1, 1, 0, 1, 1 };
    const points = [_]f32{ 0, 0, 0.5, 0.625, 1, 1 };
    const look = enhanced.Look{
        .table = .{ .hues = 1, .sats = 2, .vals = 1, .srgb = false, .bytes = std.mem.asBytes(&entries), .endian = endian },
        .curve = try curves.Curve.init(std.testing.allocator, .{ .bytes = std.mem.asBytes(&points), .endian = endian }),
    };
    defer look.curve.deinit(std.testing.allocator);
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    for ([_]RGB{ @splat(0), @splat(0.25), @splat(1), .{ 1, 0, 1 }, .{ 0, 1, 1 }, .{ 0.2, 0.7, 0.3 } }) |rgb|
        try std.testing.expectEqual(profile.applyLook(look, &response, rgb), project(look, &response, rgb));

    // Packing must leave the input to the detail passes unchanged.
    for ([_]bool{ false, true }) |plus| {
        const red = RGB{ 0.5, 0, 0 };
        const code = scene.proPhoto(scene.luminance(project(look, &response, red)));
        const pixel = pack(look, &response, red, plus);
        try std.testing.expectEqual([3]u16{ code, code, code }, pixel[0..3].*);
        try std.testing.expect(pixel[3] > 0);
        try std.testing.expectEqual(0, pack(look, &response, @splat(0.25), plus)[3]);
        try std.testing.expectEqual(0, pack(look, &response, .{ 1, 0, 0 }, plus)[3]);
    }

    // Fully blue and halfway to magenta and cyan, at a nonzero floor.
    const samples = [_]RGB{ .{ 1, 1, 5 }, .{ 3, 1, 5 }, .{ 1, 3, 5 } };
    for (samples, [_]f64{ 52, 85, 147 }, [_]f64{ 1, 0.5, 0.5 }) |sample, weight, fraction| {
        const rgb = RGB{ sample[0] / 8, sample[1] / 8, sample[2] / 8 };
        const late = scene.luminance(profile.applyLook(look, &response, rgb));
        const early = profile.applyLook(look, &response, @splat(0.125 + 0.5 * weight / 512))[0];
        for (project(look, &response, rgb)) |v|
            try std.testing.expectApproxEqAbs(late + fraction * (early - late), v, 1e-12);
    }

    const highlight = RGB{ 0.75, 0.75, 1 };
    const base = scene.luminance(profile.applyLook(look, &response, highlight));
    const highlighted = profile.applyLook(look, &response, @splat(0.75 + 0.25 * 13 / 128.0))[0];
    try std.testing.expect(base > 15.0 / 16.0 and base < 31.0 / 32.0);
    const expected = base + (31 - 32 * base) * (highlighted - base);
    try std.testing.expectApproxEqAbs(expected, project(look, &response, highlight)[0], 1e-12);

    const white = RGB{ 0.9375, 0.9375, 1 };
    const shoulder = scene.luminance(profile.applyLook(look, &response, white));
    try std.testing.expect(shoulder > 31.0 / 32.0 and shoulder < 1);
    try std.testing.expectEqual(shoulder, project(look, &response, white)[0]);
}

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

// Fit to a synthetic 72-hue Lightroom sweep. Interpolate the position
// between the minimum and maximum channel before either tone curve.
fn chartGray(rgb: RGB) f64 {
    const low = @min(rgb[0], rgb[1], rgb[2]);
    const span = @max(rgb[0], rgb[1], rgb[2]) - low;
    if (span == 0) return low;
    const r = (rgb[0] - low) / span;
    const g = (rgb[1] - low) / span;
    const b = (rgb[2] - low) / span;

    // One normalized channel is zero and another is one. Only the
    // middle channel has a nonzero curvature term. Each hue sector
    // is monotone and all six boundary values lie in (0,1).
    const base = 12 + 25 * r + 87 * g - b * (7 * r + 27 * g);
    const red = r * (1 - r) * (11 - 34 * r + 8 * (b - g));
    const green = g * (1 - g) * (14 * g - 13 + 15 * (r - b));
    const blue = b * (1 - b) * (16 + 10 * (g - r));
    return low + span * ((base + red + green + blue) / 128);
}

fn smooth(v: f64) f64 {
    const t = std.math.clamp(v, 0, 1);
    return t * t * (3 - 2 * t);
}

// Carry a candidate lift in alpha through the usual detail and contrast
// passes. Keep their original luminance inputs and both endpoints intact.
pub fn pack(look: enhanced.Look, response: *const profile.Response, linear: RGB, plus: bool) [4]u16 {
    const rgb = look.map(linear);
    const y = scene.luminance(projectMapped(look, response, rgb));
    const code = scene.proPhoto(y);
    const unchanged = [4]u16{ code, code, code, 0 };
    const high = @max(rgb[0], rgb[1], rgb[2]);
    const low = @min(rgb[0], rgb[1], rgb[2]);
    if (high <= 0 or high <= 2 * low or high >= 1) return unchanged;
    const early = look.finish(@splat(profile.lookup(response, chartGray(rgb))))[0];
    if (early <= y) return unchanged;
    const alt = scene.proPhoto(y + (early - y) * smooth(1 - 2 * low / high) * smooth(2 - 2 * high));
    const lift = if (plus) plusOne(alt) -| plusOne(code) else alt -| code;
    return .{ code, code, code, lift };
}

test "5D IV chart projection preserves grays and hue sector boundaries" {
    try std.testing.expectEqual(0.25, chartGray(@splat(0.25)));
    const colors = [_]RGB{ .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 1 }, .{ 0, 0, 1 }, .{ 1, 0, 1 } };
    for (colors, [_]f64{ 37, 124, 99, 72, 12, 30 }) |rgb, factor|
        try std.testing.expectEqual(factor / 128, chartGray(rgb));
}

fn windowSpan(center: usize, size: usize, radius: usize) usize {
    return @min(size, center + radius + 1) - (center -| radius);
}

fn neighbors(i: usize, width: usize, len: usize) [4]usize {
    const x = i % width;
    return .{
        if (i < width) i else i - width,
        if (i + width >= len) i else i + width,
        if (x == 0) i else i - 1,
        if (x + 1 == width) i else i + 1,
    };
}

// Count strong signals over a square, clipping the window to the frame.
// Only alpha is read, so output RGB can be updated in place.
fn Coverage(comptime radius: usize, comptime threshold: u16) type {
    return struct {
        columns: [6720]u16 = @splat(0),
        count: usize = 0,
        rows: usize = 0,

        fn startRow(self: *@This(), pixels: []const [4]u16, width: usize, y: usize) void {
            const height = pixels.len / width;
            const end = @min(height, y + radius + 1);
            self.rows = windowSpan(y, height, radius);
            if (y > radius) {
                const first = (y - radius - 1) * width;
                for (self.columns[0..width], pixels[first..][0..width]) |*n, px| n.* -= @intFromBool(px[3] > threshold);
            }
            const first = if (y == 0) 0 else @min(height, y + radius);
            for (first..end) |r| {
                for (self.columns[0..width], pixels[r * width ..][0..width]) |*n, px| n.* += @intFromBool(px[3] > threshold);
            }
            self.count = 0;
            for (self.columns[0..@min(radius, width)]) |n| self.count += n;
        }

        fn advance(self: *@This(), width: usize, x: usize) void {
            if (x > radius) self.count -= self.columns[x - radius - 1];
            if (x + radius < width) self.count += self.columns[x + radius];
        }

        fn fraction(self: *const @This(), width: usize, x: usize) f64 {
            const samples = self.rows * windowSpan(x, width, radius);
            return @as(f64, @floatFromInt(self.count)) / @as(f64, @floatFromInt(samples));
        }
    };
}

const core_radius = 64;

// A broad patch must support the lift. The four adjacent sites balance
// Bayer phases. Limit the change to 1024 codes, with up to 1024 more
// when a majority of the smaller patch needs a large correction.
pub fn finishProjection(pixels: [][4]u16, width: usize, plus: bool) void {
    std.debug.assert(width > 0 and width <= 6720 and pixels.len % width == 0);
    const height = pixels.len / width;
    var broad = Coverage(128, 256){};
    var core = Coverage(core_radius, 1536){};
    for (0..height) |y| {
        broad.startRow(pixels, width, y);
        core.startRow(pixels, width, y);
        for (0..width) |x| {
            broad.advance(width, x);
            core.advance(width, x);
            const i = y * width + x;
            const p = &pixels[i];
            // Blue stores the in-frame count for the second pass.
            p[2] = 0;
            const d = p[3];
            if (d <= 128 or p[0] == 0) continue;
            const gate = @min(1.0, 4 * broad.fraction(width, x) - 1);
            if (gate <= 0) continue;
            const weight = smooth(@as(f64, @floatFromInt(d - 128)) / 384);
            var cross = 4 * @as(u32, d);
            for (neighbors(i, width, pixels.len)) |j| cross += pixels[j][3];
            const signal = @as(f64, @floatFromInt(cross)) / 8;
            const lift = 1024 * signal / @sqrt(signal * signal + 1024 * 1024);
            const extra = 1024 * smooth(2 * core.fraction(width, x) - 1);
            const step = @import("warp_probe.zig").quantize((lift + extra) * weight * gate);
            const code = p[0] +| step;
            if (code >= 65535 or step == 0) continue;
            p[0] = code;
            p[1] = code;
            if (plus and d > 512) p[2] = @intCast(core.count);
        }
    }
    // Red stays immutable while green receives the final gray.
    if (plus) {
        for (pixels, 0..) |*p, i| {
            if (p[2] != 0) p[1] = exposedGray(pixels, width, i);
        }
    }
    for (pixels) |*p| p.* = .{ p[1], p[1], p[1], 65535 };
}

fn linearGray(code: u16) f64 {
    return std.math.pow(f64, @as(f64, @floatFromInt(code)) / 65535, 461.0 / 256.0);
}

// At +1 EV, add light in linear Y so the lift itself preserves contrast.
// Halve the extra light in dense cores already lifted by both windows.
// Pull isolated extrema toward the four neighbours, giving the inner
// pair a quarter of the weight to soften single-site outliers.
fn exposedGray(pixels: []const [4]u16, width: usize, i: usize) u16 {
    const px = pixels[i];
    const x = i % width;
    const y = i / width;
    const height = pixels.len / width;
    const samples = windowSpan(x, width, core_radius) * windowSpan(y, height, core_radius);
    const coverage = @as(f64, @floatFromInt(px[2])) / @as(f64, @floatFromInt(samples));
    const weight = (1 - 0.5 * smooth(2 * coverage - 1)) * smooth(2 * coverage) * smooth(@as(f64, @floatFromInt(px[3] - 512)) / 1024);
    const center = linearGray(px[0]);
    var adjacent: [4]u16 = undefined;
    for (&adjacent, neighbors(i, width, pixels.len)) |*v, j| v.* = pixels[j][0];
    std.mem.sortUnstable(u16, &adjacent, {}, std.sort.asc(u16));
    const low = linearGray(adjacent[0]);
    const a = linearGray(adjacent[1]);
    const b = linearGray(adjacent[2]);
    const high = linearGray(adjacent[3]);
    const mean = (low + a + b + high) / 4;
    const detail = (center - mean) / 2 + 0.75 * (std.math.clamp(center, low, high) - center) +
        0.25 * (std.math.clamp(center, a, b) - center);
    const adjust = std.math.clamp(detail, -0.004, 0.004) * smooth((high - low) / 0.004) / 4;
    const code = scene.proPhoto(center + weight * (1.0 / 64.0 + adjust));
    return if (code == 65535) px[0] else code;
}

test "lift clamps the cross, softens small signals and protects endpoints" {
    var pixels: [7][4]u16 = undefined;
    for (&pixels, [_]u16{ 1024, 32, 1024, 0, 6000, 6000, 6000 }) |*p, d| p.* = .{ 100, 100, 100, d };
    pixels[4][0..3].* = @splat(0);
    pixels[5][0..3].* = @splat(65000);
    finishProjection(&pixels, 7, false);
    for (pixels, [_]u16{ 776, 100, 716, 100, 0, 65000, 1109 }) |p, y|
        try std.testing.expectEqual([4]u16{ y, y, y, 65535 }, p);
}

test "lift requires more than a quarter of in-frame sites above 256" {
    var pixels: [4][4]u16 = @splat(.{ 40, 40, 40, 256 });
    pixels[0][3] = 512;
    finishProjection(&pixels, 2, true);
    for (pixels) |p| try std.testing.expectEqual([4]u16{ 40, 40, 40, 65535 }, p);
}

test "5D IV projection counts only in-frame sites as the window moves" {
    var pixels: [5 * 4][4]u16 = @splat(.{ 10, 10, 10, 0 });
    pixels[0][3] = 257;
    pixels[12][3] = 257;
    pixels[19][3] = 256;
    var window = Coverage(1, 256){};
    for (0..4) |y| {
        window.startRow(&pixels, 5, y);
        for (0..5) |x| {
            window.advance(5, x);
            var count: usize = 0;
            var n: usize = 0;
            for (pixels, 0..) |px, i| {
                if (@max(x, i % 5) - @min(x, i % 5) > 1 or @max(y, i / 5) - @min(y, i / 5) > 1) continue;
                count += @intFromBool(px[3] > 256);
                n += 1;
            }
            try std.testing.expectEqual(@as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(n)), window.fraction(5, x));
        }
    }
    @memset(&pixels, .{ 100, 100, 100, 2048 });
    finishProjection(&pixels, 5, false);
    for (pixels) |px| try std.testing.expectEqual([4]u16{ 2040, 2040, 2040, 65535 }, px);
}

test "5D IV exposed gray halves the lift in dense patches and protects white" {
    var pixels: [4][4]u16 = @splat(.{ 32768, 0, 4, 2048 });
    const y = linearGray(32768);
    try std.testing.expectEqual(scene.proPhoto(y + 1.0 / 128.0), exposedGray(&pixels, 2, 0));
    pixels[0][2] = 2;
    try std.testing.expectEqual(scene.proPhoto(y + 1.0 / 64.0), exposedGray(&pixels, 2, 0));
    pixels[0][0] = 65534;
    try std.testing.expectEqual(65534, exposedGray(&pixels, 2, 0));
    @memset(&pixels, .{ 100, 100, 100, 2048 });
    finishProjection(&pixels, 2, true);
    const expected = scene.proPhoto(linearGray(2040) + 1.0 / 128.0);
    for (pixels) |px| try std.testing.expectEqual([4]u16{ expected, expected, expected, 65535 }, px);
}
