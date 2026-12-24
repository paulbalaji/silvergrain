//! Preserve ZR import shadows after the Look and before sharpening.
const std = @import("std");
const quantize = @import("warp_probe.zig").quantize;
const RGB = [3]u16;

/// plain and its linear ProPhoto Y include up to three rows on either side.
/// detailed starts at row top in plain. Blend the encoded RGB16 codes in place.
pub fn protect(plain: []const RGB, light: []const f64, detailed: []RGB, w: usize, top: usize) void {
    const h = light.len / w;
    for (top..top + detailed.len / w) |y| {
        // Keep seven vertical minima. Repeating an edge cannot lower the
        // minimum, so missing rows and columns can be skipped.
        var columns: [7]f64 = @splat(1);
        for (0..w + 3) |x| {
            var low: f64 = 1;
            if (x < w) {
                for (y -| 3..@min(y + 4, h)) |j| low = @min(low, light[j * w + x]);
            }
            columns[x % 7] = low;
            if (x < 3) continue;
            const weight = 192 * std.mem.min(f64, &columns) - 3;
            if (weight >= 1) continue;
            const i = y * w + x - 3;
            const out = &detailed[i - top * w];
            if (weight <= 0) {
                out.* = plain[i];
                continue;
            }
            for (plain[i], out) |a, *b| {
                const base: f64 = @floatFromInt(a);
                const delta: f64 = @floatFromInt(@as(i32, b.*) - a);
                b.* = quantize(base + weight * delta);
            }
        }
    }
}

test "ZR shadow protection reaches three pixels in both axes across strip boundaries" {
    var plain: [9 * 9]RGB = undefined;
    for (&plain, 0..) |*pixel, i| pixel.* = @splat(@intCast(i));
    var light: [plain.len]f64 = @splat(1.0 / 48.0);
    light[0] = 1.0 / 64.0;
    light[80] = 0;
    const detail: RGB = @splat(32000);
    var full: [plain.len]RGB = @splat(detail);
    protect(&plain, &light, &full, 9, 0);
    for (full, 0..) |pixel, i| {
        const x = i % 9;
        const y = i / 9;
        const dark = (x <= 3 and y <= 3) or (x >= 5 and y >= 5);
        try std.testing.expectEqual(if (dark) plain[i] else detail, pixel);
    }
    var strip: [3 * 9]RGB = @splat(detail);
    protect(&plain, &light, &strip, 9, 3);
    try std.testing.expectEqualSlices(RGB, full[27..54], &strip);
}

test "ZR shadow blend rounds positive and negative half codes to even" {
    const plain = [_]RGB{.{ 101, 65535, 0 }};
    var detail = [_]RGB{.{ 104, 0, 1 }};
    protect(&plain, &.{3.5 / 192.0}, &detail, 1, 0);
    try std.testing.expectEqual(RGB{ 102, 32768, 0 }, detail[0]);
}
