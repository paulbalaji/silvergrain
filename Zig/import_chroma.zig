//! Offline experiment on D50 Lab strips for untouched import comparisons.
const std = @import("std");
const Pixel = [3]f64;
const Vec = @Vector(3, f64);
const Pair = @Vector(2, f64);

const Statistic = enum { chroma_moments, lab, lightness_products };

fn average(left: Vec, centre: Vec, right: Vec) Vec {
    return (left + right + centre * @as(Vec, @splat(2))) * @as(Vec, @splat(0.25));
}

// Separable triangular filter. Apply [1,2,1]/4 at strides 1, 2, 4 in
// that order on each axis. Pad the original samples once, not each pass.
// Radius 7 also writes the radius-3 blur to medium with three columns
// of padding per side. Smaller radii leave medium unused.
fn blurRow(comptime radius: usize, rows: [2 * radius + 1][]const Pixel, work: []Pixel, comptime stat: Statistic, medium: ?[]Pixel) []Pixel {
    const width = rows[0].len;
    const pad = (work.len - width) / 2;
    for (work[pad..][0..width], 0..) |*dst, x| {
        var col: [rows.len]Vec = undefined;
        inline for (rows, 0..) |row, j| {
            col[j] = row[x];
            if (stat != .chroma_moments) col[j][0] += 16;
            if (stat == .lightness_products) col[j] *= @as(Vec, @splat(col[j][0]));
        }
        comptime var remaining = rows.len;
        inline for (.{ 1, 2, 4 }) |step| {
            if (step <= radius) {
                // Just before the stride-4 pass, the centre of nine
                // partial sums is the radius-3 vertical blur.
                if (step == 4) medium.?[x + 3] = col[4];
                remaining -= 2 * step;
                inline for (0..remaining) |j|
                    col[j] = average(col[j], col[j + step], col[j + 2 * step]);
            }
        }
        dst.* = col[0];
    }
    if (radius == 7) _ = horizontal(3, medium.?, 3);
    return horizontal(radius, work, pad);
}

fn horizontal(comptime radius: usize, work: []Pixel, pad: usize) []Pixel {
    const width = work.len - 2 * pad;
    @memset(work[0..pad], work[pad]);
    @memset(work[pad + width ..], work[pad + width - 1]);
    var line = work;
    inline for (.{ 1, 2, 4 }) |step| {
        if (step <= radius) {
            line = line[0 .. line.len - 2 * step];
            for (line, 0..) |*dst, x|
                dst.* = average(work[x], work[x + step], work[x + 2 * step]);
        }
    }
    return line;
}

// Index y in the image with seven virtual rows on either end. This
// allows the centre itself to fall outside the input for fine moments.
fn sourceRows(comptime radius: usize, input: []const Pixel, width: usize, padded_y: usize) [2 * radius + 1][]const Pixel {
    var rows: [2 * radius + 1][]const Pixel = undefined;
    for (&rows, 0..) |*row, j| {
        const y = @min((padded_y + j) -| (7 + radius), input.len / width - 1);
        row.* = input[y * width ..][0..width];
    }
    return rows;
}

// Normalise the blurred a*, b* pair by its blurred L* + 16. This
// preserves proportional colour across edges in lightness.
fn chroma(sample: Pixel, lightness: f64) Pair {
    const scale = (lightness + 16) / sample[0];
    return .{ sample[1] * scale, sample[2] * scale };
}

// Local linear chroma regression, regularised towards chromaticity
// preservation across lightness changes. Moments use L + 16.
fn guide(mean: Pixel, second: Pixel, l: f64, prior: Pair, penalty: f64) Pair {
    const variance = @max(0, second[0] - mean[0] * mean[0]);
    // Subtract the covariance already explained by proportional colour.
    const correction = (l + 16 - mean[0]) / (variance + penalty);
    const ratio = second[0] / mean[0];
    const cross = Pair{ second[1] - ratio * mean[1], second[2] - ratio * mean[2] };
    return prior + cross * @as(Pair, @splat(correction));
}

// Interpolate between the two estimates in the a*, b* plane. For
// residual r = original - base and direction d = guided - base, minimise
// |r - t*d|² + |r|²*(1 - t)² on [0,1]. When the base already matches
// the input (e.g. a thin neutral line), reject the correction. Otherwise
// avoid steering the result too strongly towards a noisy single sample.
fn boundedChroma(original: Pair, base: Pair, guided: Pair) Pair {
    const delta = guided - base;
    const residual = original - base;
    const length_sq = @reduce(.Add, delta * delta);
    if (length_sq == 0) return base;
    const energy = @reduce(.Add, residual * residual);
    const dot = @reduce(.Add, delta * residual);
    const t = std.math.clamp((dot + energy) / (length_sq + energy), 0, 1);
    return base + delta * @as(Pair, @splat(t));
}

/// Input is the output strip plus seven rows above and below, shortened
/// only at frame edges. top counts the supplied rows above the first output.
/// Output is separate. At a frame edge repeat the nearest original pixel.
pub fn filter(allocator: std.mem.Allocator, input: []const Pixel, output: []Pixel, width: usize, top: usize) !void {
    return filterStrip(allocator, input, output, width, top, null);
}

/// In scene space, approximate shot noise variance in Lab by ISO / (L* + 16).
/// The derivative of the cube root scales as Y^(-2/3), so variance proportional
/// to Y becomes proportional to Y^(-1/3). Stop at the linear Lab toe.
/// The scale is an offline estimate for the ISO 100–500 controls.
fn noiseVariance(iso: ?u16, lightness: f64) f64 {
    const sensitivity = iso orelse return 2.25;
    const gain = @as(f64, @floatFromInt(std.math.clamp(sensitivity, 100, 500))) / 100;
    return gain * (48 / @max(24, lightness + 16));
}

pub fn filterStrip(allocator: std.mem.Allocator, input: []const Pixel, output: []Pixel, width: usize, top: usize, iso: ?u16) !void {
    if (width == 0 or input.len == 0 or input.len % width != 0 or output.len % width != 0)
        return error.InvalidDimensions;
    const height = input.len / width;
    const count = output.len / width;
    if (top > height or count > height - top) return error.InvalidDimensions;
    if (count == 0) return;
    // Seven rolling rows of fine-scale moments and five work rows.
    const stride = width + 14;
    const scratch = try allocator.alloc(Pixel, 12 * stride);
    defer allocator.free(scratch);
    var moments: [7][]const Pixel = undefined;
    for (0..count + 6) |r| {
        const rows = sourceRows(1, input, width, top + r + 4);
        // The variance window extends three pixels beyond the output,
        // so compute fine-scale chroma there too, even outside the frame.
        const line = blurRow(1, rows, scratch[(r % 7) * stride ..][0 .. width + 8], .lab, null);
        for (line, 0..) |*v, x| {
            const l = rows[1][@min(x -| 3, width - 1)][0];
            const c = chroma(v.*, l);
            v.* = .{ c[0], c[1], @reduce(.Add, c * c) };
        }
        if (r < 6) continue;
        const y = r - 6;
        for (&moments, 0..) |*row, j|
            row.* = scratch[((y + j) % 7) * stride ..][0 .. width + 6];
        const mean = blurRow(3, moments, scratch[7 * stride ..][0 .. width + 6], .chroma_moments, null);
        const far_rows = sourceRows(7, input, width, top + y + 7);
        const medium = scratch[8 * stride ..][0 .. width + 6];
        const medium_products = scratch[10 * stride ..][0 .. width + 6];
        const coarse = blurRow(7, far_rows, scratch[9 * stride ..][0..stride], .lab, medium);
        const coarse_products = blurRow(7, far_rows, scratch[11 * stride ..], .lightness_products, medium_products);
        for (output[y * width ..][0..width], 0..) |*dst, x| {
            const l = input[(top + y) * width + x][0];
            const m = mean[x];
            const variance = @max(0, m[2] - (m[0] * m[0] + m[1] * m[1]));
            const fine: Pair = moments[3][x + 3][0..2].*;
            const mid = chroma(medium[x], l);
            const wide = chroma(coarse[x], l);
            const noise = noiseVariance(iso, l);
            const fine_divisor: Pair = @splat(1 + variance / (4 * noise));
            const base = fine + (mid - fine) / fine_divisor +
                (wide - mid) / @as(Pair, @splat(1 + variance / noise));

            // Regularise the smaller neighbourhood more strongly. The
            // 12 and 6 L* scales are for this offline import treatment.
            const guided_mid = guide(medium[x], medium_products[x], l, mid, 12 * 12);
            const guided_wide = guide(coarse[x], coarse_products[x], l, wide, 6 * 6);
            // The 15x15 blur can reach colour edges outside the 7x7
            // variance window. Limit the wider contribution there.
            const gap = guided_wide - guided_mid;
            const distance_sq = @reduce(.Add, gap * gap);
            const guided = fine + (guided_mid - fine) / fine_divisor +
                gap / @as(Pair, @splat(1 + @max(variance, distance_sq) / noise));
            const c = boundedChroma(input[(top + y) * width + x][1..3].*, base, guided);
            dst.* = .{ l, c[0], c[1] };
        }
    }
}

export fn sg_import_chroma(input: [*]const Pixel, input_count: usize, output: [*]Pixel, output_count: usize, width: usize, top: usize) c_int {
    if (input_count > std.math.maxInt(usize) / @sizeOf(Pixel) or output_count > std.math.maxInt(usize) / @sizeOf(Pixel)) return 1;
    filter(std.heap.page_allocator, input[0..input_count], output[0..output_count], width, top) catch return 1;
    return 0;
}

const testing = std.testing;

test "triangular scales and chroma variance agree with the Lab reference at the frame edges" {
    // Independent NumPy reference using replicated padding before filtering.
    const input = [_]Pixel{
        .{ 20, 5, 0 },   .{ 80, -3, 8 },
        .{ 72, 8, 2 },   .{ 0, 0, 0 },
        .{ 42, -1, -6 }, .{ 56, 2, -4 },
    };
    const expected = [_]Pixel{
        .{ 20, 2.651944892663141, 0.5159063172424806 },
        .{ 80, -0.498396774111956, 6.054191334723871 },
        .{ 72, 4.05546998794848, 0.218029996524909 },
        .{ 0, 0.3345749638053503, 0.0903515799901369 },
        .{ 42, 1.239398852229197, -3.071998489434058 },
        .{ 56, 1.509375284384831, -3.116162504153585 },
    };
    var out: [input.len]Pixel = undefined;
    try filter(testing.allocator, &input, &out, 2, 0);
    for (out, expected) |value, ref| {
        try testing.expectEqual(ref[0], value[0]);
        try testing.expectApproxEqAbs(ref[1], value[1], 1e-12);
        try testing.expectApproxEqAbs(ref[2], value[2], 1e-12);
    }
}

test "chroma proportional to L plus 16 is invariant even in a single column" {
    const input = [_]Pixel{ .{ 16, 8, -4 }, .{ 80, 24, -12 }, .{ 32, 12, -6 } };
    var out: [input.len]Pixel = undefined;
    try filter(testing.allocator, &input, &out, 1, 0);
    for (out, input) |value, ref| {
        for (value, ref) |v, r| try testing.expectApproxEqAbs(r, v, 1e-12);
    }
}

test "seven-row halos match full-frame filtering including a short final strip" {
    const w = 19;
    const h = 29;
    var input: [w * h]Pixel = undefined;
    for (&input, 0..) |*v, i| v.* = .{
        @floatFromInt(i % 91),
        @floatFromInt(i % 13),
        -@as(f64, @floatFromInt(i % 17)),
    };
    var full: [input.len]Pixel = undefined;
    var strips: [input.len]Pixel = undefined;
    try filter(testing.allocator, &input, &full, w, 0);
    var y: usize = 0;
    while (y < h) : (y += 9) {
        const start = y -| 7;
        const end: usize = @min(y + 9, h);
        const stop: usize = @min(h, end + 7);
        const src = input[start * w .. stop * w];
        try filter(testing.allocator, src, strips[y * w .. end * w], w, y - start);
    }
    try testing.expectEqualSlices(Pixel, &full, &strips);
}

test "reject malformed strips before writing output" {
    const input = [_]Pixel{.{ 20, 0, 0 }};
    var out = input;
    try testing.expectError(error.InvalidDimensions, filter(testing.allocator, &input, &out, 0, 0));
    try testing.expectError(error.InvalidDimensions, filter(testing.allocator, &input, &out, 2, 0));
    try testing.expectError(error.InvalidDimensions, filter(testing.allocator, &input, &out, 1, 1));
    try testing.expect(sg_import_chroma(&input, 1, &out, 1, 1, 2) != 0);
    try testing.expectEqual(input, out);
}

test "guided chroma retains opposite colours at a lightness step" {
    // With the proportional prior alone the edge becomes -0.718, +1.094.
    // Retain more than half the original colour on each side.
    var input: [20]Pixel = undefined;
    for (&input, 0..) |*p, x| p.* = if (x < 10) .{ 24, -3, 0 } else .{ 64, 3, 0 };
    var output: [input.len]Pixel = undefined;
    try filter(testing.allocator, &input, &output, input.len, 0);
    try testing.expect(output[9][1] < -1.5 and output[9][1] >= -3);
    try testing.expect(output[10][1] > 1.5 and output[10][1] <= 3);
    for (input, output) |src, dst| {
        try testing.expectEqual(src[0], dst[0]);
        try testing.expectEqual(@as(f64, 0), dst[2]);
    }
}

test "neutral edges remain neutral and constant chromaticity survives detail" {
    var input: [7 * 5]Pixel = undefined;
    var output: [input.len]Pixel = undefined;
    for ([_]f64{ 0, 0.125 }) |ratio| {
        for (&input, 0..) |*p, i| {
            const l: f64 = @floatFromInt((i * 53) % 101);
            p.* = .{ l, (l + 16) * ratio, -(l + 16) * ratio * 0.5 };
        }
        try filter(testing.allocator, &input, &output, 7, 0);
        for (input, output) |src, dst| {
            for (src, dst) |value, result| try testing.expectApproxEqAbs(value, result, 1e-12);
        }
    }
}

test "a single neutral light or dark line between opposing colours remains neutral" {
    var input: [25]Pixel = undefined;
    @memset(input[0..12], .{ 25, -3, 1.5 });
    @memset(input[13..], .{ 45, 3, -1.5 });
    var output: [input.len]Pixel = undefined;
    for ([_]f64{ 8, 90 }) |l| {
        input[12] = .{ l, 0, 0 };
        try filter(testing.allocator, &input, &output, input.len, 0);
        for (input[12], output[12]) |expected, actual|
            try testing.expectApproxEqAbs(expected, actual, 1e-12);
    }
}

test "wide colour outside the variance window has limited influence" {
    var input: [15]Pixel = @splat(.{ 48, 0, 0 });
    @memset(input[12..], .{ 48, 48, 0 });
    var output: [input.len]Pixel = undefined;
    try filter(testing.allocator, &input, &output, input.len, 0);
    // The centre has zero local variance. The outer three taps contribute
    // 48 * (3 + 2 + 1) / 64 = 4.5 before the wide-scale limiter.
    try testing.expectApproxEqAbs(0.45, output[7][1], 1e-12);
}

test "scene chroma follows shot noise up to the Lab toe and bounds the ISO extrapolation" {
    try testing.expectEqual(2.25, noiseVariance(null, 32));
    try testing.expectEqual(1, noiseVariance(100, 32));
    try testing.expectEqual(0.5, noiseVariance(100, 80));
    try testing.expectEqual(5, noiseVariance(250, 8));
    try testing.expectEqual(5, noiseVariance(250, 0));
    try testing.expectEqual(noiseVariance(500, 32), noiseVariance(6400, 32));
    try testing.expectEqual(noiseVariance(100, 32), noiseVariance(50, 32));
}
