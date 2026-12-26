//! Cache unbalanced linear camera codes for the supported interpolations
//! and photo metadata. The DCP and decoded XMP are borrowed per Look call.
const std = @import("std");
const sdr = @import("sdr_profile.zig");
const dng = @import("dng_warp.zig");
const gr3 = @import("gr3_dng.zig");
const profile = @import("profile_render.zig");
const Transform = @import("profile_probe.zig").Transform;
const Camera = [3]u16;
const Pixel = [4]u16;
const allocator = std.heap.page_allocator;

const bayer = @import("bayer.zig");
const preview = @import("raw_preview.zig");
const Shoulder = @import("profile_headroom.zig").PatchShoulder;
const Plane = struct {
    storage: []Camera = &.{},
    floor: f64 = 0,
};

const Prepared = struct {
    model: enum { q3, gr3 },
    color: Plane = .{},
    mono: Plane = .{},
    standard: Plane = .{},
    width: usize,
    height: usize,
    neutral: [3]f64,
    baseline: f64,
    iso: u16 = 0,
    black: u16 = 0,
    white: u16 = 0,
    reverse: bool = false,
    reduced: bool = false,

    // A landscape GR III crop occupies the prefix of the active allocation.
    fn pixels(self: *const Prepared, plane: Plane) []Camera {
        return plane.storage[0 .. self.width * self.height];
    }
};

fn decode(data: []const u8, frame: *Prepared) c_int {
    if (gr3.parse(data)) |input| {
        const w, const h = gr3.dimensions(input.orientation);
        const ricoh = @import("gr3_frame.zig");
        frame.* = .{
            .model = .gr3,
            .width = w,
            .height = h,
            .neutral = input.neutral,
            .baseline = input.baseline,
            .reverse = input.orientation == 6,
            .iso = gr3.importIso(data) catch 0,
            .black = input.black,
            .white = input.white,
        };
        frame.color.storage = ricoh.cameraFrame(allocator, input, .profile) catch return 5;
        frame.mono.storage = ricoh.cameraFrame(allocator, input, .edge_green) catch return 5;
    } else |_| {
        var geometry: [17]f64 = undefined;
        if (!dng.sg_q3_geometry(data.ptr, data.len, &geometry)) return 1;
        const w: usize = @intFromFloat(geometry[0]);
        const h: usize = @intFromFloat(geometry[1]);
        const cal = dng.q3Calibration(data) catch return 3;
        const iso = dng.q3ImportIso(data) catch 0;
        frame.* = .{
            .model = .q3,
            .width = w,
            .height = h,
            .neutral = cal.neutral,
            .baseline = 0,
            .iso = iso,
        };
        const color = sdr.q3Noise(.prophoto, true, iso, true);
        frame.color.storage = sdr.corrected(allocator, data, geometry, cal.neutral, w, h, true, color) catch return 5;
        // Monochrome uses local green directions. At higher sensitivities
        // Standard also omits the ISO-dependent interpolation.
        if (color.low_iso_colour or bayer.isoStrength(iso) > 0)
            frame.mono.storage = sdr.corrected(allocator, data, geometry, cal.neutral, w, h, true, sdr.q3Noise(.monochrome, true, iso, true)) catch return 5;
        if (bayer.isoStrength(iso) > 0)
            frame.standard.storage = sdr.corrected(allocator, data, geometry, cal.neutral, w, h, true, sdr.q3Noise(.prophoto, false, iso, true)) catch return 5;
    }
    return 0;
}

pub export fn sg_raw_prepare(bytes: [*]const u8, len: usize, out: *?*Prepared, w: *usize, h: *usize) c_int {
    const frame = allocator.create(Prepared) catch return 5;
    frame.color = .{};
    frame.mono = .{};
    frame.standard = .{};
    const status = decode(bytes[0..len], frame);
    if (status != 0) {
        sg_raw_release(frame);
        return status;
    }
    for ([_]*Plane{ &frame.color, &frame.mono, &frame.standard }) |plane| {
        if (plane.storage.len == 0) continue;
        plane.floor = sdr.estimateBlack(allocator, frame.pixels(plane.*), frame.width, frame.neutral) catch {
            sg_raw_release(frame);
            return 6;
        };
    }
    w.* = frame.width;
    h.* = frame.height;
    out.* = frame;
    return 0;
}

pub export fn sg_raw_release(frame: ?*Prepared) void {
    const f = frame orelse return;
    for ([_]Plane{ f.color, f.mono, f.standard }) |p| allocator.free(p.storage);
    allocator.destroy(f);
}

// Measure footprint overlap in integer units. Each source pixel spans
// dst.width by dst.height units, each output spans src.width by src.height.
const Reduction = struct {
    src: *const Prepared,
    dst: *Prepared,

    fn run(self: *const Reduction, index: usize, ok: *bool) void {
        const src = self.src;
        const dst = self.dst;
        const area = src.width * src.height;
        var y = index;
        while (y < dst.height) : (y += sdr.workers) {
            const top = y * src.height;
            const bottom = top + src.height;
            for (0..dst.width) |x| {
                const left = x * src.width;
                const right = left + src.width;
                var sum = [3]u64{ 0, 0, 0 };
                for (top / dst.height..(bottom - 1) / dst.height + 1) |sy| {
                    const dy = @min(bottom, (sy + 1) * dst.height) - @max(top, sy * dst.height);
                    for (left / dst.width..(right - 1) / dst.width + 1) |sx| {
                        const dx = @min(right, (sx + 1) * dst.width) - @max(left, sx * dst.width);
                        const pixel = src.color.storage[sy * src.width + sx];
                        inline for (0..3) |c| sum[c] += pixel[c] * dx * dy;
                    }
                }
                const out = &dst.color.storage[y * dst.width + x];
                inline for (0..3) |c| out[c] = @intCast((sum[c] + area / 2) / area);
            }
        }
        ok.* = true;
    }
};

pub export fn sg_raw_reduce(src: *const Prepared, w: usize, h: usize, out: *?*Prepared) c_int {
    if (w == 0 or h == 0 or w >= src.width or h >= src.height) return 2;
    const dst = allocator.create(Prepared) catch return 5;
    dst.* = src.*;
    dst.width = w;
    dst.height = h;
    dst.reduced = true;
    // The preview shares one area-averaged plane across treatments.
    dst.mono = .{};
    dst.standard = .{};
    dst.color.storage = allocator.alloc(Camera, w * h) catch {
        allocator.destroy(dst);
        return 5;
    };
    const reduction = Reduction{ .src = src, .dst = dst };
    sdr.parallel(&reduction, Reduction.run) catch {
        sg_raw_release(dst);
        return 5;
    };
    out.* = dst;
    return 0;
}

const Settings = extern struct {
    exposure_ev: f64 = 0,
    temperature: f64 = 0,
    tint: f64 = 0,
    monochrome: bool = false,
};

// Both calibrations see the actual slider exposure. Only the projection
// and local contrast recipe differ between the two measured endpoints.
fn render(frame: *const Prepared, settings: sdr.Render, plus: bool) c_int {
    var job = settings;
    const mono = job.treatment == .monochrome;
    if (frame.model == .gr3) {
        if (!plus) job.sensor = .{ .gr3 = .standard };
        if (mono) {
            job.gr3_mono_pass = frame.iso == 100;
            job.gr3_hue = @import("gr3_mono.zig").projection(frame.iso, frame.black, frame.white, plus);
            if (!plus and frame.iso == 200 and job.ramp > 1 and frame.black == 64 and frame.white == 16312)
                job.gr3_whites = sdr.gr3Shoulder(job.transform.neutral, job.ramp, .prophoto, 0, false) catch return 4;
        }
    }
    if (frame.reduced) {
        preview.render(&job) catch return 7;
        return 0;
    }
    const status = sdr.finishProfile(job);
    if (!mono or status != 0) return status;
    if (frame.model == .gr3) return sdr.finishGr3Mono(job.rgba, job.width, frame.iso, plus);
    if (frame.iso >= 100 and frame.iso <= 500)
        @import("mono_contrast.zig").finish(allocator, job.rgba, job.width, if (plus) .q3_plus else .q3) catch return 7;
    return 0;
}

pub export fn sg_raw_look(frame: *const Prepared, dcp: [*]const u8, dcp_len: usize, rgba: [*]Pixel, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, options: *const Settings) c_int {
    if (w != frame.width or h != frame.height) return 2;
    const edits = options.*;
    if (!(@abs(edits.exposure_ev) <= 5) or (edits.temperature == 0 and edits.tint != 0)) return 8;
    const p = @import("dcp.zig").parse(dcp[0..dcp_len]) catch return 4;
    const q3 = frame.model == .q3;
    const name = if (q3) "Adobe Standard v2" else "Adobe Standard";
    if (!std.mem.eql(u8, p.name, name) or p.curve != null or p.disable_black) return 4;
    const base = frame.baseline + p.exposure_offset;
    if (!std.math.isFinite(base) or @abs(base) > 32 or (q3 and base < 0)) return 4;
    const white = if (edits.temperature == 0) frame.neutral else @import("dcp_neutral.zig").custom(p, edits.temperature, edits.tint) catch return 8;
    const transform = Transform.init(p, if (q3) "LEICA Q3" else "RICOH GR III", edits.temperature, white) catch return 4;
    const look = sdr.readLook(table, table_len, points, points_len, edits.monochrome) catch return 8;
    defer if (look) |l| l.deinit();
    const requested = if (edits.monochrome) frame.mono else if (look == null) frame.standard else frame.color;
    const plane = if (requested.storage.len == 0) frame.color else requested;
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    const ramp = @exp2(base + edits.exposure_ev);
    const n = transform.neutral;
    const minimum = @min(n[0], n[1], n[2]);
    const patch = Shoulder.atPeak(ramp / minimum);
    const job = sdr.Render{
        .sensor = if (q3) .{ .q3 = patch } else .{ .gr3_shoulder = patch },
        .treatment = if (edits.monochrome) .monochrome else .prophoto,
        .mono_noise = if (q3) bayer.isoStrength(frame.iso) else 0,
        .camera = frame.pixels(plane),
        .rgba = rgba[0 .. w * h],
        .width = w,
        .transform = transform,
        .ramp = ramp,
        .black = @min(1.0 / 256.0, ramp * plane.floor),
        .look = look,
        .response = &response,
    };
    // Preserve the reset projection below zero. Interpolate continuously
    // towards the +1 calibration only where the two paths differ.
    const changes = if (q3)
        edits.monochrome and !frame.reduced and frame.iso >= 100 and frame.iso <= 500
    else
        edits.monochrome or @exp2(base) / minimum < 1.5;
    const t = if (changes) std.math.clamp(edits.exposure_ev, 0, 1) else 1;
    const status = render(frame, job, t == 1);
    if (status != 0) return status;
    if (t > 0 and t < 1) {
        const end = allocator.alloc(Pixel, w * h) catch return 5;
        defer allocator.free(end);
        var alternate = job;
        alternate.rgba = end;
        const result = render(frame, alternate, true);
        if (result != 0) return result;
        const weight: u32 = @intFromFloat(@round(t * 65535));
        for (job.rgba, end) |*dst, other| {
            inline for (0..3) |i| dst[i] = @intCast((dst[i] * (65535 - weight) + other[i] * weight + 32767) / 65535);
        }
    }
    if (frame.reverse) std.mem.reverse(Pixel, job.rgba);
    return 0;
}

test "RAW prepare rejects incomplete input without publishing a partial frame" {
    var frame: ?*Prepared = null;
    var w: usize = 1;
    var h: usize = 2;
    try std.testing.expectEqual(1, sg_raw_prepare("", 0, &frame, &w, &h));
    const data = gr3.fixture();
    try std.testing.expectEqual(5, sg_raw_prepare(&data, data.len, &frame, &w, &h));
    try std.testing.expect(frame == null and w == 1 and h == 2);
    sg_raw_release(frame);
}

test "RAW prepare decodes a constant GR III strip and keeps the active crop after input release" {
    // Category zero takes a single zero bit. All predictions remain 8192.
    const payload = 72 + gr3.sensor_width * gr3.sensor_height / 8 + 2;
    var frame: ?*Prepared = null;
    defer sg_raw_release(frame);
    var w: usize = 0;
    var h: usize = 0;
    {
        const data = try std.testing.allocator.alloc(u8, 656 + payload);
        defer std.testing.allocator.free(data);
        data[0..660].* = gr3.fixture();
        dng.field(data, 286, .little, 279, 4, 1, payload);
        const jpeg = data[656..];
        @memset(jpeg, 0);
        _ = try std.fmt.hexToBytes(jpeg, "ffd8ffc3000e0e0fe00bf002001100011100ffc4002200");
        jpeg[23] = 1;
        jpeg[27] = 14;
        for (jpeg[39..54], 0..) |*code, i| code.* = @intCast(i);
        _ = try std.fmt.hexToBytes(jpeg[54..], "ffe000040000ffda000a0200000100010000");
        @memcpy(jpeg[payload - 2 ..], "\xff\xd9");
        try std.testing.expectEqual(0, sg_raw_prepare(data.ptr, data.len, &frame, &w, &h));
    }
    const f = frame.?;
    try std.testing.expect(w == gr3.width and h == gr3.height and f.pixels(f.color).len == w * h);
    try std.testing.expect(f.model == .gr3 and !f.reverse and !f.reduced);
    try std.testing.expectEqual(@as(f64, 0), f.color.floor);
    const code = @as(u16, @intFromFloat(@as(f32, 8192 - 64) * (65535.0 / (16314.0 - 64.0))));
    try std.testing.expectEqual(code, f.pixels(f.color)[0][0]);
    try std.testing.expectEqual(code, f.pixels(f.color)[w * h - 1][2]);
}

test "RAW reduction shares fractional footprints and preserves full-size calibration" {
    const row = [_]Camera{ @splat(0), @splat(12), @splat(60) };
    var pixels = row ++ row;
    const src = Prepared{
        .model = .q3,
        .color = .{ .storage = &pixels, .floor = 0.001 },
        .width = 3,
        .height = 2,
        .neutral = .{ 0.5, 1, 0.75 },

        .baseline = 0,
    };
    var out: ?*Prepared = null;
    defer sg_raw_release(out);
    try std.testing.expectEqual(2, sg_raw_reduce(&src, 0, 1, &out));
    try std.testing.expectEqual(2, sg_raw_reduce(&src, 4, 1, &out));
    try std.testing.expectEqual(0, sg_raw_reduce(&src, 2, 1, &out));
    @memset(&pixels, @splat(0));
    try std.testing.expectEqualSlices(Camera, &.{ @splat(4), @splat(44) }, out.?.pixels(out.?.color));
    try std.testing.expectEqual(src.color.floor, out.?.color.floor);
    try std.testing.expectEqual(src.neutral, out.?.neutral);
    try std.testing.expect(out.?.reduced);
}

fn testProfile(model: []const u8, name: []const u8) [192]u8 {
    var bytes: [192]u8 = @splat(0);
    @memcpy(bytes[0..10], "IIRC\x08\x00\x00\x00\x05\x00");
    dng.field(&bytes, 10, .little, 50708, 2, @intCast(model.len + 1), 80);
    dng.field(&bytes, 22, .little, 50721, 10, 9, 112);
    dng.field(&bytes, 34, .little, 50936, 2, @intCast(name.len + 1), 94);
    dng.field(&bytes, 46, .little, 50964, 10, 9, 112);
    dng.field(&bytes, 58, .little, 51109, 10, 1, 184);
    @memcpy(bytes[80..][0..model.len], model);
    @memcpy(bytes[94..][0..name.len], name);
    for (0..10) |i| {
        bytes[112 + 8 * i] = @intFromBool(i % 4 == 0 or i == 9);
        bytes[116 + 8 * i] = 1;
    }
    return bytes;
}

test "RAW Look validates the profile and EV, preserves camera samples and reverses a GR III portrait" {
    const original = [_]Camera{ @splat(0), @splat(preview.knot(48)), @splat(preview.knot(80)), @splat(65535) };
    var pixels = original;
    var frame = Prepared{
        .model = .gr3,
        .color = .{ .storage = &pixels },
        .width = 2,
        .height = 2,
        .neutral = @splat(1),
        .baseline = 0,
        .reverse = true,
    };
    const gr = testProfile("RICOH GR III", "Adobe Standard");
    const q = testProfile("LEICA Q3", "Adobe Standard v2");
    var table: [24 + 36 * 16 * 16 * 12]u8 = undefined;
    @import("enhanced_profile.zig").fixture(&table);
    const points = std.mem.asBytes(&[_]f32{ 0, 0, 1, 1 });
    var out: [4]Pixel = @splat(@splat(1));
    try std.testing.expectEqual(2, sg_raw_look(&frame, &gr, gr.len, &out, 1, 4, &table, table.len, points, points.len, &.{}));
    try std.testing.expectEqual(8, sg_raw_look(&frame, &gr, gr.len, &out, 2, 2, &table, table.len, points, points.len, &.{ .exposure_ev = 5.01 }));
    try std.testing.expectEqual(4, sg_raw_look(&frame, &q, q.len, &out, 2, 2, &table, table.len, points, points.len, &.{}));
    try std.testing.expectEqual(8, sg_raw_look(&frame, &gr, gr.len, &out, 2, 2, "", 0, points, points.len, &.{}));
    try std.testing.expectEqual(@as(Pixel, @splat(1)), out[0]);
    try std.testing.expectEqual(0, sg_raw_look(&frame, &gr, gr.len, &out, 2, 2, &table, table.len, points, points.len, &.{}));
    try std.testing.expect(out[0][0] > out[1][0] and out[1][0] > out[2][0] and out[2][0] > out[3][0]);
    for (out) |pixel| try std.testing.expectEqual(65535, pixel[3]);
    frame.model = .q3;
    frame.reverse = false;
    frame.reduced = true;
    var reduced: [4]Pixel = undefined;
    try std.testing.expectEqual(0, sg_raw_look(&frame, &q, q.len, &reduced, 2, 2, &table, table.len, points, points.len, &.{}));
    std.mem.reverse(Pixel, &out);
    try std.testing.expectEqual(out, reduced);
    try std.testing.expectEqual(original, pixels);
}

test "RAW exposure spans five stops each way with continuous reset and optional Look" {
    var pixels: [4]Camera = @splat(@splat(1800));
    var frame = Prepared{
        .model = .gr3,
        .color = .{ .storage = &pixels },
        .width = 2,
        .height = 2,
        .neutral = @splat(1),
        .baseline = -1,
    };
    const p = testProfile("RICOH GR III", "Adobe Standard");
    var out: [4]Pixel = undefined;
    for ([_]bool{ false, true }) |reduced| {
        frame.reduced = reduced;
        var prior: u16 = 0;
        for ([_]f64{ -5, -4, -3, -2, -1, -0.01, 0, 0.01, 0.5, 1, 2, 3, 4, 5 }) |ev| {
            try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &out, 2, 2, null, 0, null, 0, &.{ .exposure_ev = ev }));
            try std.testing.expect(out[0][0] > prior);
            if (ev == 0 or ev == 0.01) try std.testing.expect(out[0][0] - prior < 100);
            prior = out[0][0];
        }
    }
    const original = out;
    for ([_]Settings{ .{ .temperature = 0, .tint = 10 }, .{ .temperature = 5000, .tint = 151 }, .{ .exposure_ev = std.math.nan(f64) }, .{ .exposure_ev = -5.1 }, .{ .monochrome = true } }) |bad| {
        try std.testing.expectEqual(8, sg_raw_look(&frame, &p, p.len, &out, 2, 2, null, 0, null, 0, &bad));
    }
    try std.testing.expectEqual(original, out);
}

test "RAW custom white changes colour without affecting As Shot and Monochrome stays grey" {
    var pixels: [4]Camera = @splat(.{ 9000, 12000, 7000 });
    var frame = Prepared{
        .model = .q3,
        .color = .{ .storage = &pixels },
        .width = 2,
        .height = 2,
        .neutral = @splat(1),
        .baseline = 0,
    };
    const p = testProfile("LEICA Q3", "Adobe Standard v2");
    var table: [24 + 36 * 16 * 16 * 12]u8 = undefined;
    @import("enhanced_profile.zig").fixture(&table);
    const points = std.mem.asBytes(&[_]f32{ 0, 0, 1, 1 });
    var out: [4]Pixel = undefined;
    for ([_]bool{ false, true }) |reduced| {
        frame.reduced = reduced;
        try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &out, 2, 2, &table, table.len, points, points.len, &.{}));
        const original = out;
        try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &out, 2, 2, &table, table.len, points, points.len, &.{ .temperature = 4500, .tint = 10 }));
        try std.testing.expect(!std.mem.eql(u16, &out[0], &original[0]));
        try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &out, 2, 2, &table, table.len, points, points.len, &.{ .monochrome = true }));
        for (out) |px| try std.testing.expect(px[0] == px[1] and px[1] == px[2] and px[3] == 65535);
        try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &out, 2, 2, &table, table.len, points, points.len, &.{}));
        try std.testing.expectEqual(original, out);
    }
}
