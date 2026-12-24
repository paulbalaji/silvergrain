// As-shot Q3 at zero user EV, using a caller-supplied standalone DCP.
const std = @import("std");
const dng = @import("dng_warp.zig");
const q3 = @import("q3_render.zig");
const matrix = @import("dcp_matrix.zig");
const profiles = @import("dcp.zig");
const profile = @import("profile_render.zig");
const maps = @import("dcp_map.zig");
const headroom = @import("profile_headroom.zig");
const curves = @import("dcp_curve.zig");
const Transform = @import("profile_probe.zig").Transform;
const Camera = [3]u16;
const RGB = [3]f64;
const workers = 8;

// Keep the full active area until bicubic correction has sampled the margins.
// Only the upright crop and one strip of floating point codes are needed here.
fn corrected(allocator: std.mem.Allocator, data: []const u8, geometry: [17]f64, neutral: RGB, w: usize, h: usize) ![]Camera {
    const frame = try q3.cameraFrame(allocator, data, h > w, neutral);
    defer allocator.free(frame);
    const camera = try allocator.alloc(Camera, w * h);
    errdefer allocator.free(camera);
    const rows = 128;
    const temp = try allocator.alloc([3]f32, w * rows);
    defer allocator.free(temp);
    var y: usize = 0;
    while (y < h) : (y += rows) {
        const n = @min(rows, h - y);
        try q3.warpRows(frame, temp.ptr, w, h, geometry, y, n, true);
        for (camera[y * w ..][0 .. n * w], temp[0 .. n * w]) |*pixel, v| {
            inline for (0..3) |c| pixel[c] = quantize(std.math.clamp(v[c], 0, 65535));
        }
    }
    return camera;
}

const Render = struct {
    camera: []const Camera,
    rgba: [][4]u16,
    width: usize,
    transform: Transform,
    ramp: f64,
    patch: headroom.PatchShoulder,
    black: f64,
    response: *const profile.Response,

    // Read neighbours from the immutable crop, including across strip boundaries.
    fn run(self: *const Render, index: usize, ok: *bool) void {
        const strip = self.width * 32;
        var start = index * strip;
        while (start < self.camera.len) : (start += workers * strip) {
            const end = @min(self.camera.len, start + strip);
            for (self.rgba[start..end], start..) |*out, i| {
                const src = headroom.unpack(self.camera[i]);
                const recovered = headroom.recoverAt(self.camera, self.width, i, src, self.transform.neutral);
                var linear = headroom.develop(self.transform, recovered, self.ramp, self.transform.look, self.patch, true) catch return;
                if (self.black > 0) linear = profile.adjustBlack(linear, self.black);
                const rgb = encode(curves.applyTone(linear, self.response, profile.lookup));
                out.* = .{ rgb[0], rgb[1], rgb[2], 65535 };
            }
        }
        ok.* = true;
    }

    fn render(self: *const Render) !void {
        var ok: [workers]bool = @splat(false);
        var threads: [workers - 1]std.Thread = undefined;
        var started: usize = 0;
        {
            defer for (threads[0..started]) |thread| thread.join();
            for (&threads, 0..) |*thread, i| {
                thread.* = try std.Thread.spawn(.{}, run, .{ self, i, &ok[i] });
                started += 1;
            }
            self.run(workers - 1, &ok[workers - 1]);
        }
        for (ok) |success| if (!success) return error.InvalidSample;
    }
};

// Caller owns disjoint, tightly packed upright RGBA16 sRGB. Discard on failure.
pub export fn sg_q3_profile(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize) c_int {
    var geometry: [17]f64 = undefined;
    if (!dng.sg_q3_geometry(bytes, len, &geometry)) return 1;
    if (w != @as(usize, @intFromFloat(geometry[0])) or h != @as(usize, @intFromFloat(geometry[1]))) return 2;
    const data = bytes[0..len];
    const calibration = dng.q3Calibration(data) catch return 3;
    // The fitted SDR response requires default black treatment, no
    // profile tone curve and a non-negative exposure offset for the early shoulder.
    const p = profiles.parse(dcp[0..dcp_len]) catch return 4;
    if (p.curve != null or p.disable_black or !(p.exposure_offset >= 0 and p.exposure_offset <= 32)) return 4;
    const transform = Transform.init(p, "LEICA Q3", 0, calibration.neutral) catch return 4;
    const ramp = @exp2(p.exposure_offset);
    const patch = headroom.PatchShoulder.init(transform.neutral, ramp) catch return 4;
    const allocator = std.heap.page_allocator;
    const camera = corrected(allocator, data, geometry, calibration.neutral, w, h) catch return 5;
    defer allocator.free(camera);
    const black = estimateBlack(allocator, camera, w, calibration.neutral) catch return 6;
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    const job = Render{
        .camera = camera,
        .rgba = rgba[0 .. w * h],
        .width = w,
        .transform = transform,
        .ramp = ramp,
        .patch = patch,
        .black = @min(1.0 / 256.0, ramp * black),
        .response = &response,
    };
    job.render() catch return 7;
    return 0;
}

// Match NumPy's linear percentile, interpolating from the closer endpoint.
fn percentile(sorted: []const f64, fraction: f64) f64 {
    const position = @as(f64, @floatFromInt(sorted.len - 1)) * fraction;
    const i: usize = @intFromFloat(position);
    const t = position - @as(f64, @floatFromInt(i));
    const a = sorted[i];
    const b = sorted[i + 1];
    return if (t < 0.5) a + (b - a) * t else b - (b - a) * (1 - t);
}

/// Sample the upright, warped RGB16 crop before chroma filtering.
/// The offset is in linear camera units, before exposure and the 1/256 cap.
fn estimateBlack(allocator: std.mem.Allocator, pixels: []const Camera, width: usize, neutral: RGB) !f64 {
    if (width == 0 or pixels.len % width != 0) return error.InvalidDimensions;
    const height = pixels.len / width;
    if (width <= 8 or height <= 8) return 0;
    var white = try matrix.cameraWhite(neutral);
    for (&white) |*v| v.* *= 65535;

    // Sample every 17th pixel starting at (8, 8) on both axes.
    const cols = 1 + (width - 9) / 17;
    const rows = 1 + (height - 9) / 17;
    if (cols * rows == 1) return 0;
    const samples = try allocator.alloc(f64, cols * rows);
    defer allocator.free(samples);
    for (0..rows) |y| {
        const first = (8 + 17 * y) * width + 8;
        for (0..cols) |x| {
            const rgb = pixels[first + 17 * x];
            samples[y * cols + x] = @min(
                @as(f64, @floatFromInt(rgb[0])) / white[0],
                @as(f64, @floatFromInt(rgb[1])) / white[1],
                @as(f64, @floatFromInt(rgb[2])) / white[2],
            );
        }
    }
    std.mem.sortUnstable(f64, samples, {}, std.sort.asc(f64));
    const low = percentile(samples, 0.0005);
    return @min(low, percentile(samples, 0.01) - low);
}

test "black estimate matches NumPy on synthetic upright RGB16 crops" {
    const Case = struct { usize, usize, f64 };
    for ([_]Case{
        .{ 944, 1099, 0.0004439993896391241 },
        .{ 177, 351, 0.0009921034561684596 },
        .{ 170, 170, 0.000019134813458457356 },
        .{ 100, 91, 0.0016791599908445869 },
        .{ 29, 94, 0.003659533073929966 },
    }) |case| {
        const h, const w, const expected = case;
        const pixels = try std.testing.allocator.alloc([3]u16, h * w);
        defer std.testing.allocator.free(pixels);
        for (pixels, 0..) |*rgb, i| {
            for (rgb, 0..) |*v, c| v.* = @truncate((3 * i + c) * 7919 + 2345);
        }
        try std.testing.expectEqual(expected, try estimateBlack(std.testing.allocator, pixels, w, .{ 2, 5, 3 }));
    }
}

test "black estimate preserves flat, small and already black frames" {
    var pixels: [170 * 170][3]u16 = undefined;
    @memset(&pixels, .{ 120, 400, 300 });
    const n = [3]f64{ 1, 2, 2 };
    const alloc = std.testing.allocator;
    try std.testing.expectEqual(0, try estimateBlack(alloc, pixels[0..72], 9, n));
    try std.testing.expectEqual(0, try estimateBlack(alloc, pixels[0..81], 9, n));
    try std.testing.expectEqual(0, try estimateBlack(alloc, &pixels, 170, n));
    pixels[8 * 170 + 8][0] = 100;
    try std.testing.expectApproxEqAbs(40 * (0.01 - 0.0005) * 99 / 65535.0, try estimateBlack(alloc, &pixels, 170, n), 1e-16);
    pixels[8 * 170 + 8][0] = 0;
    pixels[8 * 170 + 25][0] = 0;
    try std.testing.expectEqual(0, try estimateBlack(alloc, &pixels, 170, n));
    try std.testing.expectError(error.InvalidDimensions, estimateBlack(alloc, &pixels, 0, n));
    try std.testing.expectError(error.InvalidNeutral, estimateBlack(alloc, &pixels, 170, .{ 1, 0, 1 }));
}

// Scripts/profile_render.py _TO_SRGB, computed from row-normalised D50 primaries.
const to_srgb = [3][3]f64{
    .{ 2.034289455890549, -0.7273081486884507, -0.3069813072020986 },
    .{ -0.22892475329199696, 1.2317165835073636, -0.002791830215366483 },
    .{ -0.008469443904531202, -0.1533260005486564, 1.1617954444531875 },
};

// np.rint rounds ties to even. Input is in [0, 65535].
fn quantize(code: f64) u16 {
    const lower = @floor(code);
    const whole: u16 = @intFromFloat(lower);
    const fraction = code - lower;
    return whole + @as(u16, @intFromBool(fraction > 0.5 or (fraction == 0.5 and whole & 1 == 1)));
}

fn encode(rgb: RGB) [3]u16 {
    var out: [3]u16 = undefined;
    inline for (to_srgb, 0..) |row, i| {
        const linear = row[0] * rgb[0] + row[1] * rgb[1] + row[2] * rgb[2];
        const x = std.math.clamp(linear, 0.0, 1.0);
        const encoded = maps.encode(x);
        out[i] = quantize(encoded * 65535.0);
    }
    return out;
}

test "synthetic profile_render._srgb controls" {
    const check = std.testing.expectEqual;
    try check([3]u16{ 0, 0, 0 }, encode(.{ 0, 0, 0 }));
    try check([3]u16{ 65535, 65535, 65535 }, encode(.{ 1, 1, 1 }));
    try check([3]u16{ 30235, 30235, 30235 }, encode(.{ 0.18, 0.18, 0.18 }));
    try check([3]u16{ 2540, 2540, 2540 }, encode(.{ 0.003, 0.003, 0.003 }));
    try check([3]u16{ 2708, 2708, 2708 }, encode(.{ 0.0032, 0.0032, 0.0032 }));
    try check([3]u16{ 0, 33367, 39236 }, encode(.{ 0.1, 0.2, 0.3 }));
    try check([3]u16{ 65535, 18315, 0 }, encode(.{ 0.8, 0.2, -0.1 }));
    try check([3]u16{ 58871, 46109, 64458 }, encode(.{ 0.7, 0.5, 0.9 }));
}

test "round to nearest even" {
    try std.testing.expectEqual(@as(u16, 0), quantize(0.5));
    try std.testing.expectEqual(@as(u16, 2), quantize(1.5));
    try std.testing.expectEqual(@as(u16, 65534), quantize(65534.5));
}

test "Q3 profile rejects an invalid DNG without writing pixels" {
    var pixel = [1][4]u16{.{ 1, 2, 3, 4 }};
    try std.testing.expect(sg_q3_profile("", 0, "", 0, &pixel, 1, 1) != 0);
    try std.testing.expectEqual([4]u16{ 1, 2, 3, 4 }, pixel[0]);
}

test "green recovery sees adjacent rows across strips and writes the last partial strip" {
    const forward = [9]f64{ 0.7977, 0.1352, 0.0313, 0.2880, 0.7119, 0.0001, 0, 0, 0.8249 };
    const p = profiles.Profile{ .model = "Test", .matrix1 = forward, .forward1 = forward };
    const transform = try Transform.init(p, "Test", 5000, .{ 0.5, 1, 0.5 });
    // Alternating rows have different lift. Only the outer two rows
    // should use a repeated neighbour instead of the opposite colour.
    const w = 3;
    const h = 259;
    var camera: [w * h]Camera = undefined;
    for (&camera, 0..) |*v, i| v.* = if ((i / w) % 2 == 0) .{ 40000, 56000, 40000 } else .{ 28000, 56000, 28000 };
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    var rgba: [camera.len][4]u16 = @splat(@splat(0));
    const job = Render{
        .camera = &camera,
        .rgba = &rgba,
        .width = w,
        .transform = transform,
        .ramp = 1,
        .patch = try headroom.PatchShoulder.init(transform.neutral, 1),
        .black = 0,
        .response = &response,
    };
    try job.render();
    try std.testing.expect(rgba[0][1] != rgba[2 * w][1]);
    for (rgba, 0..) |pixel, i| {
        const row = i / w;
        const reference = if (row == 0 or row == h - 1) 0 else 2 - row % 2;
        try std.testing.expectEqual(rgba[w * reference], pixel);
        try std.testing.expectEqual(65535, pixel[3]);
    }
}
