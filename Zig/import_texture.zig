//! Final D50 Lab detail on upright imports, after RGB16 lightness sharpening.
const std = @import("std");
const Lab = [3]f64;
const V = @Vector(3, f64);

pub const Mode = enum { zr, a7iv, r6 };

fn half(value: V) V {
    return value * @as(V, @splat(0.5));
}

fn square(value: f64) f64 {
    return value * value;
}

fn weak(delta: f64) f64 {
    return delta / (1 + 4 * square(delta));
}

// The second R6 lens resampling leaves a deficit at intermediate
// frequencies. B is the separable [1, 2, 1] / 4 blur. B - B² vanishes
// both on uniform areas and at axial Nyquist. Limit the lift to 2 L*.
fn lensLightness(lab: []const Lab, width: usize, i: usize) Lab {
    const x = i % width;
    const y = i / width;
    const height = lab.len / width;
    const narrow = [5]f64{ 0, 1, 2, 1, 0 };
    const wide = [5]f64{ 1, 4, 6, 4, 1 };
    var band: f64 = 0;
    for (0..5) |j| {
        const row = @min((y + j) -| 2, height - 1) * width;
        for (0..5) |k| {
            const col = @min((x + k) -| 2, width - 1);
            const weight = 16 * narrow[j] * narrow[k] - wide[j] * wide[k];
            band += weight * (lab[row + col][0] - lab[i][0]);
        }
    }
    const delta = band / 512;
    var result = lab[i];
    result[0] += delta / @sqrt(1 + square(delta / 2));
    return result;
}

// Strips contain the entire crop width and two extra rows on each side,
// shortened only at image edges. Anchor both colour axes to the image.
pub fn adjust(lab: []const Lab, width: usize, i: usize, first_row: usize, mode: Mode) Lab {
    const x = i % width;
    const y = i / width;
    const height = lab.len / width;
    const u = if (y > 0) i - width else i;
    const d = if (y + 1 < height) i + width else i;
    const l: usize = @intFromBool(x > 0);
    const r: usize = @intFromBool(x + 1 < width);
    const center: V = lab[i];
    const up: V = lab[u];
    const down: V = lab[d];
    const left: V = lab[i - l];
    const right: V = lab[i + r];
    const light = center[0];
    const low = @min(light, up[0], down[0], left[0], right[0]);
    switch (mode) {
        .r6 => return lensLightness(lab, width, i),
        .zr => if (low <= 50 or light >= 92) return lab[i],
        .a7iv => if (low <= 56 or light >= 97) return lab[i],
    }
    const energy = square(light - up[0]) + square(light - down[0]) + square(light - left[0]) + square(light - right[0]);
    const dx = center - half(left + right);
    const dy = center - half(up + down);
    const phase = (if (x % 2 == 0) dx else -dx) + (if ((first_row + y) % 2 == 0) dy else -dy);
    const near = half(dx + dy);
    const diagonal = light - (lab[u - l][0] + lab[u + r][0] + lab[d - l][0] + lab[d + r][0]) / 4;
    const west: V = lab[i - @min(x, 2)];
    const east: V = lab[i + @min(width - 1 - x, 2)];
    const north: V = lab[i - @min(y, 2) * width];
    const south: V = lab[i + @min(height - 1 - y, 2) * width];
    const far = center - (west + east + north + south) * @as(V, @splat(0.25));

    if (mode == .zr) {
        // Reduce one-pixel overshoot while retaining wider detail.
        const weight = @min(1, (low - 50) / 6) * @min(1, (92 - light) / 10) * @min(1, energy * 4);
        return .{
            light + weight * (-32 * near[0] + 7 * diagonal + 6 * far[0]) * (3.0 / 2048.0),
            center[1] + weight * phase[1] / 8,
            center[2] + weight * phase[2] / 8,
        };
    }

    // A weak edge on a uniform surface is often real. Fade the correction
    // in across a 2 to 4 L* range instead of flattening the entire patch.
    var darkest = low;
    var brightest = light;
    for (y -| 2..@min(height, y + 3)) |row| {
        for (lab[row * width + (x -| 2) .. row * width + @min(width, x + 3)]) |pixel| {
            darkest = @min(darkest, pixel[0]);
            brightest = @max(brightest, pixel[0]);
        }
    }
    const span = brightest - darkest;
    if (span <= 2) return lab[i];
    const weight = @min(1, (low - 56) / 10) * @min(1, (97 - light) / 10) * @min(1, energy) * @min(1, (span - 2) / 2);

    // Reduce overshoot from the wider Sony sharpening kernel. Recover
    // small colour steps separately and preserve chroma near highlights.
    var small: f64 = 0;
    var colour: V = @splat(0);
    for ([_]V{ left, right, up, down }) |adjacent| {
        const delta = center - adjacent;
        small += weak(delta[0]);
        const divisor = square(1 + 8 * (square(delta[1]) + square(delta[2])));
        colour += delta * @as(V, @splat(1 / divisor));
    }
    var result = lab[i];
    result[0] += weight * (-2 * near[0] + diagonal + far[0] - 1.5 * small) / 32;
    const chroma = weight * std.math.clamp((86 - brightest) / 10, 0, 1);
    inline for (1..3) |k| {
        result[k] += chroma * (-14 * near[k] + 4 * far[k] + 8 * phase[k] + 6 * colour[k]) / 64;
    }
    return result;
}

test "R6 lens detail restores mid frequencies without shifting chroma or one-pixel stripes" {
    var pixels: [25]Lab = @splat(.{ 40, 3, -5 });
    try std.testing.expectEqual(pixels[0], adjust(&pixels, 5, 0, 0, .r6));
    for (&pixels, 0..) |*pixel, i| pixel[0] = if ((i % 5) % 2 == 0) 64 else 32;
    try std.testing.expectEqual(pixels[12], adjust(&pixels, 5, 12, 0, .r6));
    @memset(&pixels, .{ 40, 3, -5 });
    pixels[12][0] = 56;
    // Impulse gain (4/16 - 36/256) / 2 before rolloff.
    const delta: f64 = 0.875;
    const result = adjust(&pixels, 5, 12, 0, .r6);
    try std.testing.expectApproxEqAbs(56 + delta / @sqrt(1 + square(delta / 2)), result[0], 1e-12);
    try std.testing.expectEqualSlices(f64, pixels[12][1..], result[1..]);
}

test "ZR detail respects both axes and the original row phase" {
    var pixels: [25]Lab = @splat(.{ 60, 0, 0 });
    pixels[12] = .{ 68, 4, 2 };
    try std.testing.expectEqual(Lab{ 68 - 57.0 / 256.0, 5, 2.5 }, adjust(&pixels, 5, 12, 0, .zr));
    try std.testing.expectEqual(Lab{ 68 - 57.0 / 256.0, 4, 2 }, adjust(&pixels, 5, 12, 1, .zr));
}

test "ZR detail preserves flat colour, shadow edges and highlights" {
    var pixels: [9]Lab = @splat(.{ 60, 0, 0 });
    pixels[0] = .{ 60, 8, -8 };
    try std.testing.expectEqual(pixels[0], adjust(&pixels, 3, 0, 0, .zr));
    pixels[1][0] = 50;
    try std.testing.expectEqual(pixels[0], adjust(&pixels, 3, 0, 0, .zr));
    pixels[8][0] = 92;
    try std.testing.expectEqual(pixels[8], adjust(&pixels, 3, 8, 0, .zr));
}

test "Sony detail preserves flat lightness, axial shadow edges and highlights" {
    var pixels: [25]Lab = @splat(.{ 68, 0, 0 });
    pixels[12] = .{ 68, 4, 2 };
    try std.testing.expectEqual(pixels[12], adjust(&pixels, 5, 12, 0, .a7iv));
    pixels[12][0] = 70;
    try std.testing.expectEqual(pixels[12], adjust(&pixels, 5, 12, 0, .a7iv));
    // The second row of the halo can protect colour independently of L*.
    pixels[12][0] = 72;
    pixels[2][0] = 86;
    const result = adjust(&pixels, 5, 12, 0, .a7iv);
    try std.testing.expect(result[0] < pixels[12][0]);
    try std.testing.expectEqualSlices(f64, pixels[12][1..], result[1..]);
    pixels[11][0] = 56;
    try std.testing.expectEqual(pixels[12], adjust(&pixels, 5, 12, 0, .a7iv));
    pixels[11][0] = 68;
    pixels[12][0] = 97;
    try std.testing.expectEqual(pixels[12], adjust(&pixels, 5, 12, 0, .a7iv));
}

test "Sony detail repeats edge samples in a single column or a two-pixel row" {
    const pixels = [_]Lab{ .{ 72, 0.25, 0.25 }, .{ 68, 0, 0 } };
    try std.testing.expectEqual(pixels[0], adjust(pixels[0..1], 1, 0, 0, .a7iv));
    const horizontal = adjust(&pixels, 2, 0, 0, .a7iv);
    try std.testing.expectEqual(horizontal, adjust(&pixels, 1, 0, 0, .a7iv));
    try std.testing.expectApproxEqAbs(72.0 + 59.0 / 2080.0, horizontal[0], 1e-12);
    try std.testing.expectEqual(0.26171875, horizontal[1]);
    try std.testing.expectEqual(0.26171875, horizontal[2]);
    const odd = adjust(&pixels, 1, 0, 1, .a7iv);
    try std.testing.expectEqual(Lab{ horizontal[0], 0.23046875, 0.23046875 }, odd);
}

test "two-row detail halos preserve the image phase across odd strip origins" {
    for ([_]usize{ 1, 2, 5 }) |width| {
        var frame: [9 * 5]Lab = undefined;
        const pixels = frame[0 .. 9 * width];
        for (pixels, 0..) |*pixel, i| {
            const v: f64 = @floatFromInt((5 * i + 3) % 11);
            pixel.* = .{ 68 + v, 2 * v, 3 - v };
        }
        const strip = pixels[width .. 8 * width];
        for ([_]Mode{ .zr, .a7iv }) |mode| {
            for (3 * width..6 * width) |i| {
                const whole = adjust(pixels, width, i, 0, mode);
                try std.testing.expectEqual(whole, adjust(strip, width, i - width, 1, mode));
            }
        }
    }
}
