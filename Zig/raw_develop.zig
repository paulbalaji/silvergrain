//! Cache unbalanced linear camera codes for the supported interpolations
//! and photo metadata. The DCP and decoded XMP are borrowed per Look call.
const std = @import("std");
const sdr = @import("sdr_profile.zig");
const dng = @import("dng_warp.zig");
const gr3 = @import("gr3_dng.zig");
const Transform = @import("profile_probe.zig").Transform;
const Camera = [3]u16;
const Pixel = [4]u16;
const allocator = std.heap.page_allocator;

const wb = @import("dcp_neutral.zig");
const bayer = @import("bayer.zig");
const preview = @import("raw_preview.zig");
const Shoulder = @import("profile_headroom.zig").PatchShoulder;
const Plane = struct {
    storage: []Camera = &.{},
    floor: f64 = 0,
};

const Prepared = struct {
    model: enum { q3, gr3 },
    colour: Plane = .{},
    raw: []const u8 = &.{},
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

// Keep one plane for Develop. A full-size export borrows its own
// alternative interpolation for the duration of that Look only.
fn alternate(frame: *const Prepared, mono: bool, standard: bool) !?Plane {
    const high_iso_standard = standard and frame.model == .q3 and bayer.isoStrength(frame.iso) > 0;
    if (frame.raw.len == 0 or !(mono or high_iso_standard)) return null;
    const data = frame.raw;
    const camera = if (frame.model == .gr3)
        try @import("gr3_frame.zig").cameraFrame(allocator, try gr3.parse(data), .edge_green)
    else blk: {
        var geometry: [17]f64 = undefined;
        if (!dng.sg_q3_geometry(data.ptr, data.len, &geometry)) return error.InvalidDng;
        const noise = sdr.q3Noise(if (mono) .monochrome else .prophoto, mono, frame.iso, true);
        break :blk try sdr.corrected(allocator, data, geometry, frame.neutral, frame.width, frame.height, true, noise);
    };
    errdefer allocator.free(camera);
    return .{ .storage = camera, .floor = try sdr.estimateBlack(allocator, camera[0 .. frame.width * frame.height], frame.width, frame.neutral) };
}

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
        frame.colour.storage = ricoh.cameraFrame(allocator, input, .profile) catch return 5;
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
        const colour = sdr.q3Noise(.prophoto, true, iso, true);
        frame.colour.storage = sdr.corrected(allocator, data, geometry, cal.neutral, w, h, true, colour) catch return 5;
        if (!colour.low_iso_colour and bayer.isoStrength(iso) == 0) return 0;
    }
    frame.raw = allocator.dupe(u8, data) catch return 5;
    return 0;
}

pub export fn sg_raw_prepare(bytes: ?[*]const u8, len: usize, out: ?*?*Prepared, w: ?*usize, h: ?*usize) c_int {
    if (bytes == null or out == null or w == null or h == null) return 1;
    const frame = allocator.create(Prepared) catch return 5;
    frame.colour = .{};
    frame.raw = &.{};
    const status = decode(bytes.?[0..len], frame);
    if (status != 0) {
        sg_raw_release(frame);
        return status;
    }
    frame.colour.floor = sdr.estimateBlack(allocator, frame.pixels(frame.colour), frame.width, frame.neutral) catch {
        sg_raw_release(frame);
        return 6;
    };
    w.?.* = frame.width;
    h.?.* = frame.height;
    out.?.* = frame;
    return 0;
}

pub export fn sg_raw_release(frame: ?*Prepared) void {
    const f = frame orelse return;
    allocator.free(f.raw);
    allocator.free(f.colour.storage);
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
                        const pixel = src.colour.storage[sy * src.width + sx];
                        inline for (0..3) |c| sum[c] += pixel[c] * dx * dy;
                    }
                }
                const out = &dst.colour.storage[y * dst.width + x];
                inline for (0..3) |c| out[c] = @intCast((sum[c] + area / 2) / area);
            }
        }
        ok.* = true;
    }
};

pub export fn sg_raw_reduce(source: ?*const Prepared, w: usize, h: usize, out: ?*?*Prepared) c_int {
    const src = source orelse return 1;
    if (out == null) return 1;
    if (w == 0 or h == 0 or w >= src.width or h >= src.height) return 2;
    // Round the short edge to the nearest pixel at the requested long edge.
    const x = w * src.height;
    const y = h * src.width;
    if (@max(x, y) - @min(x, y) > @max(src.width, src.height) / 2) return 2;
    const dst = allocator.create(Prepared) catch return 5;
    dst.* = src.*;
    dst.width = w;
    dst.height = h;
    dst.reduced = true;
    // The preview shares one area-averaged plane across treatments.
    dst.raw = &.{};
    dst.colour.storage = allocator.alloc(Camera, w * h) catch {
        allocator.destroy(dst);
        return 5;
    };
    const reduction = Reduction{ .src = src, .dst = dst };
    sdr.parallel(&reduction, Reduction.run) catch {
        sg_raw_release(dst);
        return 5;
    };
    out.?.* = dst;
    return 0;
}

const Settings = extern struct {
    exposure_ev: f64 = 0,
    temperature: f64 = 0,
    tint: f64 = 0,
    monochrome: bool = false,
    custom_white: bool = false,
};

fn readProfile(frame: *const Prepared, data: []const u8) !@import("dcp.zig").Profile {
    const p = try @import("dcp.zig").parse(data);
    const supported = if (frame.model == .q3) sdr.q3ProfileV2(p) else std.ascii.eqlIgnoreCase(p.model, "RICOH GR III") and std.mem.eql(u8, p.name, "Adobe Standard");
    const base = frame.baseline + p.exposure_offset;
    if (!supported or p.curve != null or p.disable_black or !std.math.isFinite(base) or @abs(base) > 32 or (frame.model == .q3 and base < 0)) return error.UnsupportedProfile;
    return p;
}

pub export fn sg_raw_as_shot(source: ?*const Prepared, dcp: ?[*]const u8, len: usize, out: ?*Settings) c_int {
    const frame = source orelse return 1;
    if (dcp == null or out == null) return 1;
    const p = readProfile(frame, dcp.?[0..len]) catch return 4;
    const k, const tint = wb.asShot(p, frame.neutral) catch return 4;
    out.?.* = .{ .temperature = k, .tint = tint };
    return 0;
}

fn atStop(frame: *const Prepared, settings: sdr.Render, base: f64, floor: f64, stop: f64) !sdr.Render {
    var job = settings;
    const plus = stop > 0;
    const n = job.transform.neutral;
    job.ramp = @exp2(base + stop);
    job.black = @min(1.0 / 256.0, job.ramp * floor);
    const patch = Shoulder.atPeak(job.ramp / @min(n[0], n[1], n[2]));
    job.sensor = if (frame.model == .q3) .{ .q3 = patch } else .{ .gr3_shoulder = patch };
    const mono = job.treatment == .monochrome;
    if (frame.model == .gr3) {
        // The calibration and sensor recovery belong to the capture.
        // Moving the white slider must not switch them on or off.
        const calibrated = (try sdr.gr3Shoulder(frame.neutral, @exp2(base), .prophoto, 0, false)) != null;
        if (!plus and (mono or !calibrated)) job.sensor = .{ .gr3 = .standard };
        if (mono) {
            job.gr3_mono_pass = frame.iso == 100;
            job.gr3_hue = @import("gr3_mono.zig").projection(frame.iso, frame.black, frame.white, plus);
            if (!plus and calibrated and frame.iso == 200 and job.ramp > 1 and frame.black == 64 and frame.white == 16312)
                job.gr3_whites = patch;
        }
    }
    return job;
}

fn render(frame: *const Prepared, job: sdr.Render, plus: bool) c_int {
    const status = sdr.finishProfile(job);
    if (job.treatment != .monochrome or status != 0) return status;
    if (frame.model == .gr3) return sdr.finishGr3Mono(job.rgba, job.width, frame.iso, plus);
    if (frame.iso >= 100 and frame.iso <= 500)
        @import("mono_contrast.zig").finish(allocator, job.rgba, job.width, if (plus) .q3_plus else .q3) catch return 7;
    return 0;
}

// Interpolate rendered stops, never shoulder coefficients. Accumulate the
// per-channel envelope outwards from reset so detail and Look adjustments
// cannot introduce a dip. The two calibrated full-size As Shot exports are
// fixed anchors, even where the original +1 code is below the reset code.
fn expose(frame: *const Prepared, job: sdr.Render, base: f64, floor: f64, edits: Settings) c_int {
    const ev = edits.exposure_ev;
    // The shipped Adobe profiles have two calibrated HueSatMaps. Matrix-only
    // profiles, custom whites and previews have no fixed export pair.
    const legacy = !frame.reduced and !edits.custom_white and job.transform.map2 != null;
    const start: usize = @intFromBool(legacy and ev >= 1);
    const last: usize = @intFromFloat(@ceil(@abs(ev)));
    var storage: [6]preview.Stop = undefined;
    const stops = storage[0 .. last - start + 1];
    for (stops, start..) |*stop, i| {
        const level: f64 = @floatFromInt(i);
        const fraction = @min(1, @abs(ev) - level + 1);
        stop.* = .{
            .job = atStop(frame, job, base, floor, if (ev < 0) -level else level) catch return 4,
            .direction = if (ev < 0) .down else if (legacy and i == 1) .fixed else .up,
            .weight = @intFromFloat(@round(fraction * 65535)),
        };
    }
    if (frame.reduced) {
        preview.render(stops) catch return 7;
        return 0;
    }
    const status = render(frame, stops[0].job, start == 1);
    if (status != 0 or stops.len == 1) return status;
    const next = allocator.alloc(Pixel, job.rgba.len) catch return 5;
    defer allocator.free(next);
    for (stops[1..]) |*stop| {
        stop.job.rgba = next;
        const result = render(frame, stop.job, ev > 0);
        if (result != 0) return result;
        for (job.rgba, next) |*dst, other| dst.* = stop.blend(dst.*, other);
    }
    return 0;
}

pub export fn sg_raw_look(source: ?*const Prepared, dcp: ?[*]const u8, dcp_len: usize, rgba: ?[*]Pixel, w: usize, h: usize, rgba_len: usize, row_bytes: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, options: ?*const Settings) c_int {
    const frame = source orelse return 1;
    if (dcp == null or rgba == null or options == null) return 1;
    if (w != frame.width or h != frame.height or w == 0 or h == 0) return 2;
    const packed_bytes = w * @sizeOf(Pixel);
    if (row_bytes < packed_bytes or row_bytes % @alignOf(Pixel) != 0 or
        rgba_len < packed_bytes or h - 1 > (rgba_len - packed_bytes) / row_bytes) return 2;
    const edits = options.?.*;
    if (!(@abs(edits.exposure_ev) <= 5)) return 8;
    const p = readProfile(frame, dcp.?[0..dcp_len]) catch return 4;
    const q3 = frame.model == .q3;
    const base = frame.baseline + p.exposure_offset;
    const white = if (!edits.custom_white) frame.neutral else wb.custom(p, edits.temperature, edits.tint) catch |err| switch (err) {
        error.InvalidTemperature, error.InvalidNeutral => return 8,
        else => return 4,
    };
    const transform = Transform.init(p, p.model, if (edits.custom_white) edits.temperature else 0, white) catch return 4;
    const look = sdr.readLook(table, table_len, points, points_len, edits.monochrome) catch return 8;
    defer if (look) |l| l.deinit();
    const extra = alternate(frame, edits.monochrome, look == null) catch return 5;
    defer if (extra) |plane| allocator.free(plane.storage);
    const plane = extra orelse frame.colour;
    const temp = if (row_bytes == packed_bytes) null else allocator.alloc(Pixel, w * h) catch return 5;
    defer if (temp) |buf| allocator.free(buf);
    const job = sdr.Render{
        .sensor = undefined,
        .treatment = if (edits.monochrome) .monochrome else .prophoto,
        .mono_noise = if (q3) bayer.isoStrength(frame.iso) else 0,
        .camera = frame.pixels(plane),
        .rgba = temp orelse rgba.?[0 .. w * h],
        .width = w,
        .transform = transform,
        .recovery_neutral = frame.neutral,
        .ramp = undefined,
        .look = look,
        .response = &sdr.tables().response,
    };
    const status = expose(frame, job, base, plane.floor, edits);
    if (status != 0) return status;
    if (frame.reverse) std.mem.reverse(Pixel, job.rgba);
    if (temp) |buf| {
        const bytes: [*]u8 = @ptrCast(rgba.?);
        for (0..h) |row| @memcpy(bytes[row * row_bytes ..][0..packed_bytes], std.mem.sliceAsBytes(buf[row * w ..][0..w]));
    }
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

fn syntheticRaw(q3: bool) ![]u8 {
    // One zero bit per sample keeps both JPEG predictors at 8192.
    const mosaic = @import("q3_mosaic.zig");
    const count: usize = if (q3) mosaic.sensor_width * mosaic.sensor_height else gr3.sensor_width * gr3.sensor_height;
    const offset: usize = if (q3) 1376 else 656;
    const payload = count / 8 + @as(usize, if (q3) 66 else 72) + 2;
    const data = try std.testing.allocator.alloc(u8, offset + payload);
    errdefer std.testing.allocator.free(data);
    @memset(data, 0);
    if (q3) {
        // Extend the calibration fixture with EXIF ISO and move the raw
        // IFD past it to make room for the five strip tags.
        data[0..1092].* = dng.q3CalibrationFixture();
        std.mem.writeInt(u32, data[298..302], 1112, .little);
        data[1112] = 21;
        @memcpy(data[1114..1150], data[682..718]);
        dng.field(data, 1150, .little, 258, 3, 1, 14);
        dng.field(data, 1162, .little, 259, 3, 1, 7);
        @memcpy(data[1174..1186], data[718..730]);
        dng.field(data, 1186, .little, 273, 4, 1, @intCast(offset));
        @memcpy(data[1198..1210], data[730..742]);
        dng.field(data, 1210, .little, 278, 4, 1, mosaic.sensor_height);
        dng.field(data, 1222, .little, 279, 4, 1, @intCast(payload));
        @memcpy(data[1234..1366], data[742..874]);
        data[520] = 13;
        @memmove(data[582..678], data[570..666]);
        @memset(data[678..682], 0);
        dng.field(data, 570, .little, 34665, 4, 1, 1092);
        data[1092] = 1;
        dng.field(data, 1094, .little, 34855, 3, 1, 1600);
    } else {
        data[0..660].* = gr3.fixture();
        dng.field(data, 286, .little, 279, 4, 1, @intCast(payload));
        @memset(data[656..660], 0);
    }
    const jpeg = data[offset..];
    _ = try std.fmt.hexToBytes(jpeg, if (q3) "ffd8ffc3000e0e18c812a002001100011100ffc4002200" else "ffd8ffc3000e0e0fe00bf002001100011100ffc4002200");
    jpeg[23] = 1;
    jpeg[27] = 14;
    for (jpeg[39..54], 0..) |*code, i| code.* = @intCast(i);
    _ = try std.fmt.hexToBytes(jpeg[54..], if (q3) "ffda000a0200000100010000" else "ffe000040000ffda000a0200000100010000");
    @memcpy(jpeg[payload - 2 ..], "\xff\xd9");
    return data;
}

test "RAW split matches the original Q3 and GR III SDR exports after input release" {
    for ([_]bool{ false, true }) |q3| {
        var frame: ?*Prepared = null;
        defer sg_raw_release(frame);
        var w: usize = 0;
        var h: usize = 0;
        const p = if (q3) testProfile("LEICA Q3", "Adobe Standard v2") else testProfile("RICOH GR III", "Adobe Standard");
        var original: []Pixel = undefined;
        {
            const data = try syntheticRaw(q3);
            defer std.testing.allocator.free(data);
            try std.testing.expectEqual(0, sg_raw_prepare(data.ptr, data.len, &frame, &w, &h));
            original = try allocator.alloc(Pixel, w * h);
            errdefer allocator.free(original);
            const status = if (q3)
                sdr.sg_q3_sdr(data.ptr, data.len, &p, p.len, original.ptr, w, h, null, 0, null, 0, false, false, true)
            else
                sdr.sg_gr3_sdr(data.ptr, data.len, &p, p.len, original.ptr, w, h, null, 0, null, 0, false, false, false, false);
            try std.testing.expectEqual(0, status);
        }
        defer allocator.free(original);
        const f = frame.?;
        if (q3) {
            try std.testing.expect(f.raw.len > 0);
        } else {
            try std.testing.expect(w == gr3.width and h == gr3.height and f.pixels(f.colour).len == w * h);
            try std.testing.expect(f.model == .gr3 and !f.reverse and !f.reduced);
            try std.testing.expectEqual(@as(f64, 0), f.colour.floor);
            const code = @as(u16, @intFromFloat(@as(f32, 8192 - 64) * (65535.0 / (16314.0 - 64.0))));
            try std.testing.expectEqual(code, f.pixels(f.colour)[0][0]);
            try std.testing.expectEqual(code, f.pixels(f.colour)[w * h - 1][2]);
        }
        const split = try allocator.alloc(Pixel, w * h);
        defer allocator.free(split);
        try std.testing.expectEqual(0, sg_raw_look(f, &p, p.len, split.ptr, w, h, w * h * 8, w * 8, null, 0, null, 0, &.{ .exposure_ev = if (q3) 1 else 0 }));
        try std.testing.expectEqualSlices(Pixel, original, split);
    }
}

test "RAW reduction shares fractional footprints and preserves full-size calibration" {
    var pixels: [15]Camera = undefined;
    for (&pixels, 0..) |*pixel, i| {
        const x: u16 = @intCast(3 * (i % 3));
        const y: u16 = @intCast(5 * (i / 3));
        pixel.* = .{ x, y, x + y };
    }
    const src = Prepared{
        .model = .gr3,
        .reverse = true,
        .colour = .{ .storage = &pixels, .floor = 0.001 },
        .width = 3,
        .height = 5,
        .neutral = .{ 0.5, 1, 0.75 },
        .baseline = 0,
    };
    var out: ?*Prepared = null;
    defer sg_raw_release(out);
    try std.testing.expectEqual(2, sg_raw_reduce(&src, 0, 1, &out));
    try std.testing.expectEqual(2, sg_raw_reduce(&src, 4, 1, &out));
    try std.testing.expectEqual(2, sg_raw_reduce(&src, 2, 2, &out));
    try std.testing.expectEqual(2, sg_raw_reduce(&src, 1, 4, &out));
    try std.testing.expectEqual(0, sg_raw_reduce(&src, 2, 3, &out));
    @memset(&pixels, @splat(0));
    try std.testing.expectEqualSlices(Camera, &.{ .{ 1, 2, 3 }, .{ 5, 2, 7 }, .{ 1, 10, 11 }, .{ 5, 10, 15 }, .{ 1, 18, 19 }, .{ 5, 18, 23 } }, out.?.pixels(out.?.colour));
    try std.testing.expectEqual(src.colour.floor, out.?.colour.floor);
    try std.testing.expectEqual(src.neutral, out.?.neutral);
    try std.testing.expect(out.?.reduced and out.?.reverse);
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
        .colour = .{ .storage = &pixels },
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
    try std.testing.expectEqual(2, sg_raw_look(&frame, &gr, gr.len, &out, 1, 4, 32, 8, &table, table.len, points, points.len, &.{}));
    try std.testing.expectEqual(8, sg_raw_look(&frame, &gr, gr.len, &out, 2, 2, 32, 16, &table, table.len, points, points.len, &.{ .exposure_ev = 5.01 }));
    try std.testing.expectEqual(4, sg_raw_look(&frame, &q, q.len, &out, 2, 2, 32, 16, &table, table.len, points, points.len, &.{}));
    try std.testing.expectEqual(8, sg_raw_look(&frame, &gr, gr.len, &out, 2, 2, 32, 16, "", 0, points, points.len, &.{}));
    try std.testing.expectEqual(@as(Pixel, @splat(1)), out[0]);
    try std.testing.expectEqual(0, sg_raw_look(&frame, &gr, gr.len, &out, 2, 2, 32, 16, &table, table.len, points, points.len, &.{}));
    try std.testing.expect(out[0][0] > out[1][0] and out[1][0] > out[2][0] and out[2][0] > out[3][0]);
    for (out) |pixel| try std.testing.expectEqual(65535, pixel[3]);
    frame.model = .q3;
    frame.reverse = false;
    frame.reduced = true;
    var reduced: [4]Pixel = undefined;
    try std.testing.expectEqual(0, sg_raw_look(&frame, &q, q.len, &reduced, 2, 2, 32, 16, &table, table.len, points, points.len, &.{}));
    std.mem.reverse(Pixel, &out);
    try std.testing.expectEqual(out, reduced);
    try std.testing.expectEqual(original, pixels);
}

test "RAW exposure spans five stops each way with continuous reset and optional Look" {
    var pixels = [_]Camera{ @splat(1800), @splat(32768), @splat(65535), @splat(0) };
    var frame = Prepared{
        .model = .gr3,
        .colour = .{ .storage = &pixels },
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
        var clipped: u16 = 0;
        for ([_]f64{ -5, -4, -3, -2, -1, -0.01, 0, 0.01, 0.5, 1, 2, 3, 4, 5 }) |ev| {
            try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &out, 2, 2, 32, 16, null, 0, null, 0, &.{ .exposure_ev = ev }));
            try std.testing.expect(out[0][0] > prior);
            if (ev == 0 or ev == 0.01) try std.testing.expect(out[0][0] - prior < 100);
            try std.testing.expect(out[2][0] >= clipped and out[3][0] == 0);
            clipped = out[2][0];
            prior = out[0][0];
        }
        try std.testing.expectEqual(65535, clipped);
    }
    const original = out;
    for ([_]Settings{ .{ .custom_white = true, .temperature = 0, .tint = 10 }, .{ .custom_white = true, .temperature = 5000, .tint = 151 }, .{ .exposure_ev = std.math.nan(f64) }, .{ .exposure_ev = -5.1 }, .{ .monochrome = true } }) |bad| {
        try std.testing.expectEqual(8, sg_raw_look(&frame, &p, p.len, &out, 2, 2, 32, 16, null, 0, null, 0, &bad));
    }
    try std.testing.expectEqual(original, out);
}

test "RAW As Shot starts either slider independently and rejects a broken matrix in both modes" {
    var pixels = [_]Camera{@splat(4096)};
    const frame = Prepared{ .model = .q3, .width = 1, .height = 1, .neutral = @splat(1), .baseline = 0, .colour = .{ .storage = &pixels } };
    var p = testProfile("LEICA Q3", "Adobe Standard v2");
    var shot: Settings = undefined;
    try std.testing.expectEqual(1, sg_raw_as_shot(&frame, &p, p.len, null));
    try std.testing.expectEqual(0, sg_raw_as_shot(&frame, &p, p.len, &shot));
    try std.testing.expect(!shot.custom_white and shot.temperature > 5400 and shot.temperature < 5500 and shot.tint < 0);
    var codes: [4]Pixel = undefined;
    for (&codes, 0..) |*code, i| {
        var edits = shot;
        edits.custom_white = i != 0;
        if (i == 2) edits.tint += 15;
        if (i == 3) edits.temperature += 500;
        try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, @ptrCast(code), 1, 1, 8, 8, null, 0, null, 0, &edits));
    }
    for (codes[0], codes[1]) |a, b| try std.testing.expect(@max(a, b) - @min(a, b) <= 3);
    try std.testing.expect(codes[2][0] > codes[2][1] and codes[2][2] > codes[2][1]);
    try std.testing.expect(codes[3][0] > codes[3][2]);
    p[112] = 0;
    try std.testing.expectEqual(4, sg_raw_as_shot(&frame, &p, p.len, &shot));
    for ([_]bool{ false, true }) |custom| {
        shot.custom_white = custom;
        try std.testing.expectEqual(4, sg_raw_look(&frame, &p, p.len, &codes, 1, 1, 8, 8, null, 0, null, 0, &shot));
    }
}

test "RAW Q3 Monochrome uses the ISO blend and requests only its native interpolation" {
    var pixels = [_]Camera{.{ 150, 300, 85 }};
    var frame = Prepared{ .model = .q3, .width = 1, .height = 1, .neutral = @splat(1), .baseline = 0, .colour = .{ .storage = &pixels } };
    const p = testProfile("LEICA Q3", "Adobe Standard v2");
    var table: TestTable = undefined;
    testLook(&table);
    const points = std.mem.asBytes(&[_]f32{ 0, 0, 1, 1 });
    var grey: [3]u16 = undefined;
    for ([_]u16{ 800, 2000, 3200 }, &grey) |iso, *value| {
        frame.iso = iso;
        var out: [1]Pixel = undefined;
        try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &out, 1, 1, 8, 8, &table, table.len, points, points.len, &.{ .monochrome = true }));
        value.* = out[0][0];
        try std.testing.expectEqual(Pixel{ value.*, value.*, value.*, 65535 }, out[0]);
    }
    try std.testing.expect(grey[0] > grey[1] and grey[1] > grey[2] and grey[2] > 0);
    // An invalid retained strip makes any unintended decode observable.
    frame.raw = "invalid";
    try std.testing.expect(try alternate(&frame, false, false) == null);
    try std.testing.expectError(error.InvalidDng, alternate(&frame, false, true));
    frame.iso = 100;
    try std.testing.expect(try alternate(&frame, false, true) == null);
    try std.testing.expectError(error.InvalidDng, alternate(&frame, true, false));
}

const TestTable = [24 + 36 * 16 * 16 * 12]u8;

fn testLook(table: *TestTable) void {
    @import("enhanced_profile.zig").fixture(table);
    // Desaturate in HSV independently of the composite point curve.
    for (0..36 * 16 * 16) |i| std.mem.writeInt(u32, table[24 + i * 12 ..][0..4], @bitCast(@as(f32, 0.625)), .little);
}

test "RAW dense exposure and white sweeps bound each channel for all three Looks" {
    var pixels = [_]Camera{
        @splat(0),        @splat(1),        @splat(100),      @splat(1800),         @splat(8192),         @splat(20000),        @splat(32768),         @splat(50000),        @splat(60000),         @splat(65535),
        .{ 65535, 0, 0 }, .{ 0, 65535, 0 }, .{ 0, 0, 65535 }, .{ 0, 65535, 65535 }, .{ 65535, 0, 65535 }, .{ 65535, 65535, 0 }, .{ 42517, 2189, 831 }, .{ 41, 2987, 32142 }, .{ 1512, 10960, 179 }, .{ 8527, 16349, 8163 },
    };
    const w = pixels.len;
    var out: [w]Pixel = undefined;
    const len = @sizeOf(@TypeOf(out));
    var prior: [w]Pixel = undefined;
    var table: TestTable = undefined;
    testLook(&table);
    const points = std.mem.asBytes(&[_]f32{ 0, 0, 0.5, 0.625, 1, 1 });
    for ([_]bool{ true, false }) |q3| {
        const p = if (q3) testProfile("LEICA Q3", "Adobe Standard v2") else testProfile("RICOH GR III", "Adobe Standard");
        var frame = Prepared{ .model = if (q3) .q3 else .gr3, .colour = .{ .storage = &pixels }, .width = w, .height = 1, .neutral = @splat(1), .baseline = if (q3) 0 else -1 };
        for ([_]bool{ false, true }) |reduced| {
            frame.reduced = reduced;
            for (0..3) |look| {
                for ([_]bool{ true, false }) |exposure| {
                    const linear = &sdr.tables().decode;
                    for (0..@as(usize, if (exposure) 201 else 401)) |step| {
                        const edits = Settings{
                            .exposure_ev = if (exposure) @as(f64, @floatFromInt(step)) / 20 - 5 else 0,
                            .custom_white = !exposure,
                            .temperature = if (exposure) 0 else @floatFromInt(2000 + 25 * step),
                            .monochrome = look == 2,
                        };
                        try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &out, w, 1, len, len, if (look == 0) null else &table, if (look == 0) 0 else table.len, if (look == 0) null else points, if (look == 0) 0 else points.len, &edits));
                        if (step != 0) {
                            for (out, prior) |a, b| {
                                for (0..3) |c| {
                                    if (exposure) {
                                        try std.testing.expect(a[c] >= b[c] and a[c] - b[c] <= 1024);
                                    } else {
                                        // A clipped channel coming out of black has
                                        // a steep ProPhoto encoding slope.
                                        try std.testing.expect(@abs(linear[a[c]] - linear[b[c]]) < 0.05);
                                    }
                                }
                            }
                        }
                        prior = out;
                    }
                }
            }
        }
    }
}

test "RAW boundary rejects nulls, mismatched Q3 calibration and short or overflowing rows before writing" {
    var slot: ?*Prepared = null;
    var w: usize = 1;
    var h: usize = 2;
    try std.testing.expectEqual(1, sg_raw_prepare(null, 1, &slot, &w, &h));
    try std.testing.expectEqual(1, sg_raw_prepare("", 0, null, &w, &h));
    try std.testing.expectEqual(1, sg_raw_prepare("", 0, &slot, null, &h));
    try std.testing.expectEqual(1, sg_raw_prepare("", 0, &slot, &w, null));
    try std.testing.expect(slot == null and w == 1 and h == 2);

    var pixels = [_]Camera{ @splat(0), @splat(2048), @splat(65535) };
    const frame = Prepared{ .model = .q3, .width = 1, .height = 3, .neutral = @splat(1), .baseline = 0, .iso = 200, .colour = .{ .storage = &pixels } };
    const p = testProfile("LEICA Q3", "Adobe Standard v2");
    const lower = testProfile("leica q3", "Adobe Standard v2");
    var out: [14]u16 = @splat(123);
    const dst: [*]Pixel = @ptrCast(&out);
    try std.testing.expectEqual(1, sg_raw_reduce(null, 1, 1, &slot));
    try std.testing.expectEqual(1, sg_raw_reduce(&frame, 1, 1, null));
    try std.testing.expectEqual(1, sg_raw_look(null, &p, p.len, dst, 1, 3, 28, 10, null, 0, null, 0, &.{}));
    try std.testing.expectEqual(1, sg_raw_look(&frame, null, p.len, dst, 1, 3, 28, 10, null, 0, null, 0, &.{}));
    try std.testing.expectEqual(1, sg_raw_look(&frame, &p, p.len, null, 1, 3, 28, 10, null, 0, null, 0, &.{}));
    try std.testing.expectEqual(1, sg_raw_look(&frame, &p, p.len, dst, 1, 3, 28, 10, null, 0, null, 0, null));
    try std.testing.expectEqual(4, sg_raw_look(&frame, &lower, lower.len, dst, 1, 3, 28, 10, null, 0, null, 0, &.{}));
    for ([_][2]usize{ .{ 23, 8 }, .{ 27, 10 }, .{ 28, 6 }, .{ 28, 9 }, .{ std.math.maxInt(usize), std.math.maxInt(usize) - 1 } }) |layout| {
        try std.testing.expectEqual(2, sg_raw_look(&frame, &p, p.len, dst, 1, 3, layout[0], layout[1], null, 0, null, 0, &.{}));
    }
    try std.testing.expectEqual(@as([14]u16, @splat(123)), out);
    try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, dst, 1, 3, 28, 10, null, 0, null, 0, &.{}));
    try std.testing.expect(out[0] == 0 and out[5] > 0 and out[5] < out[10] and out[13] == 65535);
    try std.testing.expect(out[4] == 123 and out[9] == 123);
}

test "RAW off-grid Look uses all four tetrahedron vertices in RGB order" {
    // R, B, G fractions 3/4, 1/2, 1/4 give each vertex weight 1/4.
    const r = preview.knot(79);
    const g = preview.knot(68);
    const b = preview.knot(59);
    const rr = preview.knot(80);
    const gg = preview.knot(69);
    const bb = preview.knot(60);
    var corners = [_]Camera{ .{ r, g, b }, .{ rr, g, b }, .{ rr, g, bb }, .{ rr, gg, bb } };
    var frame = Prepared{ .model = .gr3, .width = 4, .height = 1, .neutral = @splat(1), .baseline = -1, .colour = .{ .storage = &corners } };
    const p = testProfile("RICOH GR III", "Adobe Standard");
    var table: TestTable = undefined;
    testLook(&table);
    const points = std.mem.asBytes(&[_]f32{ 0, 0, 1, 1 });
    var direct: [4]Pixel = undefined;
    try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &direct, 4, 1, 32, 32, &table, table.len, points, points.len, &.{}));
    corners[0] = .{ r + 3 * (rr - r) / 4, g + (gg - g) / 4, b + (bb - b) / 2 };
    frame.width = 1;
    frame.reduced = true;
    var actual: [1]Pixel = undefined;
    try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &actual, 1, 1, 8, 8, &table, table.len, points, points.len, &.{}));
    for (0..4) |i| {
        var sum: u32 = 0;
        for (direct) |vertex| sum += vertex[i];
        try std.testing.expectEqual((sum + 2) / 4, actual[0][i]);
    }
    const colour = actual[0];
    try std.testing.expect(colour[0] > colour[2]);
    try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &actual, 1, 1, 8, 8, null, 0, null, 0, &.{}));
    try std.testing.expect(colour[2] > actual[0][2]);
}

test "RAW GR III white has no jump across the 1.5 shoulder threshold" {
    var white: [1]Camera = @splat(@splat(65535));
    const frame = Prepared{ .model = .gr3, .width = 1, .height = 1, .neutral = @splat(1), .baseline = -1, .colour = .{ .storage = &white } };
    const p = testProfile("RICOH GR III", "Adobe Standard");
    for ([_]f64{ 4106, 4107 }) |k| {
        var out: [1]Pixel = undefined;
        try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &out, 1, 1, 8, 8, null, 0, null, 0, &.{ .custom_white = true, .temperature = k }));
        try std.testing.expectEqual(@as(Pixel, @splat(65535)), out[0]);
    }
}
