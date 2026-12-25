//! Offline Nikon ZR Monochrome. The native render already has local contrast.
//! Transfer only fine differences from the hue projection of its neutral.
const std = @import("std");

fn row(p: []const f64, i: usize) f64 {
    return (p[i - 1] + 2 * p[i] + p[i + 1]) * 0.25;
}

fn blur(p: []const f64, i: usize, w: usize) f64 {
    return (row(p, i - w) + 2 * row(p, i) + row(p, i + w)) * 0.25;
}

fn luminance(light: f64) f64 {
    const f = (light + 16) / 116;
    return if (light > 8) f * f * f else light * 27 / 24389;
}

// Both L* planes include two reflected pixels around the output strip.
// Reuse the hue plane as scratch and return linear Y in its interior.
pub export fn sg_zr_hue(native: [*]const f64, hue: [*]f64, len: usize, w: usize) c_int {
    if (w < 5 or len % w != 0 or len / w < 5 or len > std.math.maxInt(usize) / @sizeOf(f64)) return 1;
    const h = len / w;
    const base = native[0..len];
    const delta = hue[0..len];
    const low = std.heap.page_allocator.alloc(f64, len) catch return 2;
    defer std.heap.page_allocator.free(low);

    for (delta, base) |*v, b| v.* -= b;
    for (1..h - 1) |y| {
        for (1..w - 1) |x| {
            const i = y * w + x;
            low[i] = blur(delta, i, w);
        }
    }

    // Suppress large disagreements between projections and strong edges.
    for (2..h - 2) |y| {
        for (2..w - 2) |x| {
            const i = y * w + x;
            const fine = delta[i] - blur(low, i, w);
            const edge = base[i] - blur(base, i, w);
            const energy = fine * fine + delta[i] * delta[i] + edge * edge;
            // Avoid sharpening noise where the native edge is weak.
            const weight = edge * edge / (0.04 + edge * edge);
            const change = (0.5 * fine + 0.05 * edge * weight) / (1 + 4 * energy);
            delta[i] = luminance(base[i] + change);
        }
    }
    return 0;
}
