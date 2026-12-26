//! Shared linear ProPhoto processing and RGB16 output for import renders.
const std = @import("std");
const chroma = @import("import_chroma.zig");
const RGB = [3]f64;
const d = 6.0 / 29.0;

/// D50 Lab values at one rendered site, before the final detail pass.
pub const DetailSample = struct {
    lab: [3]f64,
    // Difference from the unfiltered Look. On the second GR III pass
    // only L* is relative to the sharpened import instead.
    delta: [3]f64,
    y: f64,
};

pub fn proPhoto(x: f64) u16 {
    const quantize = @import("warp_probe.zig").quantize;
    return quantize(std.math.pow(f64, std.math.clamp(x, 0, 1), 256.0 / 461.0) * 65535.0);
}

pub fn proPhotoCodes(linear: RGB) [3]u16 {
    var codes: [3]u16 = undefined;
    for (linear, &codes) |value, *code| code.* = proPhoto(@as(f32, @floatCast(value)));
    return codes;
}

fn transfer(x: f64) f64 {
    return if (x > d * d * d) std.math.cbrt(x) else x / (3 * d * d) + 4.0 / 29.0;
}

fn inverse(x: f64) f64 {
    return if (x > d) x * x * x else 3 * d * d * (x - 4.0 / 29.0);
}

// ROMM primaries normalised to the ICC D50 white, as in Scripts/prophoto.py.
// These differ slightly from the DNG camera matrix convention.
pub fn luminance(rgb: RGB) f64 {
    return 0.28803704804175090 * rgb[0] + 0.71187731923739372 * rgb[1] + 0.00008563272085539291 * rgb[2];
}

pub fn toLab(rgb: RGB) RGB {
    const r, const g, const b = rgb;
    const x = transfer(0.82728283634505184 * r + 0.14021189936011946 * g + 0.032505264294828674 * b);
    const y = transfer(luminance(rgb));
    return .{ 116 * y - 16, 500 * (x - y), 200 * (y - transfer(b)) };
}

pub fn fromLab(lab: RGB) RGB {
    const f = (lab[0] + 16) / 116;
    const x = inverse(f + lab[1] / 500);
    const y = inverse(f);
    const z = inverse(f - lab[2] / 200);
    return .{
        1.297772902585876 * x - 0.2556103400015483 * y - 0.04216256258432774 * z,
        -0.5250998532863147 * x + 1.5081604916604547 * y + 0.01693936162585993 * z,
        z,
    };
}

// Compare after the same float32 rounding used by the TIFF exporter.
// The bounds decode the outer half-codes at gamma 461/256.
pub fn atEndpoint(rgb: RGB) bool {
    for (rgb) |channel| {
        const v: f64 = @as(f32, @floatCast(channel));
        if (!(v > 6.088299544309918e-10 and v < 0.9999862609617075)) return true;
    }
    return false;
}

pub fn filter(allocator: std.mem.Allocator, input: []const RGB, width: usize, first: usize, last: usize, iso: u16) ![]RGB {
    const lab = try allocator.alloc(RGB, input.len);
    defer allocator.free(lab);
    const output = try allocator.alloc(RGB, last - first);
    errdefer allocator.free(output);
    for (input, lab) |rgb, *dst| dst.* = toLab(rgb);
    try chroma.filterStrip(allocator, lab, output, width, first / width, iso);
    for (input[first..last], output) |src, *dst| {
        dst.* = guard(src, fromLab(dst.*));
    }
    return output;
}

fn guard(original: RGB, candidate: RGB) RGB {
    for (original, candidate) |a, b| {
        if (!(a > 0 and a < 1 and b > 0 and b < 1)) return original;
    }
    return candidate;
}

fn dot(a: RGB, b: RGB) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

pub fn keepSensorBrightness(original: RGB, filtered: RGB, weights: RGB) RGB {
    const gain = dot(original, weights) / @max(dot(filtered, weights), 1e-8);
    var scaled: RGB = undefined;
    for (&scaled, filtered) |*out, value| out.* = value * gain;
    return guard(original, scaled);
}

// Fade using the linear gamut. Preserve every RGB16 endpoint in the
// final blend so the paired sharp and detail exports have identical clips.
pub fn sensorFade(original: RGB, result: RGB) RGB {
    const candidate = guard(original, result);
    const room, const change = headroom(original, candidate);
    const t = std.math.clamp(room / @max(change, 1e-30), 0, 1);
    var blended: RGB = undefined;
    for (&blended, original, candidate) |*dst, a, b| dst.* = a + (b - a) * t * t * (3 - 2 * t);
    return if (atEndpoint(original) or atEndpoint(blended)) original else blended;
}

fn headroom(original: RGB, candidate: RGB) struct { f64, f64 } {
    var room: f64 = 1;
    var change: f64 = 0;
    for (original, candidate) |a, b| {
        room = @min(room, a, 1 - a);
        change = @max(change, @abs(b - a));
    }
    return .{ room, change };
}

// Hold final L* fixed. Preserve the candidate's a* and b* after the Look.
pub fn keepLightness(original: RGB, result: RGB) RGB {
    var lab = toLab(result);
    lab[0] = toLab(original)[0];
    const locked = fromLab(lab);
    if (atEndpoint(locked)) return original;

    // Endpoint pixels bypass the filter. Fade towards that same result
    // when the colour change exceeds the nearest channel's headroom.
    // Use one smoothstep for all channels to retain linear luminance.
    const room, const change = headroom(original, locked);
    if (change <= room) return locked;
    const t = room / change;
    const weight = t * t * (3 - 2 * t);
    var blended: RGB = undefined;
    for (&blended, original, locked) |*dst, a, b| dst.* = a + weight * (b - a);
    return blended;
}

test "scene Lab uses the RGB16 comparison white and linear toe" {
    const samples = [_]struct { rgb: RGB, lab: RGB }{
        .{ .rgb = .{ 0.125, 0.4, 0.03125 }, .lab = .{ 63.405501712863426, -70.53472093347712, 73.90998494122776 } },
        .{ .rgb = .{ 0.0001, 0.0002, 0.0003 }, .lab = .{ 0.15464871456199347, -0.19733370268951167, -0.20058650746016538 } },
    };
    for (samples) |s| {
        const lab = toLab(s.rgb);
        for (lab, s.lab) |actual, expected| try std.testing.expectApproxEqAbs(expected, actual, 1e-12);
        for (fromLab(lab), s.rgb) |actual, expected| try std.testing.expectApproxEqAbs(expected, actual, 1e-14);
    }
}

test "adjacent float32 values straddle each ProPhoto half-code" {
    try std.testing.expect(atEndpoint(.{ 6.088299309148226e-10, 0.5, 0.5 }));
    try std.testing.expect(!atEndpoint(.{ 6.088299864259739e-10, 0.5, 0.5 }));
    try std.testing.expect(!atEndpoint(.{ 0.5, 0.5, 0.9999862313270569 }));
    try std.testing.expect(atEndpoint(.{ 0.5, 0.5, 0.9999862909317017 }));
}

test "restoring lightness keeps both rendered colour coordinates" {
    const original = RGB{ 0.31, 0.45, 0.25 };
    const filtered = RGB{ 0.29, 0.39, 0.27 };
    const lab = toLab(keepLightness(original, filtered));
    try std.testing.expectApproxEqAbs(toLab(original)[0], lab[0], 1e-12);
    for (1..3) |i| try std.testing.expectApproxEqAbs(toLab(filtered)[i], lab[i], 1e-12);
}

test "near an endpoint chroma changes fade without varying lightness" {
    const candidate = RGB{ 0.6, 0.55, 0.5 };
    var previous: f64 = 0;
    for ([_]f64{ 0.00004, 0.0004, 0.004 }) |room| {
        const original = RGB{ 0.1, 0.6, 1 - room };
        const blended = keepLightness(original, candidate);
        try std.testing.expect(!atEndpoint(blended));
        try std.testing.expectApproxEqAbs(toLab(original)[0], toLab(blended)[0], 1e-12);
        const change = @abs(blended[2] - original[2]);
        try std.testing.expect(change < room and change > previous);
        previous = change;
    }
}

test "sensor brightness scales all channels and guards both sides of the Look" {
    const w = RGB{ 0.25, 0.5, 0.25 };
    const original = RGB{ 0.25, 0.375, 0.5 };
    const scaled = keepSensorBrightness(original, .{ 0.125, 0.25, 0.375 }, w);
    try std.testing.expectEqual(RGB{ 0.1875, 0.375, 0.5625 }, scaled);
    try std.testing.expectEqual(original, keepSensorBrightness(original, .{ 0.75, 0.125, 0.125 }, w));
    try std.testing.expectEqual(original, sensorFade(original, .{ 1, 0.25, 0.125 }));
    try std.testing.expectEqual(RGB{ 0.5, 0.3125, 0.375 }, sensorFade(original, .{ 0.75, 0.25, 0.25 }));
    const clipped = RGB{ 0.999987, 0.4, 0.5 };
    const inside = RGB{ 0.999980, 0.4, 0.5 };
    try std.testing.expect(atEndpoint(clipped) and !atEndpoint(inside));
    try std.testing.expectEqual(clipped, sensorFade(clipped, inside));
    try std.testing.expectEqual(inside, sensorFade(inside, clipped));
}
