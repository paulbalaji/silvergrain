//! Controlled R6 Mark III renders from an original CR3 or its lossless DNG conversion.
const std = @import("std");
const sdr = @import("sdr_profile.zig");
const profile = @import("profile_render.zig");
const headroom = @import("profile_headroom.zig");
const camera = @import("r6_camera.zig");
const detail = @import("r6_detail.zig");
const Pixel = [3]u16;
const RGB = [3]f64;
const count = camera.width * camera.height;

const mosaic = @import("r6_mosaic.zig");
const cr3 = @import("r6_cr3.zig");
const crx = @import("r6_crx.zig");
const geometry = @import("r6_geometry.zig");

const Source = struct {
    cal: mosaic.Calibration,
    geometry: geometry.Geometry,
    planes: ?crx.Planes,

    fn dimensions(self: *const Source) [2]usize {
        return if (self.cal.rotated) .{ camera.height, camera.width } else .{ camera.width, camera.height };
    }
};

fn inspect(data: []const u8) !Source {
    if (std.mem.startsWith(u8, data, "II")) {
        const cal = try mosaic.calibration(data);
        return .{ .cal = cal, .geometry = try geometry.read(data), .planes = null };
    }
    const file = try cr3.read(data);
    return .{ .cal = file.cal, .geometry = file.geometry, .planes = file.planes };
}

export fn sg_r6_dimensions(bytes: [*]const u8, len: usize, width: *usize, height: *usize) bool {
    const file = inspect(bytes[0..len]) catch return false;
    width.*, height.* = file.dimensions();
    return true;
}

// Keep the extra four columns and two rows outside ActiveArea used in
// the original CR3 interpolation. Both offsets preserve the RGGB phase.
fn reconstruct(allocator: std.mem.Allocator, raw: []u16, cal: mosaic.Calibration) ![]Pixel {
    defer allocator.free(raw);
    const w = mosaic.sensor_width - 158;
    const h = mosaic.sensor_height - 96;
    const active = raw[0 .. w * h];
    for (0..h) |y| {
        const row = raw[(y + 96) * mosaic.sensor_width + 158 ..][0..w];
        for (row, active[y * w ..][0..w]) |sample, *dst| dst.* = @min(sample, cal.levels.white());
    }
    const rgb = try allocator.alloc(Pixel, active.len);
    errdefer allocator.free(rgb);
    switch (cal.levels) {
        inline else => |s| try @import("bayer.zig").r6(s.black(), s.white(), active, w, h, rgb, cal.neutral),
    }
    return rgb;
}

const Transform = @import("profile_probe.zig").Transform;
fn cameraTransform(p: @import("dcp.zig").Profile, neutral: RGB, diagonal: RGB, signature: []const u8) !Transform {
    if (!std.mem.eql(u8, p.calibration_signature, signature) or p.curve != null or p.disable_black)
        return error.InvalidProfile;
    var reference: RGB = undefined;
    for (&reference, neutral, diagonal) |*n, v, factor| {
        if (!std.math.isFinite(factor) or factor <= 0) return error.InvalidProfile;
        n.* = v / factor;
    }
    const temperature = try @import("dcp_neutral.zig").infer(p, reference);
    return Transform.init(p, "Canon EOS R6 Mark III", temperature, neutral);
}

// Edited lens-on controls, automatic CA off. A Color Look selects the
// default sharpening and colour noise settings. Neutral has both at zero.
export fn sg_r6_lens(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize) c_int {
    if (w != camera.width or h != camera.height) return 1;
    const file = cr3.read(bytes[0..len]) catch return 1;
    if (file.cal.levels != .base or file.cal.rotated) return 1;
    const lens = @import("r6_lens.zig").fit(file.lens) catch return 1;
    const cal = file.cal;
    const p = @import("dcp.zig").parse(dcp[0..dcp_len]) catch return 4;
    if (!sdr.supportsLook(p.name)) return 4;
    const transform = cameraTransform(p, cal.neutral, cal.diagonal, cal.signature) catch return 4;
    const ev = cal.baseline + p.exposure_offset;
    if (!(ev >= 0 and ev <= 32)) return 4;
    const ramp = @exp2(ev);
    const patch = headroom.PatchShoulder.init(transform.neutral, ramp) catch return 4;
    const look = sdr.readLook(table, table_len, points, points_len, false) catch return 8;
    defer if (look) |l| l.deinit();

    const allocator = std.heap.page_allocator;
    const filtered = allocator.alloc(Pixel, count) catch return 5;
    defer allocator.free(filtered);
    const floor = blk: {
        const pixels = allocator.alloc(Pixel, count) catch return 5;
        defer allocator.free(pixels);
        {
            const raw = crx.decode(allocator, file.planes) catch return 1;
            const rgb = reconstruct(allocator, raw, cal) catch return 1;
            defer allocator.free(rgb);
            camera.correct(allocator, rgb, pixels, file.geometry.planes, file.geometry.radius, lens) catch return 5;
        }
        const black = sdr.estimateBlack(allocator, pixels, w, cal.neutral) catch return 5;
        @import("camera_chroma.zig").cross(pixels, filtered, w, 0, transform.neutral, true) catch return 5;
        break :blk black;
    };
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    const decode = if (look != null) allocator.create([65536]f64) catch return 5 else null;
    defer if (decode) |t| allocator.destroy(t);
    if (decode) |t| sdr.decodeTable(t);
    const job = sdr.Render{
        .sensor = .{ .r6 = patch },
        .treatment = if (look != null) .imported else .prophoto,
        .import_iso = 100,
        .texture = if (look != null) .r6 else null,
        .look = look,
        .camera = filtered,
        .rgba = rgba[0..count],
        .width = w,
        .transform = transform,
        .ramp = ramp,
        .response = &response,
        .black = @min(1.0 / 256.0, floor * ramp),
        .decode = decode,
    };
    job.render() catch return 5;
    return 0;
}

fn expand(pixels: [][4]u16) void {
    // Expand backwards so no unread RGB values are overwritten.
    const packed_rgb: [*]const Pixel = @ptrCast(pixels.ptr);
    var i = pixels.len;
    while (i > 0) {
        i -= 1;
        const rgb = packed_rgb[i];
        pixels[i] = rgb ++ [1]u16{65535};
    }
}

export fn sg_r6_sdr(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, mono: bool, perturbed: bool, replay_source: bool) c_int {
    if (replay_source and !mono) return 8;
    const data = bytes[0..len];
    const file = inspect(data) catch return 1;
    const cal = file.cal;
    const width, const height = file.dimensions();
    if (w != width or h != height) return 1;
    if ((cal.levels != .base or cal.rotated) and (perturbed or replay_source or table_len == 0 or points_len == 0)) return 1;
    const g = file.geometry;
    const allocator = std.heap.page_allocator;
    const raw = if (file.planes) |planes|
        crx.decode(allocator, planes) catch return 1
    else
        mosaic.decode(allocator, data) catch return 1;
    const output: [*]Pixel = @ptrCast(rgba);
    const floor = blk: {
        const rgb = reconstruct(allocator, raw, cal) catch return 1;
        defer allocator.free(rgb);
        break :blk camera.prepare(allocator, rgb, output[0..count], g.planes, g.radius, cal.neutral) catch return 5;
    };
    var info: [8]f64 = undefined;
    const mode: Output = if (!mono) .color else if (replay_source) .replay else .monochrome;
    const result = renderProfile(output[0..count], &g.planes, g.radius, floor, &cal.neutral, &cal.diagonal, cal.signature, cal.baseline, dcp[0..dcp_len], "Adobe Standard", table, table_len, points, points_len, perturbed, mode, g.wide, &info);
    switch (result) {
        0 => {},
        2 => return 4,
        3 => return 8,
        else => return result,
    }
    expand(rgba[0..count]);
    if (mono and !replay_source) {
        @import("mono_contrast.zig").finish(allocator, rgba[0..count], camera.width, if (perturbed) .r6_plus else .r6) catch return 5;
    }
    if (cal.rotated) {
        const copy = allocator.dupe([4]u16, rgba[0..count]) catch return 5;
        defer allocator.free(copy);
        rotateLeft(copy, rgba[0..count], camera.width, camera.height);
    }
    return 0;
}

// Lens correction, the Bayer crop and Monochrome detail all use sensor axes.
fn rotateLeft(src: []const [4]u16, dst: [][4]u16, width: usize, height: usize) void {
    for (0..height) |y| {
        for (0..width) |x| dst[(width - 1 - x) * height + y] = src[y * width + x];
    }
}

test "R6 orientation 8 rotates the finished RGBA frame left" {
    var pixels: [6][4]u16 = undefined;
    for (&pixels, 1..) |*p, i| p.* = @splat(@intCast(i));
    var result: [6][4]u16 = undefined;
    rotateLeft(&pixels, &result, 3, 2);
    for (result, [_]u16{ 3, 6, 2, 5, 1, 4 }) |pixel, code|
        try std.testing.expectEqual(@as([4]u16, @splat(code)), pixel);
}

test "R6 expands packed ProPhoto RGB in the same buffer" {
    var pixels = [_][4]u16{ .{ 1, 2, 3, 4 }, .{ 5, 6, 7, 8 }, .{ 9, 0, 0, 0 } };
    expand(&pixels);
    try std.testing.expectEqual([4]u16{ 1, 2, 3, 65535 }, pixels[0]);
    try std.testing.expectEqual([4]u16{ 4, 5, 6, 65535 }, pixels[1]);
    try std.testing.expectEqual([4]u16{ 7, 8, 9, 65535 }, pixels[2]);
}

test "R6 rejects unrelated files before touching output" {
    var pixel: [4]u16 = @splat(37);
    var w: usize = 0;
    var h: usize = 0;
    try std.testing.expect(!sg_r6_dimensions("cr3", 3, &w, &h));
    try std.testing.expectEqual(@as(c_int, 1), sg_r6_sdr("cr3", 3, "", 0, @ptrCast(&pixel), camera.width, camera.height, null, 0, null, 0, false, true, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_r6_sdr("cr3", 3, "", 0, @ptrCast(&pixel), camera.width, camera.height, null, 0, null, 0, false, false, true));
    try std.testing.expectEqual([4]u16{ 37, 37, 37, 37 }, pixel);
}

// The patch fit ends at a peak gain of four. At +1 EV hold only
// the curve lookup at the last measured knot. Leave the full exposure
// in the camera gain, black estimate and subsequent tone processing.
fn shoulder(neutral: RGB, ramp: f64, perturbed: bool, has_look: bool) !headroom.PatchShoulder {
    const limit = 4 * @min(neutral[0], neutral[1], neutral[2]);
    var patch = try headroom.PatchShoulder.init(neutral, if (perturbed) @min(ramp, limit) else ramp);
    patch.extended = has_look and perturbed and ramp > limit;
    return patch;
}

// Release the mapped camera input after warping and before allocating
// the development strips. The output buffer is shared by both passes.
export fn sg_r6_prepare(
    input: [*]const Pixel,
    input_count: usize,
    output: [*]Pixel,
    output_count: usize,
    planes: *const [3][4]f64,
    radius: f64,
    neutral: *const RGB,
    floor: *f64,
) c_int {
    if (input_count != 6986 * 4664 or output_count != count or
        !std.mem.eql(f64, &planes[1], &.{ 1, 0, 0, 0 })) return 1;
    floor.* = camera.prepare(std.heap.page_allocator, input[0..input_count], output[0..count], planes.*, radius, neutral.*) catch return 4;
    return 0;
}

export fn sg_r6_render(
    output: [*]Pixel,
    output_count: usize,
    planes: *const [3][4]f64,
    radius: f64,
    floor: f64,
    neutral: *const RGB,
    diagonal: *const RGB,
    signature: [*:0]const u8,
    baseline: f64,
    dcp: [*]const u8,
    dcp_len: usize,
    base: ?[*:0]const u8,
    table: ?[*]const u8,
    table_len: usize,
    points: ?[*]const u8,
    points_len: usize,
    perturbed: bool,
    mono: bool,
    wide: bool,
    info: *[8]f64,
) c_int {
    if (output_count != count) return 1;
    return renderProfile(output[0..count], planes, radius, floor, neutral, diagonal, signature, baseline, dcp[0..dcp_len], base, table, table_len, points, points_len, perturbed, if (mono) .replay else .color, wide, info);
}

const Output = enum { color, replay, monochrome };

// Only mix in the hue projection near equal red and blue gains.
// Taper to the original projection at a five percent difference.
fn hueWeight(neutral: RGB) u32 {
    const red = neutral[0];
    const blue = neutral[2];
    const difference = @abs(red - blue) / @min(red, blue);
    return @intFromFloat(@round(4096 * @max(0, 1 - 20 * difference)));
}

test "R6 hue weight is symmetric and independent of white balance scale" {
    try std.testing.expectEqual(4096, hueWeight(.{ 0.55, 1, 0.55 }));
    try std.testing.expectEqual(2048, hueWeight(.{ 0.5125, 1, 0.5 }));
    try std.testing.expectEqual(2048, hueWeight(.{ 0.25, 0.5, 0.25625 }));
    try std.testing.expectEqual(0, hueWeight(.{ 0.5, 1, 0.525 }));
    try std.testing.expectEqual(0, hueWeight(.{ 0.65, 1, 0.5 }));
}

fn renderProfile(
    pixels: []Pixel,
    planes: *const [3][4]f64,
    radius: f64,
    floor: f64,
    neutral: *const RGB,
    diagonal: *const RGB,
    signature: [*:0]const u8,
    baseline: f64,
    dcp: []const u8,
    base: ?[*:0]const u8,
    table: ?[*]const u8,
    table_len: usize,
    points: ?[*]const u8,
    points_len: usize,
    perturbed: bool,
    mode: Output,
    wide: bool,
    info: *[8]f64,
) c_int {
    if (!(floor >= 0 and std.math.isFinite(floor)) or
        !std.mem.eql(f64, &planes[1], &.{ 1, 0, 0, 0 })) return 1;
    const p = @import("dcp.zig").parse(dcp) catch return 2;
    const transform = cameraTransform(p, neutral.*, diagonal.*, std.mem.span(signature)) catch return 2;
    const ev = baseline + p.exposure_offset;
    if (!(ev >= 0 and ev <= 32)) return 2;
    const ramp = @exp2(ev + @as(f64, if (perturbed) 1 else 0));
    const mono = mode != .color;
    const look = sdr.readLook(table, table_len, points, points_len, mono) catch return 3;
    defer if (look) |l| l.deinit();
    if (look != null) {
        const name = std.mem.span(base orelse return 3);
        if (!std.mem.eql(u8, p.name, name) and
            !(std.mem.eql(u8, name, "Adobe Standard") and std.mem.eql(u8, p.name, "Adobe Standard v2"))) return 3;
    }

    const allocator = std.heap.page_allocator;
    // Use the same one-percent scene check as the 5D IV. Isolated
    // white sites can be real highlights and must not trigger a second pass.
    var patch = shoulder(transform.neutral, ramp, perturbed, look != null) catch return 2;
    if (patch.extended) patch.extended = @import("canon_mono.zig").needsShoulder(pixels, camera.width, transform.neutral);
    // Preserve the original clipped sites and their neighbours for
    // the detail pass. Only qualifying Color frames need a drop plane.
    const drops = if (!mono and patch.extended) allocator.alloc(u8, count) catch return 5 else null;
    defer if (drops) |values| allocator.free(values);
    if (!mono) patch.extended = false;
    const black = @min(1.0 / 256.0, floor * ramp);
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    develop(allocator, pixels, drops, .{
        .sensor = .{ .r6 = patch },
        .treatment = if (mono) .monochrome else .prophoto,
        .r6_hue_weight = if (mode == .monochrome and look != null) hueWeight(neutral.*) else 0,
        .look = look,
        .camera = &.{},
        .rgba = &.{},
        .width = camera.width,
        .transform = transform,
        .ramp = ramp,
        .response = &response,
        .black = black,
    }) catch return 5;
    if (!mono) detail.apply(allocator, pixels, camera.width, planes.*, radius, wide) catch return 6;
    if (drops) |values| applyDrops(pixels, values);
    info.* = .{
        transform.kelvin,             transform.share,              p.exposure_offset,
        if (p.map1 != null) 1 else 0, if (p.look != null) 1 else 0, 0,
        1,                            black,
    };
    return 0;
}

// A shared drop alone loses colour gradients. Fade over the last
// 256 codes, using one part peak and two parts individual channel.
// The peak moves the most and equal channels stay equal.
fn applyDrops(pixels: []Pixel, drops: []const u8) void {
    const width = 256;
    const start = 65535 - width;
    for (pixels, drops) |*rgb, drop| {
        if (drop == 0) continue;
        const peak: u32 = @max(rgb[0], rgb[1], rgb[2]) -| start;
        for (rgb) |*code| {
            const weight = peak + 2 * (code.* -| start);
            code.* -|= @intCast((weight * drop + 3 * width / 2) / (3 * width));
        }
    }
}

// The cross needs one original row on each side. Green recovery needs
// one filtered row. Delay replacing two original rows at each seam
// until the following strip has finished reading them.
fn develop(allocator: std.mem.Allocator, pixels: []Pixel, drops: ?[]u8, settings: sdr.Render) !void {
    const w = settings.width;
    const strip = 256 * w;
    const filtered = try allocator.alloc(Pixel, strip + 2 * w);
    defer allocator.free(filtered);
    const rgba = try allocator.alloc([4]u16, strip + 2 * w);
    defer allocator.free(rgba);
    var pending: []const [4]u16 = &.{};
    var start: usize = 0;
    while (start < pixels.len) : (start += strip) {
        const end = @min(start + strip, pixels.len);
        const first = start -| w;
        const last = @min(end + w, pixels.len);
        var job = settings;
        job.camera = filtered[0 .. last - first];
        job.rgba = rgba[0 .. last - first];
        try @import("camera_chroma.zig").cross(pixels, job.camera, w, first / w, job.transform.neutral, true);
        for (pixels[start - pending.len .. start], pending) |*dst, src| dst.* = src[0..3].*;
        try job.render();
        if (drops) |values| {
            job.sensor.r6.extended = true;
            for (values[start..end], start - first..) |*drop, i| drop.* = try job.r6ColorDrop(i);
        }
        const stop = if (end == pixels.len) end else end - 2 * w;
        for (pixels[start..stop], rgba[start - first .. stop - first]) |*dst, src| dst.* = src[0..3].*;
        pending = rgba[stop - first .. end - first];
    }
}

test "R6 validates geometry and profile before reading camera samples or writing output" {
    var out = [1]Pixel{.{ 10, 20, 30 }};
    const unity: RGB = @splat(1);
    var planes: [3][4]f64 = @splat(.{ 1, 0, 0, 0 });
    var info: [8]f64 = @splat(0);
    var black: f64 = 0;
    try std.testing.expectEqual(@as(c_int, 1), sg_r6_prepare(&out, 1, &out, count, &planes, 4200, &unity, &black));
    try std.testing.expectEqual(@as(c_int, 2), sg_r6_render(&out, count, &planes, 4200, 0, &unity, &unity, "", 0, "", 0, null, null, 0, null, 0, true, true, false, &info));
    const full = count;
    const call = struct {
        fn run(n: usize, k: *const [3][4]f64, target: *[1]Pixel, metadata: *[8]f64) c_int {
            return sg_r6_render(target, n, k, 4200, 0, &unity, &unity, "", 0, "", 0, null, null, 0, null, 0, false, false, false, metadata);
        }
    };
    try std.testing.expectEqual(@as(c_int, 1), call.run(full - 1, &planes, &out, &info));
    try std.testing.expectEqual(@as(c_int, 2), call.run(full, &planes, &out, &info));
    planes[1][1] = 0.001;
    try std.testing.expectEqual(@as(c_int, 1), call.run(full, &planes, &out, &info));
    try std.testing.expectEqual(Pixel{ 10, 20, 30 }, out[0]);
}

test "R6 cross and recovery retain two rows of context through a one-row final strip" {
    const matrix = [9]f64{ 0.7977, 0.1352, 0.0313, 0.2880, 0.7119, 0.0001, 0, 0, 0.8249 };
    const p = @import("dcp.zig").Profile{ .model = "Test", .matrix1 = matrix, .forward1 = matrix };
    const transform = try @import("profile_probe.zig").Transform.init(p, "Test", 5000, .{ 0.5, 1, 0.5 });
    const w = 5;
    var original: [w * 513]Pixel = undefined;
    for (&original, 0..) |*v, i| {
        const offset: u16 = @intCast(613 * i % 10000);
        v.* = .{ 28000 + offset, 65535 - offset, 34500 };
    }
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    var filtered: [original.len]Pixel = undefined;
    try @import("camera_chroma.zig").cross(&original, &filtered, w, 0, transform.neutral, true);
    const seam = 256 * w;
    const sample = headroom.unpack(filtered[seam]);
    const continuous = headroom.recoverAt(&filtered, w, seam, sample, transform.neutral);
    const clipped = headroom.recoverAt(filtered[seam..], w, 0, sample, transform.neutral);
    try std.testing.expect(continuous[1] != clipped[1]);
    var reference: [original.len][4]u16 = undefined;
    var job = sdr.Render{
        .camera = &filtered,
        .rgba = &reference,
        .width = w,
        .transform = transform,
        .ramp = 1,
        .sensor = .{ .r6 = try headroom.PatchShoulder.init(transform.neutral, 1) },
        .response = &response,
        .treatment = .prophoto,
    };
    for (0..3) |mode| {
        if (mode == 1) job.treatment = .monochrome;
        if (mode == 2) {
            job.ramp = 2.4;
            job.sensor.r6 = try shoulder(transform.neutral, job.ramp, true, true);
        }
        try job.render();
        var actual = original;
        try develop(std.testing.allocator, &actual, null, job);
        for (reference, actual) |expected, value| try std.testing.expectEqual(expected[0..3].*, value);
    }
    // Include both ends of each strip and the single-row tail.
    for (&original, 0..) |*v, i| v.* = if (i % 3 == 0) .{ 49151, 65535, 49151 } else .{ 30000, 60000, 30000 };
    try @import("camera_chroma.zig").cross(&original, &filtered, w, 0, transform.neutral, true);
    job.treatment = .prophoto;
    job.sensor.r6.extended = false;
    try job.render();
    var actual = original;
    var drops: [original.len]u8 = undefined;
    try develop(std.testing.allocator, &actual, &drops, job);
    job.sensor.r6.extended = true;
    for (reference, actual, drops, 0..) |expected, value, drop, i| {
        try std.testing.expectEqual(expected[0..3].*, value);
        try std.testing.expectEqual(try job.r6ColorDrop(i), drop);
    }
    try std.testing.expect(std.mem.max(u8, &drops) > 0);
    job.treatment = .monochrome;
    @memset(&filtered, .{ 49151, 65535, 49151 });
    job.sensor.r6.extended = false;
    try job.render();
    try std.testing.expectEqual(@as([4]u16, @splat(65535)), reference[seam]);
    job.sensor.r6.extended = true;
    try job.render();
    const gray = reference[seam][0];
    try std.testing.expect(gray < 65535);
    try std.testing.expectEqual([4]u16{ gray, gray, gray, 65535 }, reference[seam]);
}

test "R6 +1 EV holds only the shoulder at the highest measured gain" {
    const wb = RGB{ 0.5, 1, 0.625 };
    const last = try headroom.PatchShoulder.init(wb, 2);
    var extended = last;
    extended.extended = true;
    try std.testing.expectEqual(extended, try shoulder(wb, 2.4, true, true));
    try std.testing.expectEqual(last, try shoulder(wb, 2.4, true, false));
    try std.testing.expectEqual(last, try shoulder(wb, 2, true, true));
    try std.testing.expectEqual(try headroom.PatchShoulder.init(wb, 1.75), try shoulder(wb, 1.75, true, true));
    try std.testing.expectError(error.UnsupportedGain, shoulder(wb, 2.4, false, true));
}

test "R6 Color bounds the post-detail change and preserves channel order" {
    var pixels = [_]Pixel{ .{ 65535, 65407, 65279 }, @splat(65535), @splat(65535), .{ 65534, 65535, 65535 }, .{ 0, 61440, 65279 } };
    applyDrops(&pixels, &.{ 16, 0, 16, 16, 16 });
    try std.testing.expectEqual(Pixel{ 65519, 65396, 65274 }, pixels[0]);
    try std.testing.expectEqual(@as(Pixel, @splat(65535)), pixels[1]);
    try std.testing.expectEqual(@as(Pixel, @splat(65519)), pixels[2]);
    try std.testing.expectEqual(Pixel{ 65518, 65519, 65519 }, pixels[3]);
    try std.testing.expectEqual(Pixel{ 0, 61440, 65279 }, pixels[4]);
}

test "R6 lens controls reject invalid dimensions and non-CR3 data before writing" {
    var pixel: [4]u16 = @splat(42);
    for ([_]usize{ 0, camera.width }) |w| {
        try std.testing.expectEqual(@as(c_int, 1), sg_r6_lens("II", 2, "", 0, @ptrCast(&pixel), w, camera.height, null, 0, null, 0));
    }
    try std.testing.expectEqual([4]u16{ 42, 42, 42, 42 }, pixel);
}
