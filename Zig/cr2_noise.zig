//! Offline high-ISO reconstruction for RGGB cameras.
//! Interpolate signed, white-balanced camera values. Keep the green
//! correction separate until the local colour estimates are complete.
const std = @import("std");
const V = @Vector(3, f64);
fn rep(x: f64) V {
    return @splat(x);
}

// A brightness guide in camera space, before the DCP.
fn guide(a: V) f64 {
    return 0.2126 * a[0] + 0.7152 * a[1] + 0.0722 * a[2];
}

const Pair = struct {
    a: V = @splat(0),
    b: V = @splat(0),

    // Use the same clipped 3x3 window for moments and fitted lines.
    fn mean(rows: []const Pair, width: usize, height: usize, x: usize, y: usize) Pair {
        const left = x -| 1;
        const top = y -| 1;
        const right = @min(width, x + 2);
        const bottom = @min(height, y + 2);
        var sum = Pair{};
        for (top..bottom) |j| {
            const row = rows[j % 3 * width ..][0..width];
            for (row[left..right]) |p| {
                sum.a += p.a;
                sum.b += p.b;
            }
        }
        const n = rep(@floatFromInt((bottom - top) * (right - left)));
        return .{ .a = sum.a / n, .b = sum.b / n };
    }

    // Regress each channel on brightness. Bias the slope towards the
    // local colour ratio where there is little brightness variation.
    fn fit(m: Pair) Pair {
        const y = guide(m.a);
        const cov = m.b - m.a * rep(y);
        const variance = @max(0, guide(cov));
        const s = 128 + 0.25 * @max(0, y);
        const prior = @max(m.a, rep(0)) + rep(32);
        const slope = (cov + prior * rep(s * s / guide(prior))) / rep(variance + s * s);
        return .{ .a = m.a - rep(y) * slope, .b = slope };
    }
};

// Reflect the two-sample halo without changing Bayer phase.
fn reflect(i: usize, size: usize) usize {
    if (i < 2) return 2 - i;
    if (i - 2 >= size) return size - (i - 2 - size) - 2;
    return i - 2;
}

// Malvar, He and Cutler 5x5 interpolation. At a green site, average
// the two green phases for brightness only. The opposite phase uses
// the same diagonal estimate as red at blue or blue at red.
fn interpolate(rows: [5][]const f64, x: usize, y: usize, detail: *f64) Pair {
    const above = rows[1];
    const centre = rows[2];
    const below = rows[3];
    const z = centre[x + 2];
    const hor = centre[x + 1] + centre[x + 3];
    const ver = above[x + 2] + below[x + 2];
    const diag = above[x + 1] + above[x + 3] + below[x + 1] + below[x + 3];
    const hx = centre[x] + centre[x + 4];
    const hy = rows[0][x + 2] + rows[4][x + 2];
    const g = (hor + ver) / 4 + z / 2 - (hx + hy) / 8;
    const other = diag / 4 + 0.75 * z - 0.1875 * (hx + hy);
    const xx = 0.625 * z + hor / 2 - (diag + hx) / 8 + hy / 16;
    const yy = 0.625 * z + ver / 2 - (diag + hy) / 8 + hx / 16;
    const pixel: V = switch (2 * (y % 2) + x % 2) {
        0 => .{ z, g, other },
        1 => .{ xx, z, yy },
        2 => .{ yy, z, xx },
        else => .{ other, g, z },
    };
    detail.* = if (x % 2 != y % 2) 0.7152 * (other - z) / 2 else 0;
    return .{ .a = pixel, .b = pixel * rep(guide(pixel)) };
}

// The observed high pedestal can round down by one code on any
// number of planes, including none. Do not extend it above 2048.
pub fn commonBlack(black: [4]u16) !u16 {
    const low = std.mem.min(u16, &black);
    const high = std.mem.max(u16, &black);
    // Two ISO 100 originals measured 510 on some planes and 511 on the rest.
    if (low == 510 and high == 511) return low;
    if ((low == 511 and high <= 512) or (low >= 2047 and high <= 2048)) return low;
    return error.UnsupportedBlack;
}

test "5D Mark IV accepts the measured one-code spread above 510" {
    try std.testing.expectEqual(510, try commonBlack(.{ 510, 511, 511, 510 }));
    try std.testing.expectEqual(510, try commonBlack(.{ 510, 510, 511, 510 }));
    try std.testing.expectError(error.UnsupportedBlack, commonBlack(@splat(510)));
    try std.testing.expectError(error.UnsupportedBlack, commonBlack(.{ 509, 510, 510, 509 }));
    try std.testing.expectError(error.UnsupportedBlack, commonBlack(.{ 510, 510, 512, 510 }));
}

/// Active RGGB mosaic, unpacked without clipping. Black levels use RGBG order.
/// Compute one new row per stage, retaining only the rows needed downstream.
pub fn reconstruct(allocator: std.mem.Allocator, raw: []const u16, width: usize, height: usize, black: [4]u16, neutral: [3]f64, rgb: [][3]u16) !void {
    if (neutral[1] != 1) return error.InvalidNeutral;
    for (neutral) |n| if (!(n >= 0.001 and n <= 1)) return error.InvalidNeutral;
    const common = try commonBlack(black);
    const scale = 65535.0 / @as(f64, @floatFromInt(16383 - common));
    return signed(allocator, raw, width, height, black, neutral, scale, rgb, null);
}

/// The lossless Sony experiment uses half the white balance in stops
/// during interpolation. Keep the original neutral for development.
/// For colour, rgb must already contain the directional camera frame.
pub fn reconstructSony(allocator: std.mem.Allocator, raw: []const u16, width: usize, height: usize, neutral: [3]f64, rgb: [][3]u16, mode: enum { signed, colour }) !void {
    if (neutral[1] != 1) return error.InvalidNeutral;
    for (neutral) |n| if (!(n >= 0.001 and n <= 1)) return error.InvalidNeutral;
    const balance = [3]f64{ @sqrt(neutral[0]), 1, @sqrt(neutral[2]) };
    return signed(allocator, raw, width, height, @splat(512), balance, 65535.0 / (16383.0 - 512.0), rgb, if (mode == .colour) @as(V, neutral) else null);
}

// Transfer only the directional colour difference at full white balance.
// Fade in over one stop of the rounded signed result, in camera RGB16.
fn sonyColour(base: [3]u16, directional: [3]u16, neutral: V) [3]u16 {
    const p: V = @floatFromInt(@as(@Vector(3, u16), base));
    const q: V = @floatFromInt(@as(@Vector(3, u16), directional));
    const weights = @as(V, .{ 0.2126, 0.7152, 0.0722 }) / neutral;
    const y = @reduce(.Add, p * weights);
    if (y <= 512) return base;
    const delta = q - p;
    const chroma = delta - neutral * rep(@reduce(.Add, delta * weights));
    const blended = p + chroma * rep(@min(1, (y - 512) / 512));
    return @as(@Vector(3, u16), @intFromFloat(@round(@min(rep(65535), @max(rep(0), blended)))));
}

fn signed(allocator: std.mem.Allocator, raw: []const u16, width: usize, height: usize, black: [4]u16, neutral: [3]f64, scale: f64, rgb: [][3]u16, colour_neutral: ?V) !void {
    if (width < 4 or height < 4 or width % 2 != 0 or height % 2 != 0 or
        raw.len != rgb.len or raw.len / width != height or raw.len % width != 0) return error.InvalidDimensions;
    const stride = width + 4;
    const mosaic = try allocator.alloc(f64, 5 * stride);
    defer allocator.free(mosaic);
    const detail = try allocator.alloc(f64, 3 * width);
    defer allocator.free(detail);
    const moments = try allocator.alloc(Pair, 3 * width);
    defer allocator.free(moments);
    const models = try allocator.alloc(Pair, 3 * width);
    defer allocator.free(models);

    for (0..height + 6) |j| {
        if (j < height + 4) {
            const y = reflect(j, height);
            const row = mosaic[j % 5 * stride ..][0..stride];
            for (row, 0..) |*v, i| {
                const x = reflect(i, width);
                const code = raw[y * width + x];
                if (code > 16383) return error.InvalidSample;
                const plane = ([_]usize{ 0, 1, 3, 2 })[2 * (y % 2) + x % 2];
                const level: f64 = @floatFromInt(@as(i32, code) - black[plane]);
                v.* = level * scale / neutral[x % 2 + y % 2];
            }
        }
        if (j < 4) continue;
        if (j - 4 < height) {
            const y = j - 4;
            var rows: [5][]const f64 = undefined;
            for (&rows, 0..) |*row, k| row.* = mosaic[(y + k) % 5 * stride ..][0..stride];
            for (0..width) |x| {
                const i = y % 3 * width + x;
                moments[i] = interpolate(rows, x, y, &detail[i]);
            }
        }
        if (j < 5) continue;
        if (j - 5 < height) {
            const y = j - 5;
            for (0..width) |x| models[y % 3 * width + x] = Pair.mean(moments, width, height, x, y).fit();
        }
        if (j < 6) continue;
        const y = j - 6;
        for (0..width) |x| {
            const i = y % 3 * width + x;
            const line = Pair.mean(models, width, height, x, y);
            const fit = line.a + line.b * rep(guide(moments[i].a));
            var estimate = fit + rep(detail[i]);
            if (colour_neutral != null) {
                // Retain half the interpolated chroma residual in shadows.
                const delta = moments[i].a - fit;
                estimate += rep(0.5) * (delta - rep(guide(delta)));
            }
            var base: [3]u16 = undefined;
            inline for (0..3) |k| base[k] = @intFromFloat(@round(std.math.clamp(estimate[k] * neutral[k], 0, 65535)));
            const pixel = &rgb[y * width + x];
            pixel.* = if (colour_neutral) |n| sonyColour(base, pixel.*, n) else base;
        }
    }
}

test "neutral flat field respects both green pedestals and restores camera balance" {
    const raw = [_]u16{
        1024, 1535, 1024, 1535,
        1536, 1279, 1536, 1279,
        1024, 1535, 1024, 1535,
        1536, 1279, 1536, 1279,
    };
    var rgb: [16][3]u16 = undefined;
    try reconstruct(std.testing.allocator, &raw, 4, 4, .{ 512, 511, 511, 512 }, .{ 0.5, 1, 0.75 }, &rgb);
    for (rgb) |pixel| try std.testing.expectEqual([3]u16{ 2114, 4228, 3171 }, pixel);
}

// NumPy oracle: reflected 5x5 kernels, direct centred covariance in each
// truncated 3x3 window and the mean of the neighbouring predictions.
test "signed samples below the high pedestal contribute before the final clamp" {
    const raw = [_]u16{
        2044, 2059, 2037, 2060,
        2051, 2057, 2043, 2053,
        2047, 2054, 2066, 2031,
        2061, 2037, 2060, 2054,
    };
    const expected = [_][3]u16{
        .{ 3, 37, 42 }, .{ 1, 27, 41 },  .{ 0, 0, 0 },     .{ 18, 26, 62 },
        .{ 6, 23, 18 }, .{ 21, 38, 38 }, .{ 0, 0, 3 },     .{ 2, 0, 6 },
        .{ 1, 1, 0 },   .{ 42, 41, 18 }, .{ 84, 47, 48 },  .{ 0, 0, 0 },
        .{ 39, 43, 0 }, .{ 16, 2, 0 },   .{ 112, 38, 25 }, .{ 96, 23, 29 },
    };
    var rgb: [16][3]u16 = undefined;
    try reconstruct(std.testing.allocator, &raw, 4, 4, .{ 2047, 2047, 2048, 2047 }, .{ 0.625, 1, 0.875 }, &rgb);
    try std.testing.expectEqual(expected, rgb);
}

test "asymmetric mosaic covers reflected borders, a zero green and saturated red" {
    const raw = [_]u16{
        801,  2296, 3092,  3402, 1042, 1316,
        5234, 1500, 2455,  1081, 3982, 2755,
        1434, 982,  16383, 5680, 2401, 3499,
        0,    3682, 1604,  2250, 3893, 4726,
    };
    const expected = [_][3]u16{
        .{ 8983, 1329, 0 },       .{ 13156, 5494, 0 },     .{ 801, 0, 0 },
        .{ 14049, 6869, 0 },      .{ 4539, 3844, 0 },      .{ 757, 4854, 2026 },
        .{ 18942, 8345, 5776 },   .{ 19878, 7783, 3776 },  .{ 27459, 14140, 8998 },
        .{ 20533, 11112, 4124 },  .{ 11163, 10307, 4346 }, .{ 7457, 11174, 6326 },
        .{ 0, 0, 0 },             .{ 26126, 6782, 6656 },  .{ 65535, 54580, 55719 },
        .{ 37825, 20211, 14861 }, .{ 4513, 2177, 0 },      .{ 8925, 11444, 7545 },
        .{ 13159, 0, 0 },         .{ 32787, 8862, 11290 }, .{ 41925, 20339, 19326 },
        .{ 33178, 15576, 11060 }, .{ 14152, 11944, 7156 }, .{ 15030, 17535, 14085 },
    };
    var rgb: [24][3]u16 = undefined;
    try reconstruct(std.testing.allocator, &raw, 6, 4, .{ 511, 512, 511, 511 }, .{ 0.4375, 1, 0.75 }, &rgb);
    try std.testing.expectEqual(expected, rgb);

    // Transpose the two green phases and exercise interior rows.
    var transposed: [24]u16 = undefined;
    for (raw, 0..) |code, i| transposed[i % 6 * 4 + i / 6] = code;
    try reconstruct(std.testing.allocator, &transposed, 4, 6, .{ 511, 511, 511, 512 }, .{ 0.4375, 1, 0.75 }, &rgb);
    for (expected, 0..) |pixel, i| try std.testing.expectEqual(pixel, rgb[i % 6 * 4 + i / 6]);
}

test "reject invalid active dimensions, calibration and samples" {
    const a = std.testing.allocator;
    const reject = std.testing.expectError;
    const black: [4]u16 = @splat(511);
    const neutral: [3]f64 = @splat(1);
    var raw: [20]u16 = @splat(512);
    var rgb: [20][3]u16 = undefined;
    try reject(error.InvalidDimensions, reconstruct(a, &raw, 5, 4, black, neutral, &rgb));
    try reject(error.InvalidDimensions, reconstruct(a, &raw, 4, 5, black, neutral, &rgb));
    try reject(error.InvalidDimensions, reconstruct(a, &raw, 2, 10, black, neutral, &rgb));
    try reject(error.InvalidDimensions, reconstruct(a, raw[0..15], 4, 4, black, neutral, rgb[0..16]));
    try reject(error.InvalidDimensions, reconstruct(a, raw[0..16], 4, 4, black, neutral, rgb[0..15]));
    const src = raw[0..16];
    const dst = rgb[0..16];
    try reject(error.InvalidNeutral, reconstruct(a, src, 4, 4, black, .{ 1, 0.9, 1 }, dst));
    try reject(error.InvalidNeutral, reconstruct(a, src, 4, 4, black, .{ 0.0009, 1, 1 }, dst));
    try reject(error.InvalidNeutral, reconstruct(a, src, 4, 4, black, .{ 1, 1, 1.1 }, dst));
    try reject(error.InvalidNeutral, reconstruct(a, src, 4, 4, black, .{ std.math.nan(f64), 1, 1 }, dst));
    try reject(error.UnsupportedBlack, reconstruct(a, src, 4, 4, @splat(512), neutral, dst));
    try reject(error.UnsupportedBlack, reconstruct(a, src, 4, 4, .{ 511, 511, 511, 513 }, neutral, dst));
    try reject(error.UnsupportedBlack, reconstruct(a, src, 4, 4, .{ 2048, 2048, 2049, 2048 }, neutral, dst));
    try reject(error.UnsupportedBlack, reconstruct(a, src, 4, 4, .{ 2046, 2047, 2047, 2047 }, neutral, dst));
    @memset(src, 2049);
    try reconstruct(a, src, 4, 4, @splat(2048), neutral, dst);
    for (dst) |pixel| try std.testing.expectEqual([3]u16{ 5, 5, 5 }, pixel);
    raw[15] = 16384;
    try reject(error.InvalidSample, reconstruct(a, src, 4, 4, black, neutral, dst));
}

test "Sony directional colour fades in over one stop without transferring brightness" {
    const n: V = .{ 0.5, 1, 0.5 };
    const Pixel = [3]u16;
    try std.testing.expectEqual(Pixel{ 256, 512, 256 }, sonyColour(.{ 256, 512, 256 }, .{ 456, 512, 256 }, n));
    try std.testing.expectEqual(Pixel{ 463, 725, 363 }, sonyColour(.{ 384, 768, 384 }, .{ 584, 768, 384 }, n));
    try std.testing.expectEqual(Pixel{ 669, 939, 469 }, sonyColour(.{ 512, 1024, 512 }, .{ 712, 1024, 512 }, n));
    try std.testing.expectEqual(Pixel{ 512, 1024, 512 }, sonyColour(.{ 512, 1024, 512 }, .{ 1012, 2024, 1012 }, n));
    try std.testing.expectEqual(Pixel{ 51711, 0, 0 }, sonyColour(.{ 512, 1024, 512 }, .{ 65535, 1024, 512 }, n));
    try std.testing.expectEqual(Pixel{ 65535, 4298, 2149 }, sonyColour(.{ 65000, 5000, 5000 }, .{ 65000, 0, 0 }, n));
}
