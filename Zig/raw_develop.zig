//! Cache unbalanced linear camera codes for the supported interpolations
//! and photo metadata. Each render borrows the camera profile and decoded XMP.
const std = @import("std");
const zr = @import("zr_correct.zig");
const profile = @import("profile_render.zig");
const Profile = @import("dcp.zig").Profile;
const sdr = @import("sdr_profile.zig");
const dng = @import("dng_warp.zig");
const gr3 = @import("gr3_dng.zig");
const ricoh = @import("gr3_frame.zig");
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

const Model = union(enum) {
    q3,
    gr3,
    iphone: @import("raw_iphone.zig").Calibration,
    a7iv: enum { compressed, lossless },
    zr,
};
const Prepared = struct {
    model: Model,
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
    cube: ?*preview.Cube = null,

    // A landscape GR III crop occupies the prefix of the active allocation.
    fn pixels(self: *const Prepared, plane: Plane) []Camera {
        return plane.storage[0 .. self.width * self.height];
    }
};

// Keep one plane for Develop. A full-size export borrows its own
// alternative interpolation for the duration of that render only.
fn alternate(frame: *const Prepared, mono: bool, standard: bool) !?Plane {
    if (frame.model == .zr) {
        if (!standard or frame.raw.len == 0) return null;
        return .{ .storage = try zr.cameraFrame(allocator, try zr.parse(frame.raw), sdr.zrLosslessDirections(frame.iso, false)) };
    }
    const high_iso_standard = standard and frame.model == .q3 and bayer.isoStrength(frame.iso) > 0;
    if (frame.raw.len == 0 or !(mono or high_iso_standard)) return null;
    const data = frame.raw;
    const camera = if (frame.model == .gr3)
        try ricoh.cameraFrame(allocator, try gr3.parse(data), .edge_green)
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
    } else |_| if (@import("iphone_dng.zig").parse(data)) |input| {
        const phone = @import("iphone_frame.zig");
        const camera = phone.cameraFrame(allocator, &input) catch return 5;
        const calibration = @import("raw_iphone.zig").Calibration.init(data, &input, camera) catch {
            allocator.free(camera);
            return 5;
        };
        frame.* = .{
            .model = .{ .iphone = calibration },
            .width = phone.width,
            .height = phone.height,
            .neutral = @splat(1),
            .baseline = input.baseline,
            .colour = .{ .storage = camera },
        };
        return 0;
    } else |_| if (@import("arw2_input.zig").parse(data)) |input| {
        if (!input.supportsProfile()) return 1;
        const sony = @import("sony_frame.zig");
        frame.* = .{
            .model = .{ .a7iv = if (input.layout == .lossless) .lossless else .compressed },
            .width = sony.width,
            .height = sony.height,
            .neutral = input.neutral,
            .baseline = sdr.sony_baseline,
            .iso = input.iso,
        };
        frame.colour.storage = sony.corrected(allocator, &input, .directional, null, null) catch return 5;
        return 0;
    } else |_| if (zr.parse(data)) |input| {
        if (!zr.sg_zr_profile_supported(data.ptr, data.len)) return 1;
        const crop = @import("zr_frame.zig").crop;
        const iso = dng.importIso(input.root) catch return 1;
        frame.* = .{
            .model = .zr,
            .width = crop[2],
            .height = crop[3],
            .neutral = input.neutral,
            .baseline = sdr.zr_baseline,
            .iso = iso,
        };
        const directions = sdr.zrLosslessDirections(iso, true);
        frame.colour.storage = zr.cameraFrame(allocator, input, directions) catch return 5;
        if (directions == sdr.zrLosslessDirections(iso, false)) return 0;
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
    frame.model = .q3;
    frame.colour = .{};
    frame.raw = &.{};
    frame.cube = null;
    const status = decode(bytes.?[0..len], frame);
    if (status != 0) {
        sg_raw_release(frame);
        return status;
    }
    // Lossless ZR uses sensor black. Linear DNG black needs its module profile.
    if (frame.model != .iphone and frame.model != .zr) {
        frame.colour.floor = sdr.estimateBlack(allocator, frame.pixels(frame.colour), frame.width, frame.neutral) catch {
            sg_raw_release(frame);
            return 6;
        };
    }
    w.?.* = frame.width;
    h.?.* = frame.height;
    out.?.* = frame;
    return 0;
}

pub export fn sg_raw_release(frame: ?*Prepared) void {
    const f = frame orelse return;
    if (f.model == .iphone) f.model.iphone.deinit();
    if (f.cube) |cube| allocator.destroy(cube);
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
                        const pos = sy * src.width + sx;
                        const pixel = src.colour.storage[pos];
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
    if (src.model == .iphone) dst.model.iphone = src.model.iphone.reduced() catch {
        allocator.free(dst.colour.storage);
        allocator.destroy(dst);
        return 5;
    };
    dst.cube = preview.Cube.create() catch {
        dst.cube = null;
        sg_raw_release(dst);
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

fn readProfile(frame: *const Prepared, data: []const u8) !Profile {
    const p = try @import("dcp.zig").parse(data);
    const supported = switch (frame.model) {
        .q3 => sdr.q3ProfileV2(p),
        .a7iv => std.ascii.eqlIgnoreCase(p.model, "Sony ILCE-7M4") and sdr.supportsLook(p.name),
        .zr => std.ascii.eqlIgnoreCase(p.model, "Nikon ZR") and sdr.supportsLook(p.name),
        .iphone => |phone| std.mem.eql(u8, p.model, phone.model) and std.mem.eql(u8, p.name, "Adobe Standard"),
        .gr3 => std.ascii.eqlIgnoreCase(p.model, "RICOH GR III") and std.mem.eql(u8, p.name, "Adobe Standard"),
    };
    const base = frame.baseline + p.exposure_offset;
    if (!supported or p.curve != null or p.disable_black or !std.math.isFinite(base) or @abs(base) > 32 or (base < 0 and frame.model != .gr3 and frame.model != .iphone)) return error.UnsupportedProfile;
    return p;
}

fn asShot(frame: *const Prepared, p: ?Profile) ![2]f64 {
    if (frame.model == .iphone) return frame.model.iphone.asShot();
    return wb.asShot(p.?, frame.neutral);
}

pub export fn sg_raw_as_shot(source: ?*const Prepared, dcp: ?[*]const u8, len: usize, out: ?*Settings) c_int {
    const frame = source orelse return 1;
    if (out == null) return 1;
    const embedded = frame.model == .iphone and dcp == null and len == 0;
    if (dcp == null and !embedded) return 1;
    const p = if (embedded) null else readProfile(frame, dcp.?[0..len]) catch return 4;
    if (frame.model == .iphone) {
        const phone = frame.model.iphone;
        if (embedded and phone.embedded == null) return 3;
        if (p) |camera| _ = phone.captureWhite(camera) catch return 4;
    }
    const k, const tint = asShot(frame, p) catch return 4;
    const position = wb.sliderPosition(k, tint);
    out.?.* = .{ .temperature = position[0], .tint = position[1] };
    return 0;
}

fn render(frame: *const Prepared, job: sdr.Render) c_int {
    if (frame.reduced) {
        preview.render(&job, frame.cube) catch return 7;
        return 0;
    }
    const status = sdr.finishProfile(job);
    if (job.treatment != .monochrome or status != 0) return status;
    switch (frame.model) {
        .gr3 => return sdr.finishGr3Mono(job.rgba, job.width, frame.iso, false),
        .zr => return sdr.finishZrMono(job.rgba, job.width, frame.iso),
        .a7iv => |layout| return sdr.finishSonyMono(job.rgba, job.width, layout == .lossless, false),
        .iphone => @import("mono_projection.zig").finish(allocator, job.rgba, job.width, .iphone) catch return 7,
        .q3 => if (frame.iso >= 100 and frame.iso <= 500) {
            @import("mono_contrast.zig").finish(allocator, job.rgba, job.width, .q3) catch return 7;
        },
    }
    return 0;
}

pub export fn sg_raw_look(source: ?*const Prepared, dcp: ?[*]const u8, dcp_len: usize, rgba: ?[*]Pixel, w: usize, h: usize, rgba_len: usize, row_bytes: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, options: ?*const Settings) c_int {
    const frame = source orelse return 1;
    const embedded = frame.model == .iphone and dcp == null and dcp_len == 0;
    if ((!embedded and dcp == null) or rgba == null or options == null) return 1;
    if (w != frame.width or h != frame.height or w == 0 or h == 0) return 2;
    const packed_bytes = w * @sizeOf(Pixel);
    if (row_bytes < packed_bytes or row_bytes % @alignOf(Pixel) != 0 or
        rgba_len < packed_bytes or h - 1 > (rgba_len - packed_bytes) / row_bytes) return 2;
    const edits = options.?.*;
    if (!(@abs(edits.exposure_ev) <= 5)) return 8;
    const p = if (embedded) null else readProfile(frame, dcp.?[0..dcp_len]) catch return 4;
    if (edits.custom_white and !(edits.temperature >= 2000 and edits.temperature <= 50000 and @abs(edits.tint) <= 150)) return 8;
    const temp = if (row_bytes == packed_bytes) null else allocator.alloc(Pixel, w * h) catch return 5;
    defer if (temp) |buf| allocator.free(buf);
    const output = temp orelse rgba.?[0 .. w * h];
    const status = if (embedded) blk: {
        if (edits.monochrome or table_len != 0 or points_len != 0) return 8;
        break :blk frame.model.iphone.import(frame.pixels(frame.colour), output, w, frame.baseline, edits);
    } else blk: {
        const selected = sdr.readLook(table, table_len, points, points_len, edits.monochrome) catch return 8;
        break :blk develop(frame, output, p.?, selected, edits);
    };
    if (status != 0) return status;
    if (frame.reverse) std.mem.reverse(Pixel, output);
    if (temp) |buf| {
        const bytes: [*]u8 = @ptrCast(rgba.?);
        for (0..h) |row| @memcpy(bytes[row * row_bytes ..][0..packed_bytes], std.mem.sliceAsBytes(buf[row * w ..][0..w]));
    }
    return 0;
}

fn develop(frame: *const Prepared, output: []Pixel, p: Profile, selected: ?@import("enhanced_profile.zig").Look, edits: Settings) c_int {
    var treatment = selected;
    defer if (selected) |l| l.deinit();
    const phone = frame.model == .iphone;
    const ricoh_mono = frame.model == .gr3 and edits.monochrome;
    const base = (if (phone and !edits.monochrome) wb.iphoneBaseline(frame.baseline) else frame.baseline) + p.exposure_offset;
    const shot = if (phone) frame.model.iphone.captureWhite(p) catch return 4 else [1]f64{0} ++ frame.neutral;
    const capture = shot[1..4].*;
    var transform = Transform.init(p, p.model, if (edits.custom_white) edits.temperature else shot[0], capture) catch return 4;
    if (edits.custom_white) {
        const pair, const mix = wb.slider(asShot(frame, p) catch return 4, .{ edits.temperature, edits.tint });
        const analog: [3]f64 = if (phone) frame.model.iphone.analog else @splat(1);
        const target = wb.custom(p, pair[0], pair[1], analog) catch |err| switch (err) {
            error.InvalidTemperature, error.InvalidNeutral => return 8,
            else => return 4,
        };
        // The camera neutral divides the samples. Interpolate its reciprocal.
        for (&transform.neutral, target) |*v, to| v.* = if (mix == 1) to else 1 / ((1 - mix) / v.* + mix / to);
    }
    if (treatment) |*l| {
        if (!edits.monochrome) switch (frame.model) {
            .iphone => l.mode = .iphone,
            .zr => l.mode = sdr.zrLookMode(frame.iso, false),
            else => {},
        };
    }
    const extra = alternate(frame, edits.monochrome, selected == null) catch return 5;
    defer if (extra) |plane| allocator.free(plane.storage);
    const plane = extra orelse frame.colour;
    // Only scene gain moves with exposure. Calibrate the shoulder and
    // sensor recovery from the capture, independently of slider white.
    const ramp = @exp2(base + edits.exposure_ev);
    const patch = Shoulder.atPeak(@exp2(base) / @min(capture[0], capture[1], capture[2]));
    var storage: @import("dcp_map.zig").PhoneLook = undefined;
    const floor = if (phone) sdr.siteBlack(allocator, frame.model.iphone.sites, capture) catch return 6 else plane.floor;
    const job = sdr.Render{
        .sensor = switch (frame.model) {
            .q3 => .{ .q3 = patch },
            // Keep the reset projection and its finishing fixed as gain moves.
            .gr3 => if (ricoh_mono) .{ .gr3 = .standard } else .{ .gr3_shoulder = patch },
            .zr => .{ .zr = patch },
            .a7iv => .{ .a7iv = patch },
            .iphone => .{ .iphone = if (edits.monochrome) null else profile.Phone.init(capture, @exp2(base), p.look, treatment, &storage) },
        },
        .hue_projection = edits.monochrome and (phone or (frame.model == .a7iv and frame.model.a7iv == .lossless)),
        .gr3_mono_pass = ricoh_mono and frame.iso == 100,
        .gr3_hue = if (ricoh_mono) @import("gr3_mono.zig").projection(frame.iso, frame.black, frame.white, false) else null,
        .gr3_whites = if (ricoh_mono) sdr.gr3Whites(frame.iso, frame.black, frame.white, capture, @exp2(base)) catch return 4 else null,
        .treatment = if (edits.monochrome) .monochrome else .prophoto,
        .mono_noise = if (frame.model == .q3) bayer.isoStrength(frame.iso) else 0,
        .camera = frame.pixels(plane),
        .rgba = output,
        .width = frame.width,
        .transform = transform,
        .recovery_neutral = capture,
        .ramp = ramp,
        .black = @min(1.0 / 256.0, ramp * floor),
        .look = treatment,
        .response = &sdr.tables().response,
    };
    return render(frame, job);
}

test "RAW patterned captures match the original upright SDR exports after input release" {
    const fixtures = @import("raw_fixtures.zig");
    const Body = enum { gr3, q3, sony, zr, iphone };
    for ([_]Body{ .gr3, .q3, .sony, .zr, .iphone }) |body| {
        var frame: ?*Prepared = null;
        defer sg_raw_release(frame);
        var w: usize = 0;
        var h: usize = 0;
        var p = switch (body) {
            .q3 => testProfile("LEICA Q3", "Adobe Standard v2"),
            .gr3 => testProfile("RICOH GR III", "Adobe Standard"),
            .sony => testProfile("Sony ILCE-7M4", "Adobe Standard"),
            .zr => testProfile("Nikon ZR", "Adobe Standard"),
            .iphone => testProfile(wb.iphone_models[0], "Adobe Standard"),
        };
        if (body == .sony or body == .zr) p[256] = 0;
        var original: []Pixel = undefined;
        {
            const data = try switch (body) {
                .gr3, .q3 => fixtures.mosaicDng(body == .q3),
                .sony => fixtures.arw(),
                .zr => fixtures.nef(),
                .iphone => fixtures.linearDng(),
            };
            defer std.testing.allocator.free(data);
            try std.testing.expectEqual(0, sg_raw_prepare(data.ptr, data.len, &frame, &w, &h));
            original = try allocator.alloc(Pixel, w * h);
            errdefer allocator.free(original);
            const status = switch (body) {
                .q3 => sdr.sg_q3_sdr(data.ptr, data.len, &p, p.len, original.ptr, w, h, null, 0, null, 0, false, false, false),
                .gr3 => sdr.sg_gr3_sdr(data.ptr, data.len, &p, p.len, original.ptr, w, h, null, 0, null, 0, false, false, false, false),
                .sony => sdr.sg_a7iv_sdr(data.ptr, data.len, &p, p.len, original.ptr, w, h, null, 0, null, 0, false, false, null, 0, false, false),
                .zr => sdr.sg_zr_sdr(data.ptr, data.len, &p, p.len, original.ptr, w, h, null, 0, null, 0, false, false, false),
                .iphone => sdr.sg_iphone_sdr(data.ptr, data.len, &p, p.len, original.ptr, w, h, null, 0, null, 0, false, false, false, false),
            };
            try std.testing.expectEqual(0, status);
        }
        defer allocator.free(original);
        const split = try allocator.alloc(Pixel, w * h);
        defer allocator.free(split);
        try std.testing.expectEqual(0, sg_raw_look(frame, &p, p.len, split.ptr, w, h, w * h * 8, w * 8, null, 0, null, 0, &.{}));
        try std.testing.expectEqualSlices(Pixel, original, split);
        // A flat or symmetric fixture would conceal a reversed crop.
        for (original, 0..) |rgb, i| {
            if (rgb[0] != rgb[2] and !std.meta.eql(rgb, original[original.len - 1 - i])) break;
        } else return error.MissingPattern;
    }
}

test "RAW reduction shares fractional footprints and preserves full-size calibration" {
    var pixels: [15]Camera = undefined;
    for (&pixels, 0..) |*pixel, i| {
        const x: u16 = @intCast(3 * (i % 3));
        const y: u16 = @intCast(5 * (i / 3));
        pixel.* = .{ x, y, x + y };
    }
    var src = testFrame(.gr3, &pixels, 3);
    src.reverse = true;
    src.neutral = .{ 0.5, 1, 0.75 };
    src.colour.floor = 0.001;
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

fn testFrame(model: Model, storage: []Camera, width: usize) Prepared {
    return .{ .model = model, .width = width, .height = storage.len / width, .neutral = @splat(1), .baseline = 0, .colour = .{ .storage = storage } };
}

fn testProfile(model: []const u8, name: []const u8) [264]u8 {
    var bytes: [264]u8 = @splat(0);
    @memcpy(bytes[0..10], "IIRC\x08\x00\x00\x00\x09\x00");
    dng.field(&bytes, 10, .little, 50708, 2, @intCast(model.len + 1), 124);
    dng.field(&bytes, 22, .little, 50721, 10, 9, 184);
    dng.field(&bytes, 34, .little, 50722, 10, 9, 184);
    dng.field(&bytes, 46, .little, 50778, 3, 1, 17);
    dng.field(&bytes, 58, .little, 50779, 3, 1, 21);
    dng.field(&bytes, 70, .little, 50936, 2, @intCast(name.len + 1), 160);
    dng.field(&bytes, 82, .little, 50964, 10, 9, 184);
    dng.field(&bytes, 94, .little, 50965, 10, 9, 184);
    dng.field(&bytes, 106, .little, 51109, 10, 1, 256);
    @memcpy(bytes[124..][0..model.len], model);
    @memcpy(bytes[160..][0..name.len], name);
    for (0..10) |i| {
        bytes[184 + 8 * i] = @intFromBool(i % 4 == 0 or i == 9);
        bytes[188 + 8 * i] = 1;
    }
    return bytes;
}

test "RAW render validates the profile and EV, preserves camera samples and reverses a GR III portrait" {
    const original = [_]Camera{ @splat(0), @splat(preview.knot(48)), @splat(preview.knot(80)), @splat(65535) };
    var pixels = original;
    var frame = testFrame(.gr3, &pixels, 2);
    frame.reverse = true;
    const gr = testProfile("RICOH GR III", "Adobe Standard");
    const q = testProfile("LEICA Q3", "Adobe Standard v2");
    var table: TestTable = undefined;
    @import("enhanced_profile.zig").fixture(&table);
    const points = std.mem.asBytes(&[_]f32{ 0, 0, 1, 1 });
    var out: [4]Pixel = @splat(@splat(1));
    try std.testing.expectEqual(2, sg_raw_look(&frame, &gr, gr.len, &out, 1, 4, 32, 8, &table, table.len, points, points.len, &.{}));
    for ([_]Settings{ .{ .custom_white = true, .temperature = 1900, .tint = 10 }, .{ .custom_white = true, .temperature = 5000, .tint = 151 }, .{ .exposure_ev = std.math.nan(f64) }, .{ .exposure_ev = -5.1 }, .{ .exposure_ev = 5.01 }, .{ .monochrome = true } }) |bad| {
        try std.testing.expectEqual(8, sg_raw_look(&frame, &gr, gr.len, &out, 2, 2, 32, 16, null, 0, null, 0, &bad));
    }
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

test "RAW As Shot starts either slider independently and rejects a broken matrix in both modes" {
    var pixels = [_]Camera{@splat(4096)};
    const frame = testFrame(.q3, &pixels, 1);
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
    p[184] = 0;
    try std.testing.expectEqual(4, sg_raw_as_shot(&frame, &p, p.len, &shot));
    for ([_]bool{ false, true }) |custom| {
        shot.custom_white = custom;
        try std.testing.expectEqual(4, sg_raw_look(&frame, &p, p.len, &codes, 1, 1, 8, 8, null, 0, null, 0, &shot));
    }
}

test "RAW Q3 Monochrome uses the ISO blend and requests only its native interpolation" {
    var pixels = [_]Camera{.{ 150, 300, 85 }};
    var frame = testFrame(.q3, &pixels, 1);
    const p = testProfile("LEICA Q3", "Adobe Standard v2");
    var table: TestTable = undefined;
    testTable(&table);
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

fn testTable(table: *TestTable) void {
    @import("enhanced_profile.zig").fixture(table);
    // Desaturate in HSV independently of the composite point curve.
    for (0..36 * 16 * 16) |i| std.mem.writeInt(u32, table[24 + i * 12 ..][0..4], @bitCast(@as(f32, 0.625)), .little);
}

test "RAW dense exposure and white sweeps preserve lightness and neutral ramps across profiles" {
    var pixels = [_]Camera{
        @splat(0),        @splat(1),        @splat(100),      @splat(1800),         @splat(8192),         @splat(20000),        @splat(32768),         @splat(50000),        @splat(60000),         @splat(65535),
        .{ 65535, 0, 0 }, .{ 0, 65535, 0 }, .{ 0, 0, 65535 }, .{ 0, 65535, 65535 }, .{ 65535, 0, 65535 }, .{ 65535, 65535, 0 }, .{ 42517, 2189, 831 }, .{ 41, 2987, 32142 }, .{ 1512, 10960, 179 }, .{ 8527, 16349, 8163 },
    };
    var out: [pixels.len]Pixel = undefined;
    var prior: @TypeOf(out) = undefined;
    const len = @sizeOf(@TypeOf(out));
    var table: TestTable = undefined;
    testTable(&table);
    const points = std.mem.asBytes(&[_]f32{ 0, 0, 0.5, 0.625, 1, 1 });
    const identity = [9]f64{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    const sites: [16]Camera = @splat(@splat(0));
    const embedded = try @import("iphone_profile.zig").testProfile(false);
    defer embedded.deinit(std.testing.allocator);
    const phone: Model = .{ .iphone = .{
        .model = wb.iphone_models[0],
        .analog = @splat(1),
        .first = identity,
        .second = identity,
        .sites = &sites,
        .embedded = embedded,
    } };
    const Treatment = enum { standard, colour, monochrome, embedded };
    const cube = try preview.Cube.create();
    defer allocator.destroy(cube);
    const profiles = [_]Treatment{ .standard, .colour, .monochrome, .embedded };
    for ([_]Model{ .q3, .gr3, .{ .a7iv = .compressed }, .{ .a7iv = .lossless }, .zr, phone }) |model| {
        const name: []const u8 = switch (model) {
            .q3 => "LEICA Q3",
            .gr3 => "RICOH GR III",
            .a7iv => "Sony ILCE-7M4",
            .zr => "Nikon ZR",
            .iphone => |calibration| calibration.model,
        };
        const p = testProfile(name, if (model == .q3) "Adobe Standard v2" else "Adobe Standard");
        var frame = testFrame(model, &pixels, pixels.len);
        frame.cube = cube;
        frame.baseline = switch (model) {
            .gr3 => -1,
            .a7iv => sdr.sony_baseline,
            .zr => sdr.zr_baseline,
            else => 0,
        };
        for ([_]bool{ false, true }) |reduced| {
            frame.reduced = reduced;
            const available: []const Treatment = if (model == .iphone) &profiles else profiles[0..3];
            for (available) |treatment| for ([_]bool{ true, false }) |exposure| {
                // Native Monochrome detail on Sony and ProRAW needs a
                // neighbourhood. Its uniform patch projection runs in preview.
                if (!reduced and treatment == .monochrome and (model == .a7iv or model == .iphone)) continue;
                const enhanced = treatment == .colour or treatment == .monochrome;
                const linear = &sdr.tables().decode;
                // The embedded Bradford transform is steep near 2000 K.
                const kelvin_step: usize = if (treatment == .embedded) 10 else 25;
                const count: usize = if (exposure) 201 else 10000 / kelvin_step + 1;
                for (0..count) |step| {
                    const edits = Settings{
                        .exposure_ev = if (exposure) @as(f64, @floatFromInt(step)) / 20 - 5 else 0,
                        .custom_white = !exposure,
                        .temperature = if (exposure) 0 else @floatFromInt(2000 + kelvin_step * step),
                        .monochrome = treatment == .monochrome,
                    };
                    const status = if (treatment == .embedded)
                        sg_raw_look(&frame, null, 0, &out, pixels.len, 1, len, len, null, 0, null, 0, &edits)
                    else
                        sg_raw_look(&frame, &p, p.len, &out, pixels.len, 1, len, len, if (enhanced) &table else null, if (enhanced) table.len else 0, if (enhanced) points else null, if (enhanced) points.len else 0, &edits);
                    try std.testing.expectEqual(0, status);
                    if (exposure and !enhanced) {
                        try std.testing.expectEqual(0, out[0][0]);
                        if (step > 0 and treatment != .embedded) try std.testing.expect(out[3][0] > prior[3][0]);
                        if (step == 200) try std.testing.expectEqual(@as(Pixel, @splat(65535)), out[9]);
                    }
                    if (step != 0) for (out, prior, pixels) |a, b, sample| {
                        const current = sdr.decodePixel(linear, a[0..3].*);
                        const last = sdr.decodePixel(linear, b[0..3].*);
                        if (exposure) {
                            const lab = @import("import_scene.zig").toLab;
                            try std.testing.expect(lab(current)[0] + 0.1 >= lab(last)[0]);
                            if (sample[0] == sample[1] and sample[1] == sample[2])
                                for (0..3) |c| try std.testing.expect(a[c] >= b[c]);
                        } else for (current, last) |x, y| try std.testing.expect(@abs(x - y) < 0.05);
                    };
                    prior = out;
                }
            };
        }
    }
}

test "RAW boundary rejects nulls, mismatched Q3 calibration and short or overflowing rows before writing" {
    var slot: ?*Prepared = null;
    var w: usize = 1;
    var h: usize = 2;
    const data = gr3.fixture();
    try std.testing.expectEqual(1, sg_raw_prepare("", 0, &slot, &w, &h));
    try std.testing.expectEqual(5, sg_raw_prepare(&data, data.len, &slot, &w, &h));
    try std.testing.expectEqual(1, sg_raw_prepare(null, 1, &slot, &w, &h));
    try std.testing.expectEqual(1, sg_raw_prepare("", 0, null, &w, &h));
    try std.testing.expectEqual(1, sg_raw_prepare("", 0, &slot, null, &h));
    try std.testing.expectEqual(1, sg_raw_prepare("", 0, &slot, &w, null));
    try std.testing.expect(slot == null and w == 1 and h == 2);

    var pixels = [_]Camera{ @splat(0), @splat(2048), @splat(65535) };
    var frame = testFrame(.q3, &pixels, 1);
    frame.iso = 200;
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

test "RAW off-grid profile uses all four tetrahedron vertices in RGB order" {
    // R, B, G fractions 3/4, 1/2, 1/4 give each vertex weight 1/4.
    const r = preview.knot(79);
    const g = preview.knot(68);
    const b = preview.knot(59);
    const rr = preview.knot(80);
    const gg = preview.knot(69);
    const bb = preview.knot(60);
    var corners = [_]Camera{ .{ r, g, b }, .{ rr, g, b }, .{ rr, g, bb }, .{ rr, gg, bb } };
    var frame = testFrame(.gr3, &corners, 4);
    frame.baseline = -1;
    const p = testProfile("RICOH GR III", "Adobe Standard");
    var table: TestTable = undefined;
    testTable(&table);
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
    var frame = testFrame(.gr3, &white, 1);
    frame.baseline = -1;
    const p = testProfile("RICOH GR III", "Adobe Standard");
    var codes: [2]Pixel = undefined;
    for ([_]f64{ 4106, 4107 }, &codes) |k, *code| {
        try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, @ptrCast(code), 1, 1, 8, 8, null, 0, null, 0, &.{ .custom_white = true, .temperature = k }));
    }
    for (codes[0], codes[1]) |a, b| {
        try std.testing.expect(a > 63000 and @max(a, b) - @min(a, b) <= 4);
    }
}

test "RAW ProRAW reduces sensor light before the embedded curve and owns its calibration" {
    var camera = [_]Camera{ @splat(0), @splat(65535), @splat(0), @splat(65535) };
    const embedded = try @import("iphone_profile.zig").testProfile(true);
    defer embedded.deinit(std.testing.allocator);
    var sites = [_]Camera{ @splat(123), @splat(456) };
    const identity = [9]f64{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    const full = Prepared{
        .model = .{ .iphone = .{
            .model = @import("dcp_neutral.zig").iphone_models[0],
            .analog = @splat(1),
            .first = identity,
            .second = identity,
            .sites = &sites,
            .embedded = embedded,
        } },
        .width = 2,
        .height = 2,
        .neutral = @splat(1),
        .baseline = 1,
        .colour = .{ .storage = &camera },
    };
    var reduced: ?*Prepared = null;
    try std.testing.expectEqual(0, sg_raw_reduce(&full, 1, 1, &reduced));
    defer sg_raw_release(reduced);
    var native: [4]Pixel = undefined;
    try std.testing.expectEqual(0, sg_raw_look(&full, null, 0, &native, 2, 2, 32, 16, null, 0, null, 0, &.{ .exposure_ev = -5 }));
    const scene = @import("import_scene.zig");
    try std.testing.expectEqual(scene.proPhoto(embedded.curve.eval((1.0 / 16.0 - 0.005) / 0.995)), native[1][0]);
    try std.testing.expectEqual(0, native[0][0]);
    camera[1] = .{ 65535, 32768, 4096 };
    try std.testing.expectEqual(0, sg_raw_look(&full, null, 0, &native, 2, 2, 32, 16, null, 0, null, 0, &.{ .exposure_ev = -5 }));
    try std.testing.expect(native[1][0] < 20000 and native[1][0] > native[1][1]);
    @memset(@constCast(embedded.grid), 0);
    @memset(&camera, @splat(0));
    @memset(&sites, @splat(0));
    const f = reduced.?;
    try std.testing.expectEqual(@as(Camera, @splat(32768)), f.colour.storage[0]);
    try std.testing.expectEqual(@as(Camera, @splat(123)), f.model.iphone.sites[0]);
    var out: [1]Pixel = undefined;
    var last: u16 = 0;
    for ([_]f64{ -5, -1.01, -1, -0.99, 5 }) |ev| {
        try std.testing.expectEqual(0, sg_raw_look(f, null, 0, &out, 1, 1, 8, 8, null, 0, null, 0, &.{ .exposure_ev = ev }));
        try std.testing.expect(out[0][0] > last and out[0][3] == 65535);
        last = out[0][0];
        if (ev == -5) try std.testing.expectEqual(scene.proPhoto(embedded.curve.eval((32768.0 / 65535.0 / 16.0 - 0.005) / 0.995)), last);
    }
    var shot: Settings = undefined;
    try std.testing.expectEqual(0, sg_raw_as_shot(f, null, 0, &shot));
    try std.testing.expect(!shot.custom_white and shot.temperature > 5400 and shot.temperature < 5500);
    shot.exposure_ev = -1;
    shot.tint += 15;
    try std.testing.expectEqual(0, sg_raw_look(f, null, 0, &out, 1, 1, 8, 8, null, 0, null, 0, &shot));
    try std.testing.expectEqual(out[0][0], out[0][1]);
    shot.custom_white = true;
    try std.testing.expectEqual(0, sg_raw_look(f, null, 0, &out, 1, 1, 8, 8, null, 0, null, 0, &shot));
    try std.testing.expect(out[0][0] > out[0][1] and out[0][2] > out[0][1]);
    shot.temperature = 0;
    try std.testing.expectEqual(8, sg_raw_look(f, null, 0, &out, 1, 1, 8, 8, null, 0, null, 0, &shot));
    try std.testing.expectEqual(8, sg_raw_look(f, null, 0, &out, 1, 1, 8, 8, null, 0, null, 0, &.{ .monochrome = true }));
    try std.testing.expectEqual(8, sg_raw_look(f, null, 0, &out, 1, 1, 8, 8, "x", 1, null, 0, &.{}));
    try std.testing.expectEqual(1, sg_raw_look(f, null, 1, &out, 1, 1, 8, 8, null, 0, null, 0, &.{}));
}

test "RAW sampled black matches the original two-dimensional grid for different whites" {
    var pixels: [93 * 79]Camera = undefined;
    for (&pixels, 0..) |*pixel, i| {
        for (pixel, 0..) |*channel, c| channel.* = @truncate((3 * i + c) * 7919 + 2345);
    }
    const sites = try sdr.blackSites(std.testing.allocator, &pixels, 93);
    defer std.testing.allocator.free(sites);
    for ([_][3]f64{ .{ 1, 1, 1 }, .{ 1.1, 1, 0.84 } }) |white| {
        try std.testing.expectEqual(try sdr.estimateBlack(std.testing.allocator, &pixels, 93, white), try sdr.siteBlack(std.testing.allocator, sites, white));
    }
}

test "RAW Sony uses the base shoulder at every EV for both layouts" {
    var pixels: [4]Camera = @splat(.{ 22000, 29000, 18000 });
    const p = testProfile("Sony ILCE-7M4", "Adobe Standard");
    var frame = Prepared{
        .model = .{ .a7iv = .lossless },
        .width = 2,
        .height = 2,
        .neutral = .{ 0.75, 1, 0.9 },
        .baseline = sdr.sony_baseline,
        .colour = .{ .storage = &pixels },
    };
    const transform = try Transform.init(try @import("dcp.zig").parse(&p), "Sony ILCE-7M4", 0, frame.neutral);
    const base = @exp2(frame.baseline + 1);
    const patch = try Shoulder.init(transform.neutral, base);

    var out: [4]Pixel = undefined;
    for ([_]f64{ -2, 0, 0.5, 1, 2 }) |ev| {
        const job = sdr.Render{
            .camera = &pixels,
            .rgba = &out,
            .width = 2,
            .transform = transform,
            .ramp = base * @exp2(ev),
            .sensor = .{ .a7iv = patch },
            .response = &sdr.tables().response,
        };
        const expected = @import("import_scene.zig").proPhotoCodes(try job.develop(0));
        inline for (.{ .compressed, .lossless }) |layout| {
            frame.model = .{ .a7iv = layout };
            try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &out, 2, 2, 32, 16, null, 0, null, 0, &.{ .exposure_ev = ev }));
            try std.testing.expectEqual(expected, out[0][0..3].*);
        }
    }
}

test "RAW lossless ZR defers Standard and renders the same fractional exposure in preview" {
    var shared: [16 * 16]Camera = @splat(@splat(0));

    const p = testProfile("Nikon ZR", "Adobe Standard");
    var frame = Prepared{
        .model = .zr,
        .width = 16,
        .height = 16,
        .neutral = .{ 0.75, 1, 0.9 },
        .baseline = sdr.zr_baseline,
        .iso = 100,
        .colour = .{ .storage = &shared },
        .raw = "invalid",
    };
    var table: TestTable = undefined;
    @import("enhanced_profile.zig").fixture(&table);
    const points = std.mem.asBytes(&[_]f32{ 0, 0, 1, 1 });
    var output: [16 * 16]Pixel = undefined;
    // Only native Standard needs the second green interpolation.
    try std.testing.expectEqual(5, sg_raw_look(&frame, &p, p.len, &output, 16, 16, 2048, 128, null, 0, null, 0, &.{}));
    try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &output, 16, 16, 2048, 128, &table, table.len, points, points.len, &.{}));
    try std.testing.expectEqual(Pixel{ 0, 0, 0, 65535 }, output[0]);
    // At a grid vertex, the fractional exposure must match the full patch.
    @memset(&shared, .{ preview.knot(26), preview.knot(25), preview.knot(24) });
    const edits = Settings{ .exposure_ev = 0.5 };
    try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &output, 16, 16, 2048, 128, &table, table.len, points, points.len, &edits));
    const expected = output[0];
    frame.reduced = true;
    frame.raw = &.{};
    try std.testing.expectEqual(0, sg_raw_look(&frame, &p, p.len, &output, 16, 16, 2048, 128, &table, table.len, points, points.len, &edits));
    try std.testing.expectEqual(expected, output[0]);
}
test "RAW slider edges render at both sizes and keep a warm ProRAW capture independent of the sliders" {
    const identity = [9]f64{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    const u = 0.3368;
    const v = 0.3605;
    const sites: [16]Camera = @splat(@splat(0));
    const embedded = try @import("iphone_profile.zig").testProfile(false);
    defer embedded.deinit(std.testing.allocator);
    const phone: Model = .{ .iphone = .{
        .model = wb.iphone_models[0],
        .first = identity,
        .second = identity,
        .analog = .{ v / (1.5 * u), 1, v / (2 - 0.5 * u - 5 * v) },
        .sites = &sites,
        .embedded = embedded,
    } };
    const cube = try preview.Cube.create();
    defer allocator.destroy(cube);
    var samples = [_]Camera{ @splat(0), @splat(4096), .{ 65535, 15000, 700 } };
    var out: [samples.len]Pixel = undefined;
    const size = @sizeOf(@TypeOf(out));
    for ([_]Model{ .q3, .gr3, .{ .a7iv = .lossless }, .zr, phone, phone }, 0..) |model, i| {
        const name: []const u8 = switch (model) {
            .q3 => "LEICA Q3",
            .gr3 => "RICOH GR III",
            .a7iv => "Sony ILCE-7M4",
            .zr => "Nikon ZR",
            .iphone => wb.iphone_models[0],
        };
        const p = testProfile(name, if (model == .q3) "Adobe Standard v2" else "Adobe Standard");
        const data: ?[*]const u8 = if (i == 5) null else &p;
        const len: usize = if (data != null) p.len else 0;
        var frame = testFrame(model, &samples, samples.len);
        frame.cube = cube;
        for ([_]bool{ false, true }) |reduced| {
            frame.reduced = reduced;
            if (model == .iphone) {
                var shot: Settings = undefined;
                try std.testing.expectEqual(0, sg_raw_as_shot(&frame, data, len, &shot));
                try std.testing.expectEqual(2000, shot.temperature);
                try std.testing.expectEqual(0, sg_raw_look(&frame, data, len, &out, samples.len, 1, size, size, null, 0, null, 0, &shot));
                const reset = out;
                // The synthetic linear DNG is balanced even though its blue
                // cone response falls below the limit for slider whites.
                if (data == null) try std.testing.expect(reset[1][0] == reset[1][1] and reset[1][1] == reset[1][2]);
                shot.custom_white = true;
                try std.testing.expectEqual(0, sg_raw_look(&frame, data, len, &out, samples.len, 1, size, size, null, 0, null, 0, &shot));
                for (reset[1], out[1]) |a, b| try std.testing.expect(@max(a, b) - @min(a, b) <= 3);
                var previous = reset[1];
                var distances = [_]u64{ 0, 0 };
                for (&distances) |*squared| {
                    shot.tint += 1;
                    try std.testing.expectEqual(0, sg_raw_look(&frame, data, len, &out, samples.len, 1, size, size, null, 0, null, 0, &shot));
                    for (previous, out[1]) |a, b| {
                        const delta: u64 = @max(a, b) - @min(a, b);
                        squared.* += delta * delta;
                    }
                    previous = out[1];
                }
                try std.testing.expect(distances[0] > 0 and distances[0] <= 4 * distances[1]);
            }
            for ([_]f64{ 2000, 2025, 2500, 2856, 4000, 6504, 12000, 25000, 49975, 50000 }) |k| {
                for ([_]f64{ -150, -149, 40, 149, 150 }) |tint| {
                    const edits = Settings{ .temperature = k, .tint = tint, .custom_white = true };
                    try std.testing.expectEqual(0, sg_raw_look(&frame, data, len, &out, samples.len, 1, size, size, null, 0, null, 0, &edits));
                    try std.testing.expectEqual(Pixel{ 0, 0, 0, 65535 }, out[0]);
                    try std.testing.expect(!std.meta.eql(out[0], out[1]));
                }
            }
        }
    }
}
