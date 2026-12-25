//! High-ISO Q3 untouched imports. Work in Lab after lightness sharpening.
//! Six halo rows cover the response, blur and three-pixel comparison.
const std = @import("std");
const scene = @import("import_scene.zig");
const sdr = @import("sdr_profile.zig");
pub const halo = 6;

const Pixel = [3]u16;
const Lab = [3]f64;
const Vec = @Vector(3, f64);
fn scale(a: Vec, b: f64) Vec {
    return a * @as(Vec, @splat(b));
}

fn sq(x: f64) f64 {
    return x * x;
}

fn mean(a: Vec, b: Vec, c: Vec, d: Vec) Vec {
    return scale(a + b + c + d, 0.25);
}

fn spread(x: Vec, y: Vec, z: Vec, w: Vec, l: f64) f64 {
    return (sq(x[0] - l) + sq(y[0] - l) + sq(z[0] - l) + sq(w[0] - l)) / 4;
}

// Bound the calibration to the tested range. The gap above the separate
// low-ISO detail pass has no measured response.
pub fn supported(iso: u16) bool {
    return iso >= 3200 and iso <= 12500;
}

const Params = struct { iso: f64, blue: f64 };
fn distance(p: Vec, q: Vec) f64 {
    return sq(p[1] - q[1]) + sq(p[2] - q[2]);
}

// Protect ramps and thin edges with a flat direction. Measure colour
// variation separately along both axes before either detail pass.
fn mask(src: []const Lab, w: usize, i: usize) f64 {
    const p: Vec = src[i];
    const x = i % w;
    const l = i - @min(x, 1);
    const r = i + @min(w - 1 - x, 1);
    const top = if (i < w) i else i - w;
    const bottom = if (i + w >= src.len) i else i + w;
    const horizontal = distance(p, src[l]) + distance(p, src[r]);
    const vertical = distance(p, src[top]) + distance(p, src[bottom]);
    return std.math.clamp(p[0] / 8, 0, 1) * @min(1, 64 * @min(horizontal, vertical));
}

fn response(src: []const Lab, w: usize, i: usize, params: Params) Lab {
    const x = i % w;
    const y = i / w;
    const h = src.len / w;
    const l = i - @min(x, 1);
    const r = i + @min(w - 1 - x, 1);
    const up = @min(y, 1) * w;
    const down = @min(h - 1 - y, 1) * w;
    const p: Vec = src[i];
    const a = mean(src[l], src[r], src[i - up], src[i + down]);
    const b = mean(src[l - up], src[r - up], src[l + down], src[r + down]);
    const c = mean(src[i - @min(x, 2)], src[i + @min(w - 1 - x, 2)], src[i - @min(y, 2) * w], src[i + @min(h - y - 1, 2) * w]);
    // Three rings share weights across both axes and orientations.
    // Measure colour in the inner neighbourhood, giving the centre and
    // axial mean a quarter each and the diagonals the remaining half.
    const u = a - p;
    const v = b - p;
    const z = c - p;
    const colour = p + scale(v, 0.5) + scale(u, 0.25);
    // Binomial 3x3 L* variance gates the shadow correction. A constant
    // patch keeps its colour regardless of ISO or white balance.
    const dev = 0.5 * spread(src[l], src[r], src[i - up], src[i + down], p[0]) + 0.25 * spread(src[l - up], src[r - up], src[l + down], src[r + down], p[0]) - sq(0.5 * u[0] + 0.25 * v[0]);
    const variance = @max(0, dev);
    const t = (p[0] + 16) / 116;
    const linear = if (p[0] <= 8) p[0] * (3 * sq(6.0 / 29.0) / 116) else t * t * t;
    const active = @min(1, 2 * variance / (variance + 0.005 + sq(p[0] * 0.025)));
    const tone = active / (1 + 24 * linear);
    const m = params.iso * tone;
    // Regression of the local Lightroom residual against axial,
    // diagonal and two-pixel differences, rounded to units of 1/64.
    const dl = (-17 * u[0] - 2 * u[1] + 3 * u[2] + 19 * v[0] - 3 * v[1] - 4 * z[0] - z[1]) / 64 - 0.5 * tone;
    const da = (6 * u[1] + 2 * u[2] + 13 * v[1] - v[2] + 7 * z[1]) / 64 - 0.375 * m * (0.75 + 0.25 * std.math.clamp(colour[1], -1, 1));
    const db = (-3 * u[0] - 4 * u[1] - u[2] - v[1] + 14 * v[2] + 3 * z[2]) / 64 + params.blue * m * (1.5 + 0.75 * std.math.clamp(-colour[2] / 4, 0, 1));
    const amount = mask(src, w, i);
    return p + scale(Vec{ dl, da, db }, amount);
}

// Blur once before checking weak transitions over a wider span.
fn local(est: []const Lab, w: usize, i: usize) Lab {
    const x = i % w;
    const l = i - @min(x, 1);
    const r = i + @min(w - 1 - x, 1);
    const top = if (i < w) @as(usize, 0) else w;
    const bottom = if (i + w >= est.len) @as(usize, 0) else w;
    const m = mean(est[l], est[r], est[i - top], est[i + bottom]);
    const d = mean(est[l - top], est[r - top], est[l + bottom], est[r + bottom]);
    return scale(@as(Vec, est[i]) + d, 0.25) + scale(m, 0.5);
}

// Boost weak colour changes without increasing the gain at strong
// edges. Both scales read immutable estimates, including at strip seams.
fn restore(est: []const Lab, w: usize, i: usize, initial: Vec, radius: usize, gain: f64, limit: f64) Vec {
    const x = i % w;
    const y = i / w;
    const p: Vec = est[i];
    var out = initial;
    for ([_]usize{
        i - @min(x, radius),
        i + @min(w - 1 - x, radius),
        i - @min(y, radius) * w,
        i + @min(est.len / w - y - 1, radius) * w,
    }) |j| {
        const diff = p - @as(Vec, est[j]);
        const ratio = (sq(diff[1]) + sq(diff[2])) / sq(limit);
        const k = gain / (1 + ratio * ratio * ratio);
        out[1] += k * diff[1];
        out[2] += k * diff[2];
    }
    return out;
}

pub fn filter(allocator: std.mem.Allocator, table: *const [65536]f64, src: []const Pixel, w: usize, offset: usize, dst: [][4]u16, iso: u16, neutral: [3]f64) !void {
    std.debug.assert(supported(iso));
    // Normalise noise to ISO 8000. Increasing the blue gain for white
    // balance amplifies shadow colour errors, particularly in warm light.
    const params = Params{ .iso = @min(1.5, @as(f64, @floatFromInt(iso)) / 8000), .blue = @min(2.25, sq(0.4 / neutral[2])) };
    // The widest restore reads through i + 3 rows. The mask still needs
    // i - 1 row. Shift the two views by four rows plus one pixel so the
    // next blur replaces only an original that the mask has finished with.
    const shift = @min(src.len, 4 * w + 1);
    const storage = try allocator.alloc(Lab, src.len + shift);
    defer allocator.free(storage);
    const labs = storage[shift..];
    const broad = storage[0..src.len];
    const est = try allocator.alloc(Lab, src.len);
    defer allocator.free(est);
    for (src, labs) |code, *lab| lab.* = scene.toLab(sdr.decodePixel(table, code));
    for (est, 0..) |*val, i| val.* = response(labs, w, i, params);
    const ahead = 3 * w;
    for (broad[0..@min(src.len, offset + ahead)], 0..) |*val, i| val.* = local(est, w, i);
    for (dst, offset..) |*pixel, i| {
        if (i + ahead < broad.len) broad[i + ahead] = local(est, w, i + ahead);
        const original = src[i];
        pixel.* = .{ original[0], original[1], original[2], 65535 };
        const channels: @Vector(3, u16) = original;
        if (@reduce(.Min, channels) == 0 or @reduce(.Max, channels) == 65535) continue;
        const amount = mask(labs, w, i);
        if (amount == 0) continue;
        const fine = restore(est, w, i, est[i], 1, 0.109375 * amount, 0.3);
        const wide = restore(broad, w, i, @splat(0), 3, 0.0625 * amount, 1);
        const result: Lab = fine + wide;
        if (std.mem.eql(f64, &result, &labs[i])) continue;
        const rgb = scene.fromLab(result);
        const out: @Vector(3, u16) = .{ sdr.proPhoto(rgb[0]), sdr.proPhoto(rgb[1]), sdr.proPhoto(rgb[2]) };
        if (@reduce(.Min, out) > 0 and @reduce(.Max, out) < 65535) pixel.* = .{ out[0], out[1], out[2], 65535 };
    }
}

test "Q3 noise correction only covers the measured high ISO range" {
    for ([_]u16{ 0, 500, 800, 3199, 12501, 65535 }) |iso| try std.testing.expect(!supported(iso));
    for ([_]u16{ 3200, 5000, 6400, 8000, 12500 }) |iso| try std.testing.expect(supported(iso));
}

test "Q3 high ISO spatial response on an isolated colour impulse" {
    var src: [25]Lab = @splat(.{ 48, 2, -3 });
    src[12] = .{ 54, 6, -7 };
    // All ring differences equal (-6,-4,4). The variance fully opens the gate.
    const actual = response(&src, 5, 12, .{ .iso = 1, .blue = 1 });
    const expected = Lab{ 54.67030467800332, 4.37772850850249, -5.047621051014939 };
    for (expected, actual) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-10);
}

test "Q3 noise correction preserves clean steps and neutral ramps" {
    const alloc = std.testing.allocator;
    const table = try alloc.create([65536]f64);
    defer alloc.destroy(table);
    sdr.decodeTable(table);
    const width = 19;
    var in: [width * 15]Pixel = undefined;
    var out: [in.len][4]u16 = undefined;
    for (0..5) |kind| {
        for (&in, 0..) |*rgb, i| {
            const x = i % width;
            const y = i / width;
            const ramp: u16 = @intCast(5000 + 500 * x);
            rgb.* = switch (kind) {
                0 => @splat(ramp),
                1 => @splat(if (x < 9) 5000 else 9000),
                2 => if (y == 7) .{ 12000, 7000, 4000 } else .{ 3500, 7700, 11000 },
                3 => @splat(if (x + y < 14) 9000 else 4000),
                else => .{ 3000, 5000, 6000 },
            };
        }
        try filter(alloc, table, &in, width, 0, &out, 12500, .{ 0.5, 1, 0.25 });
        for (in, out) |pixel, result| try std.testing.expectEqual([4]u16{ pixel[0], pixel[1], pixel[2], 65535 }, result);
    }
}

test "Q3 high ISO preserves every channel endpoint and handles a one-pixel strip" {
    const alloc = std.testing.allocator;
    const table = try alloc.create([65536]f64);
    defer alloc.destroy(table);
    sdr.decodeTable(table);
    var in: [11 * 13]Pixel = undefined;
    var out: [in.len][4]u16 = undefined;
    var prng = std.Random.DefaultPrng.init(7193);
    for (&in, 0..) |*rgb, i| {
        for (rgb) |*code| code.* = prng.random().int(u16);
        if (i % 5 == 0) rgb[i % 3] = if (i % 2 == 0) 65535 else 0;
    }
    try filter(alloc, table, &in, 11, 0, &out, 8000, .{ 0.6, 1, 0.35 });
    var edits: usize = 0;
    for (in, out) |p, r| {
        for (p, r[0..3]) |a, b| {
            try std.testing.expectEqual(a == 0, b == 0);
            try std.testing.expectEqual(a == 65535, b == 65535);
            edits += @intFromBool(a != b);
        }
        try std.testing.expectEqual(65535, r[3]);
    }
    try std.testing.expect(edits > 0);
    try filter(alloc, table, in[1..2], 1, 0, out[0..1], 3200, .{ 0.6, 1, 0.35 });
    try std.testing.expectEqual(in[1], out[0][0..3].*);
}

test "Q3 high ISO reuses original Lab storage without changing a partial strip" {
    const alloc = std.testing.allocator;
    const table = try alloc.create([65536]f64);
    defer alloc.destroy(table);
    sdr.decodeTable(table);
    const w = 11;
    const n = 19 * w;
    var src: [n]Pixel = undefined;
    // A subtle vertical stripe has no vertical variation. If the blur
    // overwrites the top neighbour one pixel early, the mask opens.
    for (&src, 0..) |*rgb, i| rgb.* = if (i % w == 5) .{ 30100, 30000, 30000 } else @splat(30000);
    const neutral = [3]f64{ 0.5, 1, 0.3 };
    var scratch: [2 * n + 4 * w + 1]Lab = undefined;
    var buf = std.heap.FixedBufferAllocator.init(std.mem.asBytes(&scratch));
    var part: [5 * w + 1][4]u16 = undefined;
    const start = halo * w + 2;
    try filter(buf.allocator(), table, &src, w, start, &part, 6400, neutral);
    for (part, src[start..][0..part.len]) |pixel, original| try std.testing.expectEqual(original, pixel[0..3].*);
}
