//! Upright ILCE-7M4 sensor crop for SDR comparisons.
const std = @import("std");
const arw = @import("arw2_input.zig");
const render = @import("arw2_render.zig");
const warp = @import("warp_probe.zig");
const radial = @import("radial.zig");
const distortion = @import("sony_distortion.zig");
const lens = @import("sony_ca.zig");

pub const width = arw.crop[2];
pub const height = arw.crop[3];

// At r = i/15 the signed lateral displacement is r * knot[i] /
// 2,048,000. The first knot contributes no displacement at the centre.
fn lateral(table: [16]i16) radial.Polynomial {
    return radial.fromKnots(table, 2_048_000);
}

/// Sample the visible camera margins before cropping. The optical centre
/// uses the full converted sensor, including the columns outside the
/// decoder's visible area. Never sample padding or invent missing columns.
pub fn corrected(allocator: std.mem.Allocator, input: *const arw.Input, mode: render.Mode, shading: ?*const [4]f64, retained: ?[]u16) ![][3]u16 {
    const p = if (shading != null) try distortion.polynomial(input) else null;
    // The second, common-plane pass reads a two-pixel halo. Project the
    // extra rows and columns from real sensor samples in the first pass.
    const border: usize = if (p != null) 2 else 0;
    const intermediate = try lateralCrop(allocator, input, mode, border, retained);
    if (p) |coeffs| {
        const geometry = input.optics();
        defer allocator.free(intermediate);
        const camera = try allocator.alloc([3]u16, width * height);
        errdefer allocator.free(camera);
        if (lens.sg_lens_profile(intermediate.ptr, width, height, camera.ptr, 0, height, geometry.cx - @as(f64, arw.crop[0]), geometry.cy - @as(f64, arw.crop[1]), geometry.radius, &coeffs, shading, null, 0) != 0)
            return error.InvalidLensCorrection;
        return camera;
    }
    return intermediate;
}

fn lateralCrop(allocator: std.mem.Allocator, input: *const arw.Input, mode: render.Mode, border: usize, retained: ?[]u16) ![][3]u16 {
    const w = width + 2 * border;
    const h = height + 2 * border;
    const tables = try input.lateralCA();
    const planes = [3]radial.Polynomial{ lateral(tables[0]), .{ 1, 0, 0, 0 }, lateral(tables[1]) };
    const frame = try render.cameraFrame(allocator, input, mode, retained);
    defer allocator.free(frame);
    const camera = try allocator.alloc([3]u16, w * h);
    errdefer allocator.free(camera);
    const g = input.optics();
    const rows = 128;
    const temp = try allocator.alloc([3]f32, w * rows);
    defer allocator.free(temp);
    var y: usize = 0;
    while (y < h) : (y += rows) {
        const n = @min(rows, h - y);
        if (warp.sg_warp_camera(frame.ptr, arw.active_width, @intFromFloat(2 * g.cy), temp.ptr, arw.crop[0] - border, arw.crop[1] - border + y, w, n, g.cx, g.cy, g.radius, &planes, true, false) != 0) return error.InvalidLensCorrection;
        for (camera[y * w ..][0 .. n * w], temp[0 .. n * w]) |*pixel, v| {
            inline for (0..3) |c| pixel[c] = warp.quantize(std.math.clamp(v[c], 0, 65535));
        }
    }
    return camera;
}

test "Sony projection preserves identity and recovers a signed quadratic" {
    var table: [16]i16 = @splat(0);
    table[0] = 123;
    try std.testing.expectEqual(radial.Polynomial{ 1, 0, 0, 0 }, lateral(table));
    for (1..16) |i| table[i] = -@as(i16, @intCast(64 * i * i));
    for (lateral(table), radial.Polynomial{ 1, -0.00703125, 0, 0 }) |actual, expected|
        try std.testing.expectApproxEqAbs(expected, actual, 1e-13);
}
