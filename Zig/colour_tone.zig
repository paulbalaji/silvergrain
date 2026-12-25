//! Synthetic SDR default response. The neutral ramp includes automatic black.
const std = @import("std");
const RGB = [3]f64;

fn black(x: f64) f64 {
    if (x >= 0.5025) return (x - 0.005) / 0.995;
    const v = x / (@sqrt(0.00005 + 0.985 * x) + @sqrt(0.00005));
    return v * v;
}

fn lift(x: f64, target: f64, knee: f64) f64 {
    if (x <= knee or x >= target) return x;
    const t = (x - knee) / (1 - knee);
    return x + t * t * (target - x);
}

// Measure the gap in balanced RGB, but the distance to clipping in
// sensor units. Green follows the mean of the adjusted red and blue.
fn balance(camera: RGB, neutral: RGB, knee: f64) RGB {
    const red = lift(camera[0], camera[2] / neutral[2] * neutral[0], knee);
    const blue = lift(camera[2], camera[0] / neutral[0] * neutral[2], knee);
    const mean = (red / neutral[0] + blue / neutral[2]) / 2;
    return .{ red, lift(camera[1], mean, knee), blue };
}

pub fn balanceHighlights(camera: RGB) RGB {
    return balance(camera, @splat(1), 0.25);
}

// Unequal-gain patch fit with green at unit gain. Return to the spatial
// estimate as the balanced peak moves beyond white or gain reaches +1 EV.
pub fn patchHighlights(camera: RGB, neutral: RGB, recovered: RGB, ramp: f64) RGB {
    const peak = @max(camera[0] / neutral[0], camera[1], camera[2] / neutral[2]);
    if (peak >= 1.5 or ramp >= 2) return recovered;
    const t = @min(1, 3 - 2 * peak);
    const weight = t * t * (3 - 2 * t) * (2 / ramp - 1);
    var out = recovered;
    // A clipped channel must not darken when another channel keeps
    // rising through the fade. Only the spatial estimate may exceed white.
    for (&out, balance(camera, neutral, 0.35)) |*v, x| {
        v.* = @min(@max(1, v.*), v.* + weight * (x - v.*));
    }
    return out;
}

test "patch highlights use sensor distance, balanced targets and bounded recovery" {
    const n: RGB = .{ 0.5, 1, 0.75 };
    const grey: RGB = .{ 0.375, 0.75, 0.5625 };
    try std.testing.expectEqual(grey, patchHighlights(grey, n, grey, 1));
    const low: RGB = .{ 0.35, 0.35, 0.75 };
    try std.testing.expectEqual(low, patchHighlights(low, n, low, 1));
    const x: RGB = .{ 0.4, 0.675, 0.75 };
    const y = patchHighlights(x, n, x, 1);
    const red: f64 = 0.4 + 0.1 / 169.0;
    try std.testing.expectApproxEqAbs(red, y[0], 1e-15);
    try std.testing.expectApproxEqAbs(0.675 + (red + 0.5 - 0.675) / 4, y[1], 1e-15);
    try std.testing.expectEqual(x[2], y[2]);
    const hot: RGB = .{ 0.75, 0.875, 0.75 };
    const spatial: RGB = .{ 0.75, 1.125, 0.75 };
    try std.testing.expectEqual(spatial, patchHighlights(hot, n, spatial, 1));
    try std.testing.expectEqual(x, patchHighlights(x, n, x, 2));
    const mid: RGB = .{ 0.625, 0.675, 0.75 };
    const full = balance(mid, n, 0.35);
    const half = patchHighlights(mid, n, mid, 1);
    for (half, full, mid) |v, a, b| try std.testing.expectApproxEqAbs((a + b) / 2, v, 1e-15);
}

test "clipped sensors stay at white as the balanced peak rises" {
    const n: RGB = .{ 2.0 / 3.0, 1, 0.8 };
    for (0..257) |i| {
        const peak = 1.35 + 0.15 * @as(f64, @floatFromInt(i)) / 256;
        const blue: RGB = .{ peak * n[0], 0.5, 1 };
        try std.testing.expectEqual(blue[2], patchHighlights(blue, n, blue, 1)[2]);
        const green: RGB = .{ peak * n[0], 1, 0.5 * peak * n[2] };
        try std.testing.expectEqual(@as(f64, 1), patchHighlights(green, n, green, 1)[1]);
    }
}

test "unity highlights preserve greys, red-blue symmetry and the stronger channel" {
    const expected: f64 = 0.75 + 1.0 / 9.0;
    try std.testing.expectApproxEqAbs(expected, balanceHighlights(.{ 0.75, 0, 1 })[0], 1e-15);
    try std.testing.expectEqual(RGB{ 0.25, 0.25, 1 }, balanceHighlights(.{ 0.25, 0.25, 1 }));
    try std.testing.expectApproxEqAbs(0.5 + ((1 + expected) / 2 - 0.5) / 9, balanceHighlights(.{ 0.75, 0.5, 1 })[1], 1e-15);
    var previous: RGB = @splat(0);
    for (0..1025) |i| {
        const x = @as(f64, @floatFromInt(i)) / 1024;
        try std.testing.expectEqual(RGB{ x, x, x }, balanceHighlights(@splat(x)));
        const a = balanceHighlights(.{ x, 0.75 * x, 0.95 * x });
        const b = balanceHighlights(.{ 0.95 * x, 0.75 * x, x });
        try std.testing.expectEqual(RGB{ a[2], a[1], a[0] }, b);
        try std.testing.expectEqual(x, a[0]);
        for (a, previous) |v, last| try std.testing.expect(v >= last and v <= x);
        previous = a;
    }
}

fn inverseBlack(x: f64) f64 {
    const v = @max(0, 1 - @sqrt(2 * x));
    return 0.995 * x + 0.005 * (1 - v * v);
}

// On dark, constant patches the tone-only fit is linear after black.
// Sampling the combined ramp at 1/4096 intervals can reverse the weakest
// channel when exposure rises. Use the analytic response for the whole
// pixel, then blend into the inset curve over one stop of peak intensity.
pub fn fittedNeutral(rgb: RGB, samples: anytype, comptime lookup: fn (@TypeOf(samples), f64) f64) RGB {
    const peak = @max(rgb[0], rgb[1], rgb[2]);
    if (peak >= 1.0 / 128.0) return apply(rgb, samples, lookup);

    var shadow: RGB = undefined;
    for (&shadow, rgb) |*v, x| v.* = 0.8 * black(x);
    if (peak <= 1.0 / 256.0) return shadow;

    const t = 256 * peak - 1;
    const weight = t * t * (3 - 2 * t);
    for (&shadow, apply(rgb, samples, lookup)) |*v, y| v.* += weight * (y - v.*);
    return shadow;
}

pub fn apply(rgb: RGB, samples: anytype, comptime lookup: fn (@TypeOf(samples), f64) f64) RGB {
    const lo = @min(rgb[0], rgb[1], rgb[2]);
    const hi = @max(rgb[0], rgb[1], rgb[2]);
    if (lo == hi) return @splat(lookup(samples, lo));

    const low = black(lo);
    const high = black(hi);
    const span = high - low;
    var fraction: RGB = undefined;
    var t: f64 = 0;
    for (rgb, &fraction) |x, *f| {
        if (x == lo) {
            f.* = 0;
        } else if (x == hi) {
            f.* = 1;
        } else {
            t = if (span > 0) (black(x) - low) / span else (x - lo) / (hi - lo);
            f.* = t;
        }
    }

    // Move the two ramp samples towards each other. Undo black before
    // lookup, then extend the secant to the original channel range.
    const w = 0.5 * t * (1 - t);
    const left = w * (1 - t);
    const right = w * t;
    const a = lookup(samples, if (w == 0) lo else inverseBlack(low + left * span));
    const b = lookup(samples, if (w == 0) hi else inverseBlack(high - right * span));
    const slope = (b - a) / (1 - w);
    const dark = @max(0, a - left * slope);
    const light = @min(1, b + right * slope);
    var out: RGB = undefined;
    for (&out, fraction) |*v, f| v.* = if (f == 1) light else dark + f * (light - dark);
    return out;
}

fn quadratic(highlights: bool, x: f64) f64 {
    const z = black(x);
    return if (highlights) z * (2 - z) else z * z;
}

test "black response is monotone and invertible through the join" {
    var previous: f64 = -1;
    for (0..4097) |i| {
        const x = @as(f64, @floatFromInt(i)) / 4096;
        const y = black(x);
        try std.testing.expect(y > previous);
        try std.testing.expectApproxEqAbs(x, inverseBlack(y), 1e-15);
        previous = y;
    }
    try std.testing.expectApproxEqAbs(0.5, black(0.5025), 1e-15);
}

test "unshifted grey and two-channel ties" {
    for ([_]RGB{ .{ 0, 0, 0 }, .{ 0.25, 0.25, 0.25 }, .{ 1, 1, 1 }, .{ 0, 1, 1 }, .{ 0.3, 0.8, 0.3 } }) |rgb| {
        const out = apply(rgb, false, quadratic);
        for (rgb, out) |x, y| try std.testing.expectEqual(quadratic(false, x), y);
    }
}

test "extend the inset secant and restore the fraction after clipping in all channel orders" {
    const rgb = RGB{ 0.1, 0.33, 0.89 };
    const expected = [_]RGB{ .{ 0, 0.22435861736636528, 0.7737438628903238 }, .{ 0.22920601448919037, 0.4527092707444564, 1 } };
    for (0..3) |i| for (1..3) |offset| {
        const j = (i + offset) % 3;
        const k = 3 - i - j;
        for (expected, 0..) |values, index| {
            const actual = apply(.{ rgb[i], rgb[j], rgb[k] }, index != 0, quadratic);
            for (actual, [_]usize{ i, j, k }) |v, c| try std.testing.expectApproxEqAbs(values[c], v, 1e-14);
        }
    };
}
