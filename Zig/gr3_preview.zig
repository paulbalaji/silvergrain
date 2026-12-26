// Offline GR III preview comparison. Reduce the sensor before applying
// the camera transform. No full-resolution RGB frame or TIFF staging.
const std = @import("std");
const dng = @import("gr3_dng.zig");
const reduce = @import("gr3_reduce.zig");
const sdr = @import("sdr_profile.zig");
const scene = @import("import_scene.zig");
const profile = @import("profile_render.zig");
const Camera = [3]u16;
const Pixel = [4]u16;
const RGB = [3]f64;

fn camera(allocator: std.mem.Allocator, input: dng.Input, frame: []Camera) !void {
    {
        const raw = try allocator.alloc(u16, dng.sensor_width * dng.sensor_height);
        defer allocator.free(raw);
        try @import("gr3_jpeg.zig").decode(input.payload, raw);
        for (raw) |v| if (v > 16383) return error.InvalidSample;
        reduce.reduce(raw, input.black, input.white, frame);
    }
    // Sample the black floor on the same upright grid as full-size
    // imports. EXIF 6 adds a half-turn after applying the profile.
    if (input.orientation == 1) return;
    const tmp = try allocator.dupe(Camera, frame);
    defer allocator.free(tmp);
    for (0..reduce.height) |y| {
        for (0..reduce.width) |x| {
            const i = (reduce.width - 1 - x) * reduce.height + y;
            frame[i] = tmp[y * reduce.width + x];
        }
    }
}

// Estimate a* and b* from L* at two scales. Regularise the slope towards
// constant chromaticity (a*, b* proportional to L* + 16). A four L*
// standard deviation gives the two neighbourhood sizes equal influence.
const Pair = @Vector(2, f64);
const Fit = struct {
    slope: Pair,
    offset: Pair,
    variance: f64,
};

fn fit(lab: []const RGB, w: usize, i: usize, comptime r: usize) Fit {
    var sum: f64 = 0;
    var square: f64 = 0;
    var colour: Pair = @splat(0);
    var cross: Pair = @splat(0);
    for (0..2 * r + 1) |dy| {
        const row = @min(i / w + dy -| r, lab.len / w - 1) * w;
        for (0..2 * r + 1) |dx| {
            const c = lab[row + @min(i % w + dx -| r, w - 1)];
            const x = c[0] + 16;
            const ab = Pair{ c[1], c[2] };
            sum += x;
            square += x * x;
            colour += ab;
            cross += ab * @as(Pair, @splat(x));
        }
    }
    const n = (2 * r + 1) * (2 * r + 1);
    const m = sum / n;
    const mean = colour / @as(Pair, @splat(n));
    const variance = @max(0, square / n - m * m);
    const slope = (cross / @as(Pair, @splat(n)) + mean * @as(Pair, @splat(16 / m - m))) / @as(Pair, @splat(variance + 16));
    return .{ .slope = slope, .offset = mean - slope * @as(Pair, @splat(m)), .variance = variance };
}

// Average overlapping fits before evaluating them at the centre
// lightness. Five rows suffice for both scales, including replicated edges.
const Model = struct { small: Fit, large: Fit };
fn predict(rows: []const Model, w: usize, h: usize, i: usize, x: f64, comptime r: usize) Pair {
    var sum: Pair = @splat(0);
    for (0..2 * r + 1) |dy| {
        const row = @min(i / w + dy -| r, h - 1) % 5 * w;
        for (0..2 * r + 1) |dx| {
            const m = rows[row + @min(i % w + dx -| r, w - 1)];
            const f = if (r == 1) m.small else m.large;
            sum += f.slope * @as(Pair, @splat(x)) + f.offset;
        }
    }
    return sum / @as(Pair, @splat((2 * r + 1) * (2 * r + 1)));
}

fn filter(allocator: std.mem.Allocator, pixels: []Pixel, w: usize) !void {
    const h = pixels.len / w;
    const lab = try allocator.alloc(RGB, pixels.len);
    defer allocator.free(lab);
    {
        const table = try allocator.create([65536]f64);
        defer allocator.destroy(table);
        sdr.decodeTable(table);
        for (pixels, lab) |p, *dst| dst.* = scene.toLab(sdr.decodePixel(table, p[0..3].*));
    }
    const rows = try allocator.alloc(Model, 5 * w);
    defer allocator.free(rows);
    for (0..h + 2) |y| {
        if (y < h) for (rows[y % 5 * w ..][0..w], y * w..) |*m, i| {
            m.* = .{ .small = fit(lab, w, i, 1), .large = fit(lab, w, i, 2) };
        };
        if (y < 2) continue;
        for (pixels[(y - 2) * w ..][0..w], (y - 2) * w..) |*p, i| {
            const l = lab[i][0];
            const small = predict(rows, w, h, i, l + 16, 1);
            const large = predict(rows, w, h, i, l + 16, 2);
            const weight = 16 / (16 + rows[i % (5 * w)].large.variance);
            const ab = small + (large - small) * @as(Pair, @splat(weight));
            p[0..3].* = sdr.protectedCodes(p[0..3].*, .{ l, ab[0], ab[1] });
        }
    }
}

export fn sg_gr3_preview(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*]Pixel, w: usize, h: usize, table: [*]const u8, table_len: usize, points: [*]const u8, points_len: usize, mono: bool) c_int {
    const input = dng.parse(bytes[0..len]) catch return 1;
    const upright = input.orientation == 1;
    if (w != (if (upright) reduce.width else reduce.height) or h != (if (upright) reduce.height else reduce.width)) return 2;
    const p = @import("dcp.zig").parse(dcp[0..dcp_len]) catch return 4;
    const ev = input.baseline + p.exposure_offset;
    if (!sdr.supportsLook(p.name) or p.curve != null or p.disable_black or !std.math.isFinite(ev) or @abs(ev) > 32) return 4;
    const transform = @import("profile_probe.zig").Transform.init(p, "RICOH GR III", 0, input.neutral) catch return 4;
    const look = @import("enhanced_profile.zig").init(table[0..table_len], points[0..points_len]) catch return 8;
    defer look.deinit();
    const ramp = @exp2(ev);
    const iso = if (mono) 0 else dng.importIso(bytes[0..len]) catch return 9;
    const patch = if (mono) null else sdr.gr3Shoulder(transform.neutral, ramp, .imported, iso, false) catch return 4;
    const allocator = std.heap.page_allocator;
    {
        const frame = allocator.alloc(Camera, w * h) catch return 5;
        defer allocator.free(frame);
        camera(allocator, input, frame) catch return 5;
        const black = sdr.estimateBlack(allocator, frame, w, transform.neutral) catch return 6;
        var response: profile.Response = undefined;
        profile.sg_fitted_response(&response);
        // The reduced samples no longer have a Bayer phase. Omit all
        // native-scale sharpening and phase-specific corrections.
        const job = sdr.Render{
            .response = &response,
            .sensor = if (patch) |curve| .{ .gr3_shoulder = curve } else .{ .gr3 = .standard },
            .look = look,
            .treatment = if (mono) .monochrome else .prophoto,
            .camera = frame,
            .rgba = rgba[0 .. w * h],
            .width = w,
            .transform = transform,
            .ramp = ramp,
            .black = @min(1.0 / 256.0, ramp * black),
        };
        job.render() catch return 7;
    }
    if (input.orientation == 6) std.mem.reverse(Pixel, rgba[0 .. w * h]);
    if (!mono) filter(allocator, rgba[0 .. w * h], w) catch return 7;
    return 0;
}

test "preview rejects swapped dimensions and missing DCP before touching output" {
    var raw = dng.fixture();
    var out = [_]Pixel{@splat(1234)};
    for ([_]u8{ 1, 6, 8 }) |orientation| {
        raw[54] = orientation;
        const w = if (orientation == 1) reduce.width else reduce.height;
        const h = if (orientation == 1) reduce.height else reduce.width;
        try std.testing.expectEqual(2, sg_gr3_preview(&raw, raw.len, "", 0, &out, h, w, "", 0, "", 0, false));
        try std.testing.expectEqual(4, sg_gr3_preview(&raw, raw.len, "", 0, &out, w, h, "", 0, "", 0, true));
        try std.testing.expectEqual(@as(Pixel, @splat(1234)), out[0]);
    }
}

test "preview chroma averages both borders of a constant lightness strip" {
    // With no lightness variance, the five-site fit reduces to two
    // box averages of chroma. Check both ends of the rolling buffer.
    const gray = scene.proPhotoCodes(scene.fromLab(.{ 48, 0, 0 }));
    const red = scene.proPhotoCodes(scene.fromLab(.{ 48, 25, 0 }));
    var pixels: [7]Pixel = @splat(gray ++ [_]u16{65535});
    pixels[0] = red ++ [_]u16{65535};
    var reverse = pixels;
    std.mem.reverse(Pixel, &reverse);
    try filter(std.testing.allocator, &pixels, 1);
    try filter(std.testing.allocator, &reverse, 1);
    var table: [65536]f64 = undefined;
    sdr.decodeTable(&table);
    for (pixels, [_]f64{ 12, 9, 6, 3, 1, 0, 0 }, 0..) |pixel, a, i| {
        try std.testing.expectEqual(pixel, reverse[pixels.len - 1 - i]);
        const lab = scene.toLab(sdr.decodePixel(&table, pixel[0..3].*));
        try std.testing.expectApproxEqAbs(48.0, lab[0], 0.01);
        try std.testing.expectApproxEqAbs(a, lab[1], 0.01);
        try std.testing.expectApproxEqAbs(0.0, lab[2], 0.01);
        try std.testing.expectEqual(65535, pixel[3]);
    }
}
