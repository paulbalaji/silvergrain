//! Offline Q3 experiment. Keep signed, extended ProPhoto RGB through both
//! tables, then use a fixed shoulder before the measured SDR tone response.
//! This preserves existing highlight differences. It cannot reconstruct
//! clipped sensor samples or undo clipping caused by an in-range table lookup.
const std = @import("std");
const dcp = @import("dcp.zig");
const probe = @import("profile_probe.zig");
const maps = @import("dcp_map.zig");
const curves = @import("dcp_curve.zig");
const matrix = @import("dcp_matrix.zig");
const RGB = probe.RGB;

// Like LightCraft's profile tables (5b3b1fd, crates/raw/src/profile.rs),
// allow over-range value and saturation to decrease but never amplify them.
// Normalize just the lookup coordinates, keeping hue and the table's own
// encoding. Restoring the range after lookup also handles a negative minimum.
fn mapped(a: dcp.Table, b: dcp.Table, share: f64, rgb: RGB) RGB {
    const high = @max(rgb[0], rgb[1], rgb[2]);
    if (high <= 0) return rgb;
    const low = @min(0, rgb[0], rgb[1], rgb[2]);
    if (low == 0 and high <= 1) return maps.applyDual(a, b, share, rgb);

    const peak = @min(high, 1);
    var bounded: RGB = undefined;
    for (&bounded, rgb) |*x, v| x.* = (v - low) / (high - low) * peak;
    var result = maps.applyDual(a, b, share, bounded);
    const top = @max(result[0], result[1], result[2]);
    // The negative part only affects channels below the mapped peak.
    for (&result) |*v| v.* = v.* * @max(1, high) + low * ((top - v.*) / peak);
    return result;
}

fn shoulder(knee: f64, x: f64) f64 {
    if (x <= knee) return x;
    const d = x - knee;
    return knee + d / (1 + d / (1 - knee));
}

/// Use the caller's deferred LookTable and linear exposure multiplier.
/// The 0.5 knee is an experimental choice from two Q3 frames at zero EV.
pub fn develop(transform: probe.Transform, camera: RGB, ramp: f64, look: ?dcp.Table) !RGB {
    if (!(ramp > 0) or !std.math.isFinite(ramp)) return error.InvalidGain;
    var rgb = try matrix.convert(transform.first, transform.second, transform.share, transform.neutral, camera);
    if (transform.map1) |a| rgb = mapped(a, transform.map2 orelse a, transform.share, rgb);
    for (&rgb) |*v| {
        v.* *= ramp;
        if (!std.math.isFinite(v.*)) return error.InvalidSample;
    }
    if (look) |table| rgb = mapped(table, table, 1, rgb);
    for (&rgb) |*v| {
        if (!std.math.isFinite(v.*)) return error.InvalidSample;
        v.* = @max(0, v.*);
    }
    return curves.applyTone(rgb, @as(f64, 0.5), shoulder);
}

fn fixture(comptime sat: f32, comptime value: f32) dcp.Table {
    const entries = &[_]f32{ 0, 1, 1, 0, sat, value };
    return .{
        .hues = 1,
        .sats = 2,
        .vals = 1,
        .srgb = false,
        .bytes = std.mem.sliceAsBytes(entries),
        .endian = @import("builtin").cpu.arch.endian(),
    };
}

test "extended lookup retains signs, attenuates headroom and leaves SDR clipping intact" {
    const up = fixture(2, 2);
    const down = fixture(0.5, 0.5);
    const signed: RGB = .{ 2, 0.5, -1 };
    try std.testing.expectEqual(signed, mapped(up, up, 1, signed));
    try std.testing.expectEqual(RGB{ 1, 0.625, 0.25 }, mapped(down, down, 1, signed));
    const sdr: RGB = .{ 0.75, 0.25, 0 };
    try std.testing.expectEqual(maps.apply(up, sdr), mapped(up, up, 1, sdr));
    try std.testing.expectEqual(@as(f64, 1), mapped(up, up, 1, sdr)[0]);
    try std.testing.expectEqual(RGB{ 1.75, 0.21875, 0.21875 }, mapped(up, down, 0.25, .{ 2, 0, 0 }));
}

test "encoded value attenuation uses the last value slice before restoring linear headroom" {
    const entries = [_]f32{ 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 1, 0.5 };
    var lut = fixture(1, 1);
    lut.vals = 2;
    lut.srgb = true;
    lut.bytes = std.mem.sliceAsBytes(&entries);
    const result = mapped(lut, lut, 1, .{ 2, 1, 0 });
    // Half sRGB decodes to 0.21404114 before restoring the original 2x peak.
    try std.testing.expectApproxEqAbs(@as(f64, 0.4280822809644651), result[0], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.21404114048223255), result[1], 1e-12);
    try std.testing.expectEqual(@as(f64, 0), result[2]);
}

test "shoulder preserves shadows, hue and ordering above white" {
    const rgb = curves.applyTone(.{ 0, 0.5, 1 }, @as(f64, 0.5), shoulder);
    try std.testing.expectEqual(RGB{ 0, 0.375, 0.75 }, rgb);
    try std.testing.expectEqual(0.5, shoulder(0.5, 0.5));
    try std.testing.expectEqual(0.875, shoulder(0.5, 2));
}

test "camera white is not a sensor clipping threshold" {
    const identity = [9]f64{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    const p = dcp.Profile{ .model = "Test", .matrix1 = identity, .forward1 = identity };
    const t = try probe.Transform.init(p, "Test", 5000, .{ 1, 1, 0.5 });
    const lower = try develop(t, .{ 1, 1, 0.5 }, 1, null);
    const higher = try develop(t, .{ 1, 1, 1 }, 1, null);
    try std.testing.expectApproxEqAbs(@as(f64, 0.75), lower[2], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.875), higher[2], 1e-12);
    try std.testing.expectError(error.InvalidGain, develop(t, lower, 0, null));
}

test "map precedes linear exposure and deferred look precedes shoulder" {
    const forward = [9]f64{ 0.7977, 0.1352, 0.0313, 0.2880, 0.7119, 0.0001, 0, 0, 0.8249 };
    const p = dcp.Profile{ .model = "Test", .matrix1 = forward, .forward1 = forward, .map1 = fixture(1, 2) };
    const t = try probe.Transform.init(p, "Test", 5000, .{ 1, 1, 1 });
    // Blue at 0.75 reaches the table's SDR ceiling, then halves twice.
    const blue = try develop(t, .{ 0, 0, 0.75 }, 0.5, fixture(1, 0.5));
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), blue[2], 1e-12);
    const boosted = try develop(t, .{ 0, 0, 0.75 }, 4, fixture(1, 0.5));
    try std.testing.expectApproxEqAbs(@as(f64, 0.875), boosted[2], 1e-12);
}
