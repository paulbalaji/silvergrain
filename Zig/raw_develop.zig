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
        frame.colour.storage = sony.corrected(allocator, &input, .directional, null, null) catch |err|
            return if (err == error.OutOfMemory) 5 else 1;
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
        frame.colour.storage = zr.cameraFrame(allocator, input, directions) catch |err| return if (err == error.OutOfMemory) 5 else 1;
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
        const table = if (src.model == .iphone and src.model.iphone.embedded.len != 0) &sdr.tables().decode else null;
        const area = src.width * src.height;
        var y = index;
        while (y < dst.height) : (y += sdr.workers) {
            const top = y * src.height;
            const bottom = top + src.height;
            for (0..dst.width) |x| {
                const left = x * src.width;
                const right = left + src.width;
                var linear: [3]f64 = @splat(0);
                var sum = [3]u64{ 0, 0, 0 };
                for (top / dst.height..(bottom - 1) / dst.height + 1) |sy| {
                    const dy = @min(bottom, (sy + 1) * dst.height) - @max(top, sy * dst.height);
                    for (left / dst.width..(right - 1) / dst.width + 1) |sx| {
                        const dx = @min(right, (sx + 1) * dst.width) - @max(left, sx * dst.width);
                        const pos = sy * src.width + sx;
                        const pixel = src.colour.storage[pos];
                        if (table) |linear_table| {
                            const base = src.model.iphone.embedded[pos];
                            inline for (0..3) |c| linear[c] += linear_table[base[c]] * @as(f64, @floatFromInt(dx * dy));
                        }
                        inline for (0..3) |c| sum[c] += pixel[c] * dx * dy;
                    }
                }
                if (table != null) {
                    const base = &dst.model.iphone.embedded[y * dst.width + x];
                    inline for (0..3) |c| base[c] = @import("import_scene.zig").proPhoto(linear[c] / @as(f64, @floatFromInt(area)));
                    base[3] = 65535;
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
    if (src.model == .iphone) dst.model.iphone = src.model.iphone.reduced(w * h) catch {
        allocator.free(dst.colour.storage);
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

pub export fn sg_raw_as_shot(source: ?*const Prepared, dcp: ?[*]const u8, len: usize, out: ?*Settings) c_int {
    const frame = source orelse return 1;
    if (out == null) return 1;
    const embedded = frame.model == .iphone and dcp == null and len == 0;
    if (dcp == null and !embedded) return 1;
    const p = if (embedded) null else readProfile(frame, dcp.?[0..len]) catch return 4;
    const k, const tint = if (frame.model == .iphone) blk: {
        const phone = frame.model.iphone;
        if (embedded and phone.embedded.len == 0) return 3;
        const pair = phone.asShot(embedded) catch return 4;
        if (p) |camera| _ = phone.cameraWhite(camera, pair[0], pair[1]) catch return 4;
        break :blk pair;
    } else wb.asShot(p.?, frame.neutral) catch return 4;
    out.?.* = .{ .temperature = k, .tint = tint };
    return 0;
}

fn render(frame: *const Prepared, job: sdr.Render) c_int {
    if (frame.reduced) {
        preview.render(&job) catch return 7;
        return 0;
    }
    const status = sdr.finishProfile(job);
    if (job.treatment != .monochrome or status != 0) return status;
    switch (frame.model) {
        .gr3 => return sdr.finishGr3Mono(job.rgba, job.width, frame.iso, true),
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
    const temp = if (row_bytes == packed_bytes) null else allocator.alloc(Pixel, w * h) catch return 5;
    defer if (temp) |buf| allocator.free(buf);
    const output = temp orelse rgba.?[0 .. w * h];
    const status = if (embedded) blk: {
        if (edits.monochrome or table_len != 0 or points_len != 0) return 8;
        break :blk frame.model.iphone.import(output, edits);
    } else blk: {
        const p = readProfile(frame, dcp.?[0..dcp_len]) catch return 4;
        const selected = sdr.readLook(table, table_len, points, points_len, edits.monochrome) catch return 8;
        break :blk develop(frame, output, p, selected, edits);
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
    const ricoh_frame = frame.model == .gr3;
    const base = (if (phone and !edits.monochrome) wb.iphoneBaseline(frame.baseline) else frame.baseline) + p.exposure_offset;
    const shot: [2]f64 = if (phone) frame.model.iphone.asShot(false) catch return 4 else .{ 0.0, 0.0 };
    const capture = if (phone) frame.model.iphone.cameraWhite(p, shot[0], shot[1]) catch return 4 else frame.neutral;
    const white = if (!edits.custom_white) capture else (if (phone)
        frame.model.iphone.cameraWhite(p, edits.temperature, edits.tint)
    else
        wb.custom(p, edits.temperature, edits.tint)) catch |err| switch (err) {
        error.InvalidTemperature, error.InvalidNeutral => return 8,
        else => return 4,
    };
    const transform = Transform.init(p, p.model, if (edits.custom_white) edits.temperature else shot[0], white) catch return 4;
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
            .gr3 => .{ .gr3_shoulder = patch },
            .zr => .{ .zr = patch },
            .a7iv => .{ .a7iv = patch },
            .iphone => .{ .iphone = if (edits.monochrome) null else profile.Phone.init(capture, @exp2(base), p.look, treatment, &storage) },
        },
        .hue_projection = edits.monochrome and (phone or (frame.model == .a7iv and frame.model.a7iv == .lossless)),
        .gr3_mono_pass = ricoh_frame and edits.monochrome and frame.iso == 100,
        .gr3_hue = if (ricoh_frame and edits.monochrome) @import("gr3_mono.zig").projection(frame.iso, frame.black, frame.white, true) else null,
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

test "RAW reset matches the original Q3 and GR III SDR exports after input release" {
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
                sdr.sg_q3_sdr(data.ptr, data.len, &p, p.len, original.ptr, w, h, null, 0, null, 0, false, false, false)
            else
                sdr.sg_gr3_sdr(data.ptr, data.len, &p, p.len, original.ptr, w, h, null, 0, null, 0, false, false, false, false);
            try std.testing.expectEqual(0, status);
        }
        defer allocator.free(original);
        const f = frame.?;
        try std.testing.expect(f.raw.len > 0);
        if (!q3) {
            try std.testing.expect(w == gr3.width and h == gr3.height and f.pixels(f.colour).len == w * h);
            try std.testing.expect(f.model == .gr3 and !f.reverse and !f.reduced);
            try std.testing.expectEqual(@as(f64, 0), f.colour.floor);
            const code = @as(u16, @intFromFloat(@as(f32, 8192 - 64) * (65535.0 / (16314.0 - 64.0))));
            try std.testing.expectEqual(code, f.pixels(f.colour)[0][0]);
            try std.testing.expectEqual(code, f.pixels(f.colour)[w * h - 1][2]);
        }
        const split = try allocator.alloc(Pixel, w * h);
        defer allocator.free(split);
        try std.testing.expectEqual(0, sg_raw_look(f, &p, p.len, split.ptr, w, h, w * h * 8, w * 8, null, 0, null, 0, &.{}));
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
    for ([_]Settings{ .{ .custom_white = true, .tint = 10 }, .{ .custom_white = true, .temperature = 5000, .tint = 151 }, .{ .exposure_ev = std.math.nan(f64) }, .{ .exposure_ev = -5.1 }, .{ .exposure_ev = 5.01 }, .{ .monochrome = true } }) |bad| {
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
    var embedded: [pixels.len]Pixel = undefined;
    for (&embedded, pixels) |*base, sample| base.* = sample ++ [1]u16{65535};
    const phone: Model = .{ .iphone = .{
        .model = wb.iphone_models[0],
        .analog = @splat(1),
        .first = identity,
        .second = identity,
        .sites = &sites,
        .embedded = &embedded,
    } };
    const Treatment = enum { standard, colour, monochrome, embedded };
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
                for (0..@as(usize, if (exposure) 201 else 401)) |step| {
                    const edits = Settings{
                        .exposure_ev = if (exposure) @as(f64, @floatFromInt(step)) / 20 - 5 else 0,
                        .custom_white = !exposure,
                        .temperature = if (exposure) 0 else @floatFromInt(2000 + 25 * step),
                        .monochrome = treatment == .monochrome,
                    };
                    const status = if (treatment == .embedded)
                        sg_raw_look(&frame, null, 0, &out, pixels.len, 1, len, len, null, 0, null, 0, &edits)
                    else
                        sg_raw_look(&frame, &p, p.len, &out, pixels.len, 1, len, len, if (enhanced) &table else null, if (enhanced) table.len else 0, if (enhanced) points else null, if (enhanced) points.len else 0, &edits);
                    try std.testing.expectEqual(0, status);
                    if (exposure and !enhanced) {
                        try std.testing.expectEqual(0, out[0][0]);
                        if (step > 0) try std.testing.expect(out[3][0] > prior[3][0]);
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

test "RAW ProRAW reduction owns both bases and the DCP black sample grid" {
    var camera = [_]Camera{ @splat(0), @splat(100), @splat(0), @splat(100) };
    var base = [_]Pixel{ @splat(0), @splat(65535), @splat(0), @splat(65535) };
    var sites = [_]Camera{ @splat(123), @splat(456) };
    const identity = [9]f64{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    const full = Prepared{
        .model = .{ .iphone = .{
            .model = @import("dcp_neutral.zig").iphone_models[0],
            .analog = @splat(1),
            .first = identity,
            .second = identity,
            .sites = &sites,
            .embedded = &base,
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
    @memset(&base, @splat(0));
    @memset(&camera, @splat(0));
    @memset(&sites, @splat(0));
    const f = reduced.?;
    try std.testing.expectEqual(@as(Camera, @splat(50)), f.colour.storage[0]);
    try std.testing.expectEqual(@as(Camera, @splat(123)), f.model.iphone.sites[0]);
    var out: [1]Pixel = undefined;
    var last: u16 = 0;
    for ([_]f64{ -5, -0.01, 0, 0.01, 5 }) |ev| {
        try std.testing.expectEqual(0, sg_raw_look(f, null, 0, &out, 1, 1, 8, 8, null, 0, null, 0, &.{ .exposure_ev = ev }));
        try std.testing.expect(out[0][0] > last and out[0][3] == 65535);
        last = out[0][0];
        if (ev == 0) try std.testing.expectEqual(@import("import_scene.zig").proPhoto(0.5), last);
    }
    var shot: Settings = undefined;
    try std.testing.expectEqual(0, sg_raw_as_shot(f, null, 0, &shot));
    try std.testing.expect(!shot.custom_white and shot.temperature > 5400 and shot.temperature < 5500);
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
