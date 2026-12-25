//! Colour detail for controlled neutral and Adobe Color
//! renders. Operate on a single D50 ProPhoto strip, in linear light.
const std = @import("std");
const scene = @import("import_scene.zig");
const Pixel = [3]f64;
const Vec = @Vector(3, f64);
const Pair = @Vector(2, f64);

fn product(z: Vec) Vec {
    return z * Vec{ z[1], z[2], z[0] };
}

fn sq(x: Pair) f64 {
    return @reduce(.Add, x * x);
}

// Scale all three changes together to preserve Y. Leave at least half
// the nearest channel's headroom, including when a change leaves gamut.
fn bounded(src: Pixel, dst: Pixel) Pixel {
    var room: f64 = 1;
    var change: f64 = 0;
    for (src, dst) |a, b| {
        room = @min(room, a, 1 - a);
        change = @max(change, @abs(b - a));
    }
    if (change <= 0.5 * room) return dst;
    const t = 0.5 * room / change;
    var result: Pixel = undefined;
    for (&result, src, dst) |*v, a, b| v.* = a + t * (b - a);
    return result;
}

pub const Mode = enum { standard, gr3, zr, zr_plus_one };

fn adjust(lab: []const Pixel, linear: []const Pixel, width: usize, i: usize, mode: Mode) Pixel {
    const src = linear[i];
    if (scene.atEndpoint(src)) return src;
    const point = lab[i];
    const c: Pair = .{ point[1], point[2] };
    var m: Vec = @splat(0);
    var rgb: Vec = @splat(0);
    var square: Vec = @splat(0);
    var cross: Vec = @splat(0);
    var light: f64 = 0;
    const x = i % width;
    const rows = [_]usize{ if (i < width) i else i - width, i, if (i + width >= lab.len) i else i + width };
    const weights = [_]f64{ 0.25, 0.5, 0.25 };
    for (rows, weights) |y, wy| {
        const cols = [_]usize{ if (x == 0) y else y - 1, y, if (x + 1 == width) y else y + 1 };
        for (cols, weights) |k, wx| {
            const w = wx * wy;
            const pixel: Vec = linear[k];
            const weight: Vec = @splat(w);
            m += weight * @as(Vec, lab[k]);
            rgb += weight * pixel;
            square += weight * pixel * pixel;
            cross += weight * product(pixel);
            light += w * lab[k][0] * lab[k][0];
        }
    }
    // All linear mixtures of two colours lie on a line, including
    // antialiased edges. Their covariance has rank at most one, so
    // its three principal 2x2 minors vanish. Scale the regulariser
    // by the inverse squared Lab slope, held constant in the toe.
    const variance = square - rgb * rgb;
    const cov = cross - product(rgb);
    const trace = @reduce(.Add, variance);
    const minors = @reduce(.Add, product(variance) - cov * cov);
    if (minors <= 0 or trace <= 0) return src;
    const f = @max(24.0, m[0] + 16) / 116;
    const gate = minors / (minors + 0.0001 * trace * f * f * f * f);

    // Restore the a*, b* detail predicted by the local L* change.
    // Pull towards proportional colour only in regions with contrast.
    // Attenuate around neutrals and bound the shift in Lab units.
    const v = @max(0, light - m[0] * m[0]);
    const mean = Pair{ m[1], m[2] };
    const contrast = point[0] - m[0];
    const shift = mean * @as(Pair, @splat(contrast / (16 + m[0])));
    const d = mean + shift - c;
    // The GR III colour pass responds to the centre pixel's contrast.
    // A flat centre beside an edge gets no correction from its neighbours.
    const strength = contrast * contrast / (contrast * contrast + 4);
    const pull = switch (mode) {
        .standard, .zr, .zr_plus_one => 0.2 * v / (v + 16),
        .gr3 => 0.5 * strength,
    };
    const delta = shift + d * @as(Pair, @splat(pull));
    // The denominator limits the shift to four Lab units on the GR III
    // and two on the standard pass, before the gamut guard.
    const scale: f64 = if (mode == .gr3) 64 else 16;
    const weight = if (mode == .gr3) gate * strength else gate;
    const gain = weight * sq(c) / (sq(c) + sq(d) + 4) / (1 + sq(delta) / scale);
    var out = c + delta * @as(Pair, @splat(gain));
    if ((mode == .zr or mode == .zr_plus_one) and point[0] < 42) {
        // Weak chroma differences can disappear under the ZR shadow Look.
        // Restore them between immediate neighbours. At larger distances
        // in a*, b* the regularised pull towards the local mean dominates.
        var weak: Pair = @splat(0);
        for ([_]usize{ rows[0], rows[2], if (x == 0) i else i - 1, if (x + 1 == width) i else i + 1 }) |j| {
            const diff = c - Pair{ lab[j][1], lab[j][2] };
            const falloff = 1 + 8 * sq(diff);
            weak += diff / @as(Pair, @splat(falloff * falloff));
        }
        const u = c - mean;
        const r = sq(u);
        const pullback = r / (0.5 + r) / (1 + r / 4);
        // Fade from L* 32 to 42 (one eighth linear Y). Keep midtones
        // on the standard detail pass, especially at strong mixed edges.
        // As for the standard pass, do not tint a neutral centre.
        const chroma = sq(c) / (sq(c) + 0.125);
        // Limit noise enhancement when lifting weak shadows by one stop.
        const t = @min(1, @max(0, (point[0] - 16) / 8));
        const signal = if (mode == .zr_plus_one) t * t * (3 - 2 * t) else 1;
        const amount = signal * gate * chroma * @min(1, (42 - point[0]) / 10) / 32;
        out += (weak - u * @as(Pair, @splat(pullback))) * @as(Pair, @splat(amount));
    }
    return bounded(src, scene.fromLab(.{ point[0], out[0], out[1] }));
}

// Supply one extra row on either side except at the image boundaries.
pub export fn sg_colour_detail(input: [*]const Pixel, n: usize, output: [*]Pixel, len: usize, width: usize, top: usize) c_int {
    if (n > std.math.maxInt(usize) / @sizeOf(Pixel) or len > n) return 1;
    return render(input[0..n], output[0..len], width, top, .standard);
}

pub fn render(input: []const Pixel, output: []Pixel, width: usize, top: usize, mode: Mode) c_int {
    const n = input.len;
    if (width == 0 or n == 0 or n % width != 0 or output.len % width != 0 or top > 1 or output.len > n - top * width) return 1;
    const allocator = std.heap.page_allocator;
    const lab = allocator.alloc(Pixel, n) catch return 2;
    defer allocator.free(lab);
    for (input, lab) |src, *dst| dst.* = scene.toLab(src);
    for (output, top * width..) |*p, i| p.* = adjust(lab, input, width, i, mode);
    return 0;
}

test "a colour change outside gamut is reduced along a single linear RGB direction" {
    const src: Pixel = .{ 0.25, 0.5, 0.875 };
    try std.testing.expectEqual(Pixel{ 0.28125, 0.4375, 0.890625 }, bounded(src, .{ 0.5, 0, 1 }));
    try std.testing.expectEqual(Pixel{ 0.3125, 0.4375, 0.875 }, bounded(src, .{ 1.25, -0.5, 0.875 }));
    try std.testing.expectEqual(src, bounded(src, src));
}

test "colour detail validates strip dimensions and replicates a single pixel" {
    const input = [_]Pixel{.{ 0.6, 0.25, 0.75 }};
    var output: [1]Pixel = undefined;
    try std.testing.expectEqual(1, sg_colour_detail(&input, 1, &output, 1, 0, 0));
    try std.testing.expectEqual(1, sg_colour_detail(&input, 1, &output, 1, 1, 1));
    try std.testing.expectEqual(1, sg_colour_detail(&input, 1, &output, 1, 2, 0));
    try std.testing.expectEqual(0, sg_colour_detail(&input, 1, &output, 1, 1, 0));
    try std.testing.expectEqual(input, output);
}

test "ZR restores faint shadow colour differences and leaves midtones alone" {
    var lab: [9]Pixel = @splat(.{ 28, 0, 0 });
    lab[4][1] = 0.16;
    lab[0][2] = 0.3;
    lab[8][2] = -0.3;
    var linear: [9]Pixel = undefined;
    for (&linear, lab) |*p, v| p.* = scene.fromLab(v);
    const regular = adjust(&lab, &linear, 3, 4, .standard);
    const shadow = adjust(&lab, &linear, 3, 4, .zr);
    try std.testing.expect(scene.toLab(shadow)[1] > scene.toLab(regular)[1]);
    try std.testing.expectEqual(shadow, adjust(&lab, &linear, 3, 4, .zr_plus_one));
    try std.testing.expectApproxEqAbs(scene.luminance(regular), scene.luminance(shadow), 1e-12);
    for (&linear, &lab) |*p, *v| {
        v[0] = 42;
        p.* = scene.fromLab(v.*);
    }
    try std.testing.expectEqual(adjust(&lab, &linear, 3, 4, .standard), adjust(&lab, &linear, 3, 4, .zr));
}

test "ZR leaves a neutral centre untinted between mixed colours" {
    var lab: [9]Pixel = @splat(.{ 28, 0, 0 });
    lab[0] = .{ 28, 6, 8 };
    lab[2] = .{ 28, -6, 8 };
    lab[6] = lab[2];
    lab[8] = lab[0];
    var linear: [9]Pixel = undefined;
    for (&linear, lab) |*p, v| p.* = scene.fromLab(v);
    try std.testing.expectEqual(adjust(&lab, &linear, 3, 4, .standard), adjust(&lab, &linear, 3, 4, .zr));
}

test "lifted ZR detail fades in above the deepest shadows" {
    for ([_]f64{ 16, 20, 24 }) |light| {
        var lab: [9]Pixel = @splat(.{ light, 0, 0 });
        lab[4][1] = 0.16;
        lab[0][2] = 0.3;
        lab[8][2] = -0.3;
        var linear: [9]Pixel = undefined;
        for (&linear, lab) |*p, v| p.* = scene.fromLab(v);
        const plain = scene.toLab(adjust(&lab, &linear, 3, 4, .standard))[1];
        const full = scene.toLab(adjust(&lab, &linear, 3, 4, .zr))[1];
        const lifted = scene.toLab(adjust(&lab, &linear, 3, 4, .zr_plus_one))[1];
        try std.testing.expect(full > plain);
        try std.testing.expectApproxEqAbs(plain + (full - plain) * (light - 16) / 8, lifted, 1e-10);
    }
}
