//! High ISO 5D IV Monochrome at +1 EV. Estimate fine detail from
//! differences in both the grey render and the original RGGB samples.
const std = @import("std");
const quantize = @import("warp_probe.zig").quantize;
const Pixel = [4]u16;
const Response = @Vector(4, f64);

// Columns correspond to 9x9 grey means 8192, 24576, 40960 and 57344.
// Row-major groups of symmetric offsets through radius four, first
// grey differences, then same-colour sensor differences. The first
// sample of each CFA phase is its anchor, so it has no sensor weight.
// See docs/raw-profiles.md for the two-frame calibration.

const red = [_]Response{
    .{ 0.52518, 0.44454, 0.06069, 0.03686 },
    .{ -0.26090, -0.28604, -0.15172, -0.03923 },
    .{ 0.09949, 0.07619, 0.04317, 0.02819 },
    .{ 0.01074, -0.01425, -0.03819, -0.02017 },
    .{ -0.22700, -0.11227, -0.00060, -0.08856 },
    .{ 0.40444, 0.36249, 0.18439, 0.11062 },
    .{ -0.07741, -0.02212, -0.00327, -0.02641 },
    .{ 0.01247, -0.01042, -0.00669, -0.00659 },
    .{ -0.06868, -0.13597, -0.12229, -0.04630 },
    .{ 0.05755, 0.04566, 0.00754, 0.01344 },
    .{ 0.02894, -0.00270, 0.00238, 0.01077 },
    .{ -0.00716, 0.00972, -0.00015, -0.00511 },
    .{ -0.00799, -0.02534, -0.03316, -0.02214 },
    .{ 0.02732, 0.02226, 0.03263, 0.02202 },
    .{ -4.82046, -1.62508, 1.05717, 0.38812 },
    .{ 1.02037, 1.61036, 0.19139, 0.06672 },
    .{ -2.75633, -1.70813, -0.13485, 0.02974 },
    .{ 0.73811, 0.26252, -0.50492, -0.10200 },
    .{ -0.06271, -0.11484, 0.21114, -0.02647 },
    .{ 0.73459, 1.47010, 0.75434, 0.32326 },
    .{ -3.64341, -1.86037, 0.32394, 0.19748 },
    .{ 0.76219, 1.88604, 1.12112, 0.33694 },
    .{ -2.35575, -1.79804, -0.71136, -0.12757 },
    .{ -0.13854, -0.44057, -0.05141, -0.01025 },
    .{ -0.17197, 0.57767, 0.55014, 0.23314 },
    .{ -1.00521, -0.64844, -0.47247, -0.10708 },
};

const green = [_]Response{
    .{ 0.07548, 0.03983, 0.04266, 0.04576 },
    .{ -0.09769, -0.10177, -0.09781, -0.05037 },
    .{ 0.01043, 0.02874, 0.02421, 0.02153 },
    .{ -0.01235, -0.02140, -0.02388, -0.01769 },
    .{ -0.04226, -0.13124, -0.05221, -0.10117 },
    .{ 0.33130, 0.31219, 0.13899, 0.13034 },
    .{ 0.02014, -0.05853, -0.03671, -0.07773 },
    .{ 0.08072, 0.07869, 0.06158, 0.07395 },
    .{ 0.00951, 0.01702, 0.01451, 0.01349 },
    .{ -0.06268, -0.08007, -0.10258, -0.05461 },
    .{ 0.03913, 0.09692, 0.10864, 0.09320 },
    .{ -0.11640, -0.12894, -0.13289, -0.08541 },
    .{ -0.00711, 0.02047, 0.02404, 0.02423 },
    .{ -0.00788, -0.02526, -0.02858, -0.02252 },
    .{ 0.01555, -0.00214, -0.00432, -0.02209 },
    .{ 0.04825, 0.03756, 0.03294, 0.04651 },
    .{ 0.01964, 0.00672, -0.00483, -0.00662 },
    .{ 0.02304, 0.02419, 0.01528, 0.01606 },
    .{ 0.01418, 0.02837, 0.02792, 0.01800 },
    .{ 0.00191, -0.00983, -0.01327, -0.00792 },
    .{ -0.00568, 0.02547, 0.02161, 0.02086 },
    .{ -0.01073, -0.02810, -0.02750, -0.01863 },
    .{ -0.01117, 0.00306, 0.00154, 0.00205 },
    .{ 0.00306, -0.00686, -0.01182, -0.01386 },
    .{ -1.35952, 0.20291, 0.77377, 0.20733 },
    .{ 0.12280, -0.16080, 0.04766, 0.02819 },
    .{ -0.71376, -0.33104, 0.02282, 0.03845 },
    .{ -0.28429, -0.03373, 0.03226, -0.03529 },
    .{ 0.47014, 0.43927, 0.00227, -0.06893 },
    .{ 0.21071, -0.29345, -0.02307, -0.02359 },
    .{ -2.22006, -0.70252, 0.40150, 0.09137 },
    .{ 0.21762, 0.00304, 0.04119, 0.06294 },
    .{ -1.64423, -0.74909, 0.25890, 0.12194 },
    .{ 0.30586, 0.28031, 0.23273, 0.08020 },
    .{ -0.99239, -0.55316, -0.11568, 0.02946 },
    .{ -0.31413, -0.41631, -0.06091, -0.00784 },
    .{ 1.43455, 1.18415, 0.27625, 0.02364 },
    .{ 0.08904, -0.24312, 0.03359, -0.02076 },
    .{ -0.01816, -0.40528, -0.13164, -0.00421 },
    .{ -0.07307, -0.32814, -0.15489, -0.01752 },
    .{ -0.97781, -0.53900, -0.10314, 0.03345 },
    .{ 0.05854, -0.03706, 0.10746, 0.02425 },
    .{ -0.82228, -0.32870, -0.07367, 0.03322 },
    .{ 0.17214, 0.06671, 0.05698, 0.03750 },
    .{ -0.47916, -0.31809, 0.00838, 0.07983 },
};

const blue = [_]Response{
    .{ 0.53648, 0.33659, 0.13854, 0.11124 },
    .{ -0.43132, -0.57982, -0.37281, -0.26591 },
    .{ 0.12945, 0.12898, 0.09266, 0.06616 },
    .{ 0.01063, -0.00390, -0.01987, -0.01232 },
    .{ 0.07226, 0.13216, 0.13266, 0.13922 },
    .{ 0.27417, 0.31428, 0.18349, 0.10031 },
    .{ 0.04727, 0.14612, 0.08829, 0.10770 },
    .{ -0.00231, 0.02742, 0.01863, 0.00384 },
    .{ -0.12105, -0.26267, -0.18624, -0.10261 },
    .{ 0.04105, 0.08168, 0.05920, 0.01470 },
    .{ 0.02732, 0.00345, -0.01263, 0.03449 },
    .{ 0.01053, 0.04413, 0.02772, 0.00609 },
    .{ -0.03774, -0.02497, -0.02448, -0.04486 },
    .{ 0.03798, 0.02057, 0.02966, 0.03380 },
    .{ -0.56762, 2.05786, 1.08866, 0.22343 },
    .{ 0.37593, 0.11826, -0.03068, 0.02053 },
    .{ -2.53146, -2.36732, -0.63035, -0.12900 },
    .{ 1.00030, 0.77987, 0.47598, 0.28828 },
    .{ -0.94095, -1.08151, 0.17349, 0.03049 },
    .{ 0.55127, -0.11091, 0.14755, 0.04888 },
    .{ -1.94708, -0.65117, 0.06793, -0.04874 },
    .{ 0.31551, 0.04347, 0.06452, 0.16577 },
    .{ -1.31641, -1.97718, -0.51454, -0.16660 },
    .{ -0.34950, -0.59003, -0.28813, 0.01312 },
    .{ 0.00359, -0.03721, 0.12236, 0.16541 },
    .{ -0.92714, -0.36805, -0.26307, -0.09125 },
};

pub fn mirror(p: usize, radius: usize, size: usize) usize {
    if (p < radius) return radius - p;
    const x = p - radius;
    return if (x < size) x else 2 * (size - 1) - x;
}

// The primary mosaic is still in sensor order, even for a rotated image.
// Mirror the crop, excluding its edge sample, just like the grey plane.
pub fn capture(dst: []u16, src: []const u16, stride: usize, w: usize, h: usize) void {
    std.debug.assert(dst.len == (w + 8) * (h + 8));
    for (0..h + 8) |y| {
        const row = src[mirror(y, 4, h) * stride ..][0..w];
        for (0..w + 8) |x| dst[y * (w + 8) + x] = row[mirror(x, 4, w)];
    }
}

fn symmetric(a: []const u16, i: usize, dy: usize, dx: usize) f64 {
    const sum = @as(u32, a[i - dy - dx]) + a[i - dy + dx] + a[i + dy - dx] + a[i + dy + dx];
    return @as(f64, @floatFromInt(sum)) / 4;
}

pub fn group(i: usize, stride: usize, data: []const u16, comptime row: usize, comptime col: usize, comptime y: usize, comptime x: usize) f64 {
    if (row == 1 and col == 0) return symmetric(data, i, x * stride, y);
    const a = symmetric(data, i, y * stride, x);
    if (row != col or x == y) return a;
    return (a + symmetric(data, i, x * stride, y)) / 2;
}

// Estimate local chromaticity without demosaicing. Normalise the two
// parities independently on each axis of a sigma 1.5 Gaussian.
const gaussian = blk: {
    var a: [5]f64 = undefined;
    for (0..5) |i| a[i] = @exp(-@as(f64, @floatFromInt(i * i)) / 4.5) * (if (i == 0) @as(f64, 1) else 2);
    const totals = [_]f64{ a[0] + a[2] + a[4], a[1] + a[3] };
    for (&a, 0..) |*v, i| v.* /= totals[i % 2];
    break :blk a;
};

fn responseAt(response: Response, level: f64) f64 {
    const lo: usize = @intFromFloat(@min(2, level));
    const fraction = level - @as(f64, @floatFromInt(lo));
    const knots: [4]f64 = response;
    return knots[lo] * (1 - fraction) + knots[lo + 1] * fraction;
}

fn slope(d: f64) f64 {
    const t = d / 256;
    return d / (1 + t * t);
}

// Reuse the padded grey allocation for the second reconstruction.
fn combine(pixels: []Pixel, width: usize, plane: []const u16, mix: []const u32) void {
    const height = pixels.len / width;
    for (pixels, 0..) |*p, i| {
        const x = i % width;
        const y = i / width;
        const z: f64 = @floatFromInt(plane[i]);
        var detail: f64 = 0;
        for ([_]usize{
            mirror(y, 1, height) * width + x,
            mirror(y + 2, 1, height) * width + x,
            y * width + mirror(x, 1, width),
            y * width + mirror(x + 2, 1, width),
        }) |j| detail += slope(z - @as(f64, @floatFromInt(plane[j])));
        const corrected = z + detail * (5.0 / 128.0);
        const w = @as(f64, @floatFromInt(mix[i])) / (4096 * 81);
        // If sharpening clips, keep the input to both reconstructions.
        // Using the balanced base here would suppress near-white texture.
        const base: f64 = @floatFromInt(p[2]);
        p[1] = retain(p[0], base + w * (corrected - base));
        p[0] = p[2];
    }
}

const Window = struct {
    gray: []const u16,
    raw: []const u16,
    stride: usize,
    i: usize,

    fn tint(self: Window, neutral: [3]f64, black: [4]u16, comptime row: usize, comptime col: usize) f64 {
        var channels = [_]f64{ 0, 0, 0, 0 };
        inline for (0..5) |y| {
            inline for (0..5) |x| {
                const p = 2 * (row ^ (y % 2)) + (col ^ (x % 2));
                channels[p] += symmetric(self.raw, self.i, y * self.stride, x) * gaussian[y] * gaussian[x];
            }
        }
        const r = (channels[0] - @as(f64, @floatFromInt(black[0]))) / neutral[0];
        const g = (channels[1] + channels[2] - @as(f64, @floatFromInt(black[1])) - @as(f64, @floatFromInt(black[3]))) / (2 * neutral[1]);
        const b = (channels[3] - @as(f64, @floatFromInt(black[2]))) / neutral[2];
        return std.math.clamp(2 + 10 * (r - b) / @max(64, r + g + b), 0, 4);
    }

    fn estimate(self: Window, neutral: [3]f64, black: [4]u16, comptime row: usize, comptime col: usize) struct { mean: f64, delta: f64, fine: f64, mix: u32 } {
        const weights = if (row != col) green else if (row == 0) red else blue;
        const z: f64 = @floatFromInt(self.gray[self.i]);
        var total = z;
        var features: [weights.len]f64 = undefined;
        comptime var k = 0;
        inline for (0..5) |y| {
            inline for (0..5) |x| {
                if ((x == 0 and y == 0) or (row == col and y > x)) continue;
                const g = group(self.i, self.stride, self.gray, row, col, y, x);
                const sites = (if (x == 0 or y == 0) 2 else 4) * (if (row == col and x != y) 2 else 1);
                total += g * sites;
                features[k] = g - z;
                k += 1;
            }
        }
        // The anchors are the nearest group of the same Bayer colour.
        // Both groups contain the same proportion of each green plane,
        // so the per-plane black levels cancel before white balance.
        inline for (0..5) |y| {
            inline for (0..5) |x| {
                if ((x < 2 and y < 2) or (row == col and y > x)) continue;
                const a = group(self.i, self.stride, self.raw, row, col, y, x);
                const b = group(self.i, self.stride, self.raw, row, col, y % 2, x % 2);
                const channel = (row ^ (y % 2)) + (col ^ (x % 2));
                // Both green kernels use the (0,1) orientation, including
                // channel selection. The second transposes its coordinates.
                const plane = if (row == col) channel else (y % 2) + (1 ^ (x % 2));
                features[k] = (a - b) / neutral[plane];
                k += 1;
            }
        }
        comptime std.debug.assert(k == weights.len);
        const avg = total / 81;
        const level = std.math.clamp(avg / 16384 - 0.5, 0, 3);
        const table = @import("canon_mono_weights.zig");
        const filters = if (row != col) &table.green else if (row == 0) &table.red else &table.blue;
        const chroma = self.tint(neutral, black, row, col);
        const first: usize = @intFromFloat(@min(3, chroma));
        const fraction = chroma - @as(f64, @floatFromInt(first));
        var base: Response = @splat(0);
        var left: Response = @splat(0);
        var right: Response = @splat(0);
        for (features, weights, filters[first], filters[first + 1]) |f, a, b, c| {
            const v: Response = @splat(f);
            base += a * v;
            left += b * v;
            right += c * v;
        }
        // Store the exact 9x9 sum on the transition between 16384 and
        // 20480. The blend follows the grey-domain edge limiter.
        return .{
            .mean = avg,
            .delta = responseAt(base, level),
            .fine = responseAt(left, level) * (1 - fraction) + responseAt(right, level) * fraction,
            .mix = @intFromFloat(std.math.clamp(total - 16384 * 81, 0, 4096 * 81)),
        };
    }

    fn correct(self: Window, sensor: Sensor, comptime row: usize, comptime col: usize, pixel: *Pixel) u32 {
        const code = self.gray[self.i];
        if (code == 0 or code == 65535) return 0;
        const z: f64 = @floatFromInt(code);
        const q = self.estimate(sensor.neutral, sensor.black, row, col);
        const gain = std.math.clamp((q.mean - 24576) / 8192, 0, 1);
        const change = q.delta + (z - q.mean) * gain / 16;
        const fade = @min(1, (65535 - q.mean) / 3072);
        const t = change / 2048;
        pixel[1] = retain(code, z + fade * change / (1 + t * t));
        const u = q.fine / 8192;
        pixel[2] = retain(code, z + fade * q.fine / (1 + u * u));
        return q.mix;
    }
};

pub fn retain(original: u16, value: f64) u16 {
    if (original == 0 or original == 65535) return original;
    const q = quantize(std.math.clamp(value, 0, 65535));
    return if (q == 0 or q == 65535) original else q;
}

// Red holds the input, green the first pass, blue the result. Track the
// mean input and mean change in a moving 33x33 window. Remove the drift
// in shadows and near white, retaining the response in bright midtones.
const Sums = @Vector(2, i32);
fn values(pixel: Pixel) Sums {
    return .{ pixel[0], @as(i32, pixel[1]) - pixel[0] };
}

fn balance(columns: []Sums, pixels: []Pixel, width: usize) void {
    const height = pixels.len / width;
    const radius = 16;
    const side = 2 * radius + 1;
    @memset(columns, @splat(0));
    for (0..side - 1) |j| {
        const start = mirror(j, radius, height) * width;
        for (columns, pixels[start..][0..width]) |*sum, p| sum.* += values(p);
    }
    for (0..height) |y| {
        const below = mirror(y + side - 1, radius, height) * width;
        const above = mirror(y, radius, height) * width;
        for (columns, pixels[below..][0..width]) |*sum, p| sum.* += values(p);
        var total: Sums = @splat(0);
        for (0..side - 1) |j| total += columns[mirror(j, radius, width)];
        for (pixels[y * width ..][0..width], 0..) |*p, x| {
            total += columns[mirror(x + side - 1, radius, width)];
            const avg = @as(f64, @floatFromInt(total[0])) / (side * side);
            const drift = @as(f64, @floatFromInt(total[1])) / (side * side);
            const amount = std.math.clamp(@max(40960 - avg, avg - 57344) / 8192, 0, 1);
            p[2] = if (p[0] == 0 or p[0] == 65535) p[0] else retain(p[0], @as(f64, @floatFromInt(p[1])) - amount * drift);
            total -= columns[mirror(x, radius, width)];
        }
        for (columns, pixels[above..][0..width]) |*sum, p| sum.* -= values(p);
    }
}

pub const Sensor = struct {
    raw: []u16,
    black: [4]u16,
    neutral: [3]f64,
};

pub fn refine(allocator: std.mem.Allocator, pixels: []Pixel, width: usize, orientation: u16, gray: []u16, sensor: Sensor) !void {
    const height = pixels.len / width;
    const w = if (orientation == 8) height else width;
    const h = if (orientation == 8) width else height;
    const stride = w + 8;
    if (sensor.raw.len != gray.len or gray.len != stride * (h + 8)) return error.InvalidDimensions;
    for (0..h + 8) |j| {
        const y = mirror(j, 4, h);
        for (0..w + 8) |k| {
            const x = mirror(k, 4, w);
            const i = if (orientation == 8) (w - 1 - x) * width + y else y * width + x;
            gray[j * stride + k] = pixels[i][0];
        }
    }
    {
        const mix = try allocator.alloc(u32, pixels.len);
        defer allocator.free(mix);
        inline for (0..2) |row| {
            inline for (0..2) |col| {
                var y: usize = row;
                while (y < h) : (y += 2) {
                    var x: usize = col;
                    while (x < w) : (x += 2) {
                        const window = Window{ .gray = gray, .raw = sensor.raw, .stride = stride, .i = (y + 4) * stride + x + 4 };
                        const i = if (orientation == 8) (w - 1 - x) * width + y else y * width + x;
                        mix[i] = window.correct(sensor, row, col, &pixels[i]);
                    }
                }
            }
        }
        const plane = gray[0..pixels.len];
        for (plane, pixels) |*v, p| v.* = p[2];
        const columns = try allocator.alloc(Sums, width);
        defer allocator.free(columns);
        balance(columns, pixels, width);
        combine(pixels, width, plane, mix);
    }
    try @import("canon_mono_transfer.zig").apply(allocator, pixels, width);
}

test "sensor residuals use same-colour anchors, transpose greens and interpolate between knots" {
    var raw: [81]u16 = @splat(2048);
    var gray: [81]u16 = @splat(32768);
    const window = Window{ .gray = &gray, .raw = &raw, .stride = 9, .i = 40 };
    const expected = [_]f64{ -63.35008, -10.21152, 23.80432, -12.58568 };
    const gray_expected = [_]f64{ -13.22244, -4.155705, -4.155705, -21.01302 };
    inline for (0..4) |p| {
        const neutral = [3]f64{ 0.5, 1, 0.25 };
        raw[41] += ([_]u16{ 64, 32, 16, 64 })[p];
        const right = window.estimate(neutral, @splat(2048), p / 2, p % 2);
        try std.testing.expectApproxEqAbs(expected[p], right.delta, 1e-7);
        raw[41] = 2048;
        @memset(&gray, 32767);
        gray[40] += 81;
        const centre = window.estimate(neutral, @splat(2048), p / 2, p % 2);
        try std.testing.expectEqual(32768, centre.mean);
        try std.testing.expectApproxEqAbs(gray_expected[p], centre.delta, 1e-7);
        @memset(&gray, 32768);
    }
}

test "recover sensor detail in the same crop for both orientations" {
    const w = 35;
    const h = 33;
    const stride = w + 8;
    var raw: [(w + 3) * h]u16 = @splat(65535);
    var crop: [stride * (h + 8)]u16 = undefined;
    var gray: [crop.len]u16 = undefined;
    var upright: [w * h]Pixel = undefined;
    var rotated: [w * h]Pixel = undefined;
    for (0..h) |y| {
        for (0..w) |x| {
            const i = y * w + x;
            raw[y * (w + 3) + x] = @intCast(2048 + (31 * i) % 601);
            const code: u16 = switch (i) {
                0 => 0,
                1 => 65535,
                else => 24576,
            };
            upright[i] = .{ code, code, code, @intCast(i) };
            rotated[(w - 1 - x) * h + y] = upright[i];
        }
    }
    capture(&crop, &raw, w + 3, w, h);
    try std.testing.expectEqual(raw[4 * (w + 3) + 4], crop[0]);
    try std.testing.expectEqual(raw[(h - 5) * (w + 3) + w - 5], crop[crop.len - 1]);
    const sensor = Sensor{ .raw = &crop, .black = @splat(2048), .neutral = .{ 0.5, 1, 0.75 } };
    try std.testing.expectError(error.InvalidDimensions, refine(std.testing.allocator, &upright, w, 1, gray[1..], sensor));
    try refine(std.testing.allocator, &upright, w, 1, &gray, sensor);
    try refine(std.testing.allocator, &rotated, h, 8, &gray, sensor);
    var changed: usize = 0;
    for (upright, 0..) |p, i| {
        try std.testing.expectEqual(p, rotated[(w - 1 - i % w) * h + i / w]);
        try std.testing.expectEqual(Pixel{ p[0], p[0], p[0], @intCast(i) }, p);
        if (i >= 2) {
            try std.testing.expect(p[0] > 0 and p[0] < 65535);
            if (p[0] != 24576) changed += 1;
        }
    }
    try std.testing.expect(changed > 0);
    try std.testing.expectEqual(0, upright[0][0]);
    try std.testing.expectEqual(65535, upright[1][0]);
}

test "constant drift is removed in shadows and fades out in bright midtones" {
    var pixels: [32 * 34]Pixel = undefined;
    var columns: [32]Sums = undefined;
    for ([_]u16{ 8192, 36864, 49152, 61440 }, [_]u16{ 0, 50, 100, 50 }) |code, offset| {
        @memset(&pixels, .{ code, code + 100, 0, 73 });
        balance(&columns, &pixels, 32);
        const v = code + offset;
        for (pixels) |p| try std.testing.expectEqual(Pixel{ code, code + 100, v, 73 }, p);
    }
}

test "the drift window reflects a near-corner change along both axes" {
    var pixels: [32 * 34]Pixel = @splat(.{ 8192, 8192, 0, 1 });
    var columns: [32]Sums = undefined;
    pixels[33][1] += 512;
    balance(&columns, &pixels, 32);
    try std.testing.expectEqual(8190, pixels[0][2]);
    try std.testing.expectEqual(8702, pixels[33][2]);
    try std.testing.expectEqual(8192, pixels[17 * 32 + 17][2]);
}

test "local tint subtracts the optical black of each CFA plane before white balance" {
    const gray: [81]u16 = @splat(32768);
    var raw: [81]u16 = undefined;
    const black = [4]u16{ 2047, 2048, 2047, 2046 };
    const neutral = [3]f64{ 0.5, 1, 0.25 };
    const window = Window{ .gray = &gray, .raw = &raw, .stride = 9, .i = 40 };
    inline for (0..4) |phase| {
        const row = phase / 2;
        const col = phase % 2;
        for (&raw, 0..) |*v, i| {
            const p = 2 * (row ^ ((i / 9) % 2)) + (col ^ ((i % 9) % 2));
            // After WB the plane means are 120, 100 and 80.
            v.* = ([_]u16{ 2107, 2148, 2146, 2067 })[p];
        }
        try std.testing.expectApproxEqAbs(2 + 4.0 / 3.0, window.tint(neutral, black, row, col), 1e-10);
        const flat = window.estimate(neutral, black, row, col);
        try std.testing.expectEqual(0, flat.fine);
        try std.testing.expectEqual(0, flat.delta);
        try std.testing.expectEqual(4096 * 81, flat.mix);
    }
}

test "near-white sharpening keeps the original code when the finer estimate clips" {
    var pixels: [9]Pixel = @splat(.{ 65512, 0, 65298, 123 });
    var fine: [9]u16 = @splat(65278);
    fine[4] = 65534;
    const mix: [9]u32 = @splat(4096 * 81);
    combine(&pixels, 3, &fine, &mix);
    try std.testing.expectEqual(Pixel{ 65298, 65512, 65298, 123 }, pixels[4]);
}
