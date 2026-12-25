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
    const temp = try allocator.alloc([3]f32, w * 128);
    defer allocator.free(temp);
    const job = Lateral{
        .frame = frame,
        .camera = camera,
        .temp = temp,
        .planes = planes,
        .g = input.optics(),
        .border = border,
        .w = w,
    };
    try job.run();
    return camera;
}

const Lateral = struct {
    frame: []const [3]u16,
    camera: [][3]u16,
    temp: [][3]f32,
    planes: [3]radial.Polynomial,
    g: arw.Optics,
    border: usize,
    w: usize,
    pitch: usize = arw.active_width,

    const workers = 8;

    fn rows(self: *const Lateral, begin: usize, end: usize, scratch: [][3]f32) !void {
        const w = self.w;
        const g = self.g;
        const step = scratch.len / w;
        var y = begin;
        while (y < end) : (y += step) {
            const n = @min(step, end - y);
            if (warp.sg_warp_camera(self.frame.ptr, self.pitch, @intFromFloat(2 * g.cy), scratch.ptr, arw.crop[0] - self.border, arw.crop[1] - self.border + y, w, n, g.cx, g.cy, g.radius, &self.planes, true, false) != 0) return error.InvalidLensCorrection;
            for (self.camera[y * w ..][0 .. n * w], scratch[0 .. n * w]) |*pixel, v| {
                inline for (0..3) |c| pixel[c] = warp.quantize(std.math.clamp(v[c], 0, 65535));
            }
        }
    }

    // Only the destinations and the original 128-row scratch are split.
    // Every worker reads the full source with absolute crop coordinates.
    fn part(self: *const Lateral, i: usize, ok: *bool) void {
        const h = self.camera.len / self.w;
        const size = self.temp.len / workers;
        self.rows(i * h / workers, (i + 1) * h / workers, self.temp[i * size ..][0..size]) catch return;
        ok.* = true;
    }

    fn run(self: *const Lateral) !void {
        var ok: [workers]bool = @splat(false);
        var threads: [workers - 1]std.Thread = undefined;
        var started: usize = 0;
        for (&threads, 0..) |*thread, i| {
            thread.* = std.Thread.spawn(.{}, part, .{ self, i, &ok[i] }) catch break;
            started += 1;
        }
        // The caller also completes any ranges whose threads could not start.
        for (started..workers) |i| self.part(i, &ok[i]);
        for (threads[0..started]) |thread| thread.join();
        for (ok) |success| if (!success) return error.InvalidLensCorrection;
    }
};

test "Sony projection preserves identity and recovers a signed quadratic" {
    var table: [16]i16 = @splat(0);
    table[0] = 123;
    try std.testing.expectEqual(radial.Polynomial{ 1, 0, 0, 0 }, lateral(table));
    for (1..16) |i| table[i] = -@as(i16, @intCast(64 * i * i));
    for (lateral(table), radial.Polynomial{ 1, -0.00703125, 0, 0 }) |actual, expected|
        try std.testing.expectApproxEqAbs(expected, actual, 1e-13);
}

test "Sony threaded lateral crop matches serial strips with uneven tails and import margins" {
    var source: [64 * 164][3]u16 = undefined;
    for (&source, 0..) |*p, i| p.* = .{ @truncate(1777 * i), @truncate(71 * i), @truncate(i * i) };
    const g = arw.Optics{ .cx = 32, .cy = 82, .radius = @sqrt(@as(f64, 32 * 32 + 82 * 82)) };
    inline for (.{ 0, 2 }) |border| {
        const w = 36 + 2 * border;
        const h = 139 + 2 * border;
        var expected: [w * h][3]u16 = undefined;
        var actual: [w * h][3]u16 = undefined;
        var temp: [128 * w][3]f32 = undefined;
        var job = Lateral{
            .frame = &source,
            .camera = &expected,
            .temp = &temp,
            .planes = .{ .{ 1.01, -0.02, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 0.99, 0.002, 0, 0 } },
            .g = g,
            .border = border,
            .w = w,
            .pitch = 64,
        };
        try job.rows(0, h, &temp);
        job.camera = &actual;
        try job.run();
        try std.testing.expectEqualSlices([3]u16, &expected, &actual);
        job.planes[0][0] = 3;
        try std.testing.expectError(error.InvalidLensCorrection, job.run());
    }
}
