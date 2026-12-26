// As-shot SDR exports, using a caller-supplied standalone DCP.
const std = @import("std");
const dng = @import("dng_warp.zig");
const cr2 = @import("cr2_ifd.zig");
const canon_shadow = @import("canon_shadow.zig");
const canon = @import("canon_frame.zig");
const mono_projection = @import("mono_projection.zig");
const canon_mono = @import("canon_mono.zig");
const gr3 = @import("gr3_dng.zig");
const phone = @import("iphone_frame.zig");
const ricoh = @import("gr3_frame.zig");
const q3_detail = @import("q3_detail.zig");
const q3_noise = @import("q3_import_noise.zig");
const gr3_mono = @import("gr3_mono.zig");
const gr3_detail = @import("gr3_detail.zig");
const bayer = @import("bayer.zig");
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
pub const workers = 8;
const enhanced = @import("enhanced_profile.zig");
const detail = @import("colour_detail.zig");
const scene = @import("import_scene.zig");
const import_texture = @import("import_texture.zig");
const sharpen = @import("import_sharpen.zig");
const Treatment = enum { srgb, prophoto, monochrome, sony_mono_noise, imported };

pub fn decodePixel(table: *const [65536]f64, rgb: Camera) RGB {
    return .{ table[rgb[0]], table[rgb[1]], table[rgb[2]] };
}

// Mirror the RGB16 boundary in the offline sharpen-lightness treatment.
// Protect original and newly clipped samples, including single-channel clips.
fn sharpenLightness(table: *const [65536]f64, rgb: Camera, sharp: Camera) Camera {
    if (std.mem.eql(u16, &rgb, &sharp)) return rgb;
    var lab = scene.toLab(decodePixel(table, rgb));
    lab[0] = scene.toLab(decodePixel(table, sharp))[0];
    return protectedCodes(rgb, lab);
}

pub fn protectedCodes(rgb: Camera, lab: RGB) Camera {
    const values = scene.fromLab(lab);
    var result: Camera = undefined;
    for (rgb, values, &result) |original, value, *code| {
        code.* = proPhoto(value);
        if (original == 0 or original == 65535 or code.* == 0 or code.* == 65535) return rgb;
    }
    return result;
}

pub const proPhoto = scene.proPhoto;
const proPhotoCodes = scene.proPhotoCodes;

pub fn decodeTable(table: *[65536]f64) void {
    for (table, 0..) |*v, i| v.* = std.math.pow(f64, @as(f64, @floatFromInt(i)) / 65535.0, 461.0 / 256.0);
}

const Tables = struct {
    response: profile.Response,
    decode: [65536]f64,
};

// Publish immutable tables once, including when concurrent previews start.
pub fn tables() *const Tables {
    const Cache = struct {
        var data: Tables = undefined;
        var ready = std.atomic.Value(bool).init(false);
        var lock: std.atomic.Mutex = .unlocked;
    };
    if (!Cache.ready.load(.acquire)) {
        while (!Cache.lock.tryLock()) std.atomic.spinLoopHint();
        defer Cache.lock.unlock();
        if (!Cache.ready.load(.monotonic)) {
            profile.sg_fitted_response(&Cache.data.response);
            decodeTable(&Cache.data.decode);
            Cache.ready.store(true, .release);
        }
    }
    return &Cache.data;
}

// Recover only near-white output that still has headroom in the sensor.
// At the opposite extreme, a clipped triplet has no detail to recover.
fn canonColorWeight(camera: Camera, plain: Camera) f64 {
    const light = @min(plain[0], plain[1], plain[2]) -| 49152;
    const head = @min(16384, @as(u16, 45056) -| @min(camera[0], camera[1], camera[2]));
    return @as(f64, @floatFromInt(@as(u32, light) * head)) / (2 * 16384 * 16384);
}

// Share most of the highlight change across channels. Fade out the
// colour shift as the recovered triplet moves away from neutral.
fn canonColorBlend(plain: Camera, recovered: Camera, weight: f64) Camera {
    const r, const g, const b = recovered;
    const span = @max(r, g, b) - @min(r, g, b);
    const colour = @as(f64, @floatFromInt(@min(2048, @as(u16, 4096) -| span))) / 4096;
    var delta: RGB = undefined;
    for (recovered, plain, &delta) |new, old, *v| v.* = @floatFromInt(@as(i32, new) - old);
    const shift = (delta[0] + 3 * delta[1]) / 4;
    var result: Camera = undefined;
    for (plain, delta, &result) |code, d, *out| {
        const adjusted = @as(f64, @floatFromInt(code)) + weight * (shift + colour * (d - shift));
        out.* = quantize(std.math.clamp(adjusted, 0, 65535));
    }
    return result;
}

// Keep the full active area until bicubic correction has sampled the margins.
// Only the upright crop and one strip of floating point codes are needed here.
pub fn corrected(allocator: std.mem.Allocator, data: []const u8, geometry: [17]f64, neutral: RGB, w: usize, h: usize, relative: bool, noise: bayer.Q3Noise) ![]Camera {
    const frame = if (relative)
        try q3.relativeFrame(allocator, data, h > w, neutral, noise)
    else
        try q3.cameraFrame(allocator, data, h > w, neutral);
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

// Require all channels in the top 1/16 of the encoded range. Limit
// the mix to a quarter, fading back out over the last 64 alternate
// codes to keep sensor white. The maximum drop is 16 codes.
const r6_start = 65535 - 4096;
fn r6Drop(low: u16, peak: u16, alternate: u16) u8 {
    const amount: u32 = @min(low -| r6_start, 64 * (65535 - @as(u32, alternate)));
    const delta = amount * @min(64, peak -| alternate);
    return @intCast((delta + 8192) / 16384);
}

// Mix at most a quarter of the hue projection into the late D50
// code. Fade from black and leave the separate highlight pass alone.
fn r6Hue(late: u16, early: u16, weight: u32) u16 {
    const fade: u32 = @min(late, 4096, r6_start -| late);
    const gain = (weight * fade + 2048) / 4096;
    const distance: u32 = @max(late, early) - @min(late, early);
    const offset: u16 = @intCast((gain * distance + 8192) / 16384);
    return if (late < early) late + offset else late - offset;
}

// In saturated colours the early projection can be much brighter.
// Recover only the excess that still leaves a darkening relative to
// the tone-mapped neutral. The smooth minimum keeps both bounds.
const r6_excess = 1536;
fn r6Recover(base: u16, early: u16, neutral: u16, weight: u32) u16 {
    const excess = (early -| base) -| r6_excess;
    const room = @min(base, r6_start -| base, (neutral -| base) -| 1024);
    if (room == 0 or excess == 0) return base;
    const lift = 0.75 * @as(f64, @floatFromInt(excess));
    const limit: f64 = @floatFromInt(room);
    // When both estimates are large and similar, the smooth minimum
    // loses almost 30% of the available lift. Limit that loss before
    // fading by white balance and edge strength.
    const soft = lift * limit / @sqrt(lift * lift + limit * limit);
    const bounded = @max(soft, @min(lift, limit) - 192);
    const fade = @as(f64, @floatFromInt(@min(weight, 128))) / 128;
    return base + @as(u16, @intFromFloat(@round(bounded * fade)));
}

test "R6 hue recovery is monotone, stays below neutral and protects endpoints" {
    try std.testing.expectEqual(20000, r6Recover(20000, 21536, 30000, 4096));
    try std.testing.expectEqual(20000, r6Recover(20000, 25536, 21024, 4096));
    try std.testing.expectEqual(20000, r6Recover(20000, 25536, 25024, 0));
    try std.testing.expectEqual(21404, r6Recover(20000, 25536, 25024, 64));
    try std.testing.expectEqual(22808, r6Recover(20000, 25536, 25024, 4096));
    // A weak or unbalanced signal still follows the original curve.
    try std.testing.expectEqual(20240, r6Recover(20000, 21936, 21424, 4096));
    try std.testing.expectEqual(20999, r6Recover(20000, 61536, 22024, 4096));
    var previous: u16 = 0;
    for (0..65536) |i| {
        const base: u16 = @intCast(i);
        const code = r6Recover(base, 65535, 60000, 4096);
        try std.testing.expect(code >= previous and code >= base);
        if (code != base) try std.testing.expect(base != 0 and code <= 60000 - 1024);
        previous = code;
    }
    try std.testing.expectEqual(r6_start, r6Recover(r6_start, 65535, 65535, 4096));
}

test "R6 hue blend is bounded, symmetric and preserves clipped sites" {
    try std.testing.expectEqual(21000, r6Hue(20000, 24000, 4096));
    try std.testing.expectEqual(19000, r6Hue(20000, 16000, 4096));
    try std.testing.expectEqual(20500, r6Hue(20000, 24000, 2048));
    try std.testing.expectEqual(20000, r6Hue(20000, 24000, 0));
    try std.testing.expectEqual(2304, r6Hue(2048, 4096, 4096));
    try std.testing.expectEqual(61439, r6Hue(61439, 0, 4096));
    for (0..65536) |i| {
        const code: u16 = @intCast(i);
        try std.testing.expectEqual(code, r6Hue(code, code, 4096));
        for ([_]u16{ 0, 65535 }) |end| {
            const result = r6Hue(code, end, 4096);
            try std.testing.expectEqual(code == 0, result == 0);
            try std.testing.expectEqual(code == 65535, result == 65535);
        }
    }
}

fn r6MonoHighlight(plain: u16, alternate: u16) u16 {
    return plain - r6Drop(plain, plain, alternate);
}

test "R6 Color requires all channels bright and a lower alternate peak" {
    try std.testing.expectEqual(0, r6Drop(61439, 65535, 65471));
    try std.testing.expectEqual(8, r6Drop(63487, 65535, 65471));
    try std.testing.expectEqual(0, r6Drop(65000, 65471, 65535));
    try std.testing.expectEqual(16, r6Drop(65535, 65535, 64000));
}

test "R6 Monochrome preserves midtones and tapers the correction at white" {
    try std.testing.expectEqual(61439, r6MonoHighlight(61439, 60000));
    try std.testing.expectEqual(65535, r6MonoHighlight(65535, 65527));
    try std.testing.expectEqual(65519, r6MonoHighlight(65535, 65471));
    try std.testing.expectEqual(64000, r6MonoHighlight(64000, 65000));
    try std.testing.expectEqual(63479, r6MonoHighlight(63487, 63231));
    for ([_]u16{ 0, 61000, 65000, 65510, 65535 }) |alternate| {
        var last: u16 = r6_start;
        for (r6_start + 1..65536) |i| {
            const plain: u16 = @intCast(i);
            const result = r6MonoHighlight(plain, alternate);
            try std.testing.expect(result >= last and result <= plain);
            last = result;
        }
    }
}

// On GR III +1 EV Monochrome, projecting the Look to D50 luminance
// leaves saturated blues too dark. Correct only strong blue excess.
// Capping the multiplier at 1/8 keeps both red and green monotone:
// the steepest negative slope is 1/4, less than either Y coefficient.
fn gr3MonoLuminance(rgb: RGB) f64 {
    const y = scene.luminance(rgb);
    const blue = @max(0, rgb[2] - @max(1.0 / 3.0, 2 * rgb[0], 2 * rgb[1]));
    return y + @min(y, 0.125) * blue;
}

test "GR III plus one Monochrome retains neutrals and lifts only strong blue" {
    for ([_]RGB{ .{ 0, 0, 0 }, .{ 1, 1, 1 }, .{ 0.04, 0.05, 0.3 }, .{ 0.3, 0.1, 0.6 }, .{ 0.1, 0.3, 0.6 } }) |rgb|
        try std.testing.expectEqual(scene.luminance(rgb), gr3MonoLuminance(rgb));
    const blue = RGB{ 0.125, 0.125, 0.5 };
    try std.testing.expectApproxEqAbs(scene.luminance(blue) + 1.0 / 48.0, gr3MonoLuminance(blue), 1e-12);
    for (0..3) |channel| {
        var previous: f64 = 0;
        for (0..257) |i| {
            var pixel = blue;
            pixel[channel] = @as(f64, @floatFromInt(i)) / 256;
            const y = gr3MonoLuminance(pixel);
            try std.testing.expect(y >= previous and y <= 1);
            previous = y;
        }
    }
}

pub const Render = struct {
    camera: []Camera,
    rgba: [][4]u16,
    width: usize,
    transform: Transform,
    ramp: f64,
    sensor: union(enum) { iphone: ?profile.Phone, gr3_shoulder: headroom.PatchShoulder, r6: headroom.PatchShoulder, q3: headroom.PatchShoulder, a7iv: headroom.PatchShoulder, zr: headroom.PatchShoulder, gr3: enum { standard, iso500, replay, detail }, canon5d4: ?headroom.PatchShoulder },
    black: f64 = 0,
    response: *const profile.Response,

    treatment: Treatment = .srgb,
    look: ?enhanced.Look = null,
    decode: ?*const [65536]f64 = null,

    plain: ?[][4]u16 = null,
    q3_detail_output: ?[][4]u16 = null,
    q3_controlled: ?[][4]u16 = null,
    q3_detail_pass: bool = false,
    q3_weights: ?RGB = null,
    texture: ?import_texture.Mode = null,
    import_iso: u16 = 0,
    canon_bias: f64 = 0,
    canon_early: bool = false,
    canon_mono_pass: bool = false,
    canon_projection: ?bool = null,
    hue_projection: bool = false,
    r6_hue_weight: u32 = 0,
    camera_chroma: f64 = 0,
    mono_noise: f64 = 0,
    gr3_import_profile: bool = false,
    gr3_mono_pass: bool = false,
    gr3_hue: ?gr3_mono.Projection = null,
    gr3_whites: ?headroom.PatchShoulder = null,
    recovery_neutral: ?RGB = null,

    // The R6 strip still holds the original filtered samples here.
    // Measure the change in peak code with the longer shoulder.
    pub fn r6ColorDrop(self: *const Render, i: usize) !u8 {
        const codes = self.rgba[i];
        const low = @min(codes[0], codes[1], codes[2]);
        if (low <= r6_start) return 0;
        std.debug.assert(self.sensor.r6.extended);
        const alt = proPhotoCodes(try self.develop(i));
        return r6Drop(low, @max(codes[0], codes[1], codes[2]), @max(alt[0], alt[1], alt[2]));
    }

    pub fn linearPixel(self: *const Render, i: usize) !RGB {
        var src = headroom.unpack(self.camera[i]);
        if (self.canon_bias > 0) src = canon_shadow.adjust(src, self.transform.neutral, self.canon_bias);
        var linear = switch (self.sensor) {
            .gr3_shoulder, .r6, .q3, .a7iv, .zr => |patch| blk: {
                const recovered = headroom.recoverAt(self.camera, self.width, i, src, self.recovery_neutral orelse self.transform.neutral);
                break :blk try headroom.develop(self.transform, recovered, self.ramp, self.transform.look, patch, true);
            },
            .iphone => try headroom.develop(self.transform, src, self.ramp, self.transform.look, null, false),
            .gr3, .canon5d4 => blk: {
                if (self.sensor == .canon5d4) {
                    if (self.sensor.canon5d4) |patch| {
                        const recovered = headroom.recoverAt(self.camera, self.width, i, src, self.transform.neutral);
                        break :blk try headroom.develop(self.transform, recovered, self.ramp, self.transform.look, patch, true);
                    }
                }
                // Clip in camera space, then defer the LookTable until
                // after exposure, as in sg_profile_render.
                var transform = self.transform;
                transform.look = null;
                break :blk profile.applyGain((try transform.stages(src)).mapped, self.ramp, self.transform.look);
            },
        };
        if (self.black > 0) linear = profile.adjustBlack(linear, self.black);
        return linear;
    }

    pub fn gr3HueCode(self: *const Render, i: usize, projection: gr3_mono.Projection) !u16 {
        const look = self.look.?;
        const src = try self.linearPixel(i);
        const mapped = look.map(src);
        const early = look.finish(@splat(profile.lookup(self.response, maps.chartGray(mapped))))[0];
        const late = look.finish(curves.applyTone(mapped, self.response, profile.lookup));
        const plus = self.sensor == .gr3_shoulder;
        const neutral = if (projection == .guarded) scene.luminance(curves.applyTone(src, self.response, profile.lookup)) else null;
        return gr3_mono.hueCode(if (plus) gr3MonoLuminance(late) else scene.luminance(late), early, plus, neutral);
    }

    pub fn monoCode(self: *const Render, linear: RGB) u16 {
        const shoulder = self.sensor == .gr3_shoulder;
        return proPhoto(if (shoulder) gr3MonoLuminance(linear) else monoLuminance(scene.luminance(linear), self.mono_noise));
    }

    pub fn develop(self: *const Render, i: usize) !RGB {
        if (self.sensor == .iphone) {
            if (self.sensor.iphone) |curve| {
                return curve.develop(self.transform, headroom.unpack(self.camera[i]), self.ramp, self.black, self.response, self.look);
            }
        }
        const linear = try self.linearPixel(i);
        if (self.look) |look| {
            if (self.canon_mono_pass) return canon_mono.project(look, self.response, linear);
            return profile.applyLook(look, self.response, linear);
        }
        return curves.applyTone(linear, self.response, profile.lookup);
    }

    const PlainStrip = struct { offset: usize, pixels: [][4]u16, guide: ?profile.SensorGuide };

    fn importCodes(self: *const Render, allocator: std.mem.Allocator, first: usize, rgb: []Camera, output: ?PlainStrip) !void {
        const w = self.width;
        const last = first + rgb.len;
        const low = first -| 7 * w;
        const high = @min(self.camera.len, last + 7 * w);
        const linear = try allocator.alloc(RGB, high - low);
        defer allocator.free(linear);
        for (linear, low..) |*pixel, i| pixel.* = try self.linearPixel(i);
        const plain = try profile.applyImportLook(allocator, linear, w, first - low, last - low, self.import_iso, self.look.?, self.response, if (output) |out| out.guide else null);
        defer allocator.free(plain);
        if (output) |out| {
            // Neighbouring strips share the sharpening halo. Only publish
            // the rows owned by this worker, in the same RGB16 encoding.
            for (plain[out.offset..][0..out.pixels.len], out.pixels) |pixel, *dst| {
                for (pixel, dst[0..3]) |v, *code| code.* = proPhoto(@as(f32, @floatCast(v)));
                dst[3] = 65535;
            }
        }
        for (linear[first - low .. last - low], rgb) |pixel, *codes| {
            for (pixel, codes) |v, *code| code.* = proPhoto(@as(f32, @floatCast(v)));
        }
    }

    fn zrImportCodes(self: *const Render, allocator: std.mem.Allocator, first: usize, rgb: []Camera) !void {
        const w = self.width;
        const last = first + rgb.len;
        // Each scene strip reads seven neighbours and green recovery
        // reads one more. Filter from the entire immutable camera plane.
        {
            const low = first -| 8 * w;
            const high = @min(self.camera.len, last + 8 * w);
            var filtered = self.*;
            filtered.camera = try allocator.alloc(Camera, high - low);
            defer allocator.free(filtered.camera);
            try @import("camera_chroma.zig").zrDetail(self.camera, filtered.camera, w, low / w, self.transform.neutral);
            try filtered.importCodes(allocator, first - low, rgb, null);
        }
        // Only the unfiltered render needs the shadow guard's outer rows.
        const low = first -| 3 * w;
        const high = @min(self.camera.len, last + 3 * w);
        const plain = try allocator.alloc(Camera, high - low);
        defer allocator.free(plain);
        try self.importCodes(allocator, low, plain, null);
        const light = try allocator.alloc(f64, plain.len);
        defer allocator.free(light);
        for (plain, light) |pixel, *y| y.* = scene.luminance(decodePixel(self.decode.?, pixel));
        @import("zr_shadows.zig").protect(plain, light, rgb, w, (first - low) / w);
    }

    fn refineRicoh(self: *const Render) bool {
        return self.sensor == .gr3 and self.sensor.gr3 == .iso500;
    }

    fn sharpenStrip(self: *const Render, rgb: []const Camera, light: []f64, output: []Camera, top: usize, sharpness: f64) !void {
        for (rgb, light) |pixel, *y| y.* = scene.luminance(decodePixel(self.decode.?, pixel));
        const status = if (self.sensor == .zr)
            sharpen.sg_import_sharpen_zr(rgb.ptr, light.ptr, rgb.len, output.ptr, output.len, self.width, top)
        else
            sharpen.sg_import_sharpen(rgb.ptr, light.ptr, rgb.len, output.ptr, output.len, self.width, top, sharpness);
        if (status != 0) return error.InvalidSample;
    }

    // Preserve the original RGB16 triplet if any adjusted code clips.
    fn colorDetail(self: *const Render, input: []const RGB, output: []RGB, top: usize, mode: detail.Mode, dst_pixels: [][4]u16) !void {
        if (detail.render(input, output, self.width, top, mode) != 0) return error.ColorDetail;
        for (dst_pixels, output) |*dst, rgb| {
            const code = Camera{ proPhoto(rgb[0]), proPhoto(rgb[1]), proPhoto(rgb[2]) };
            if (@reduce(.Min, @as(@Vector(3, u16), code)) != 0 and @reduce(.Max, @as(@Vector(3, u16), code)) != 65535)
                dst.* = .{ code[0], code[1], code[2], 65535 };
        }
    }

    fn importStrip(self: *const Render, allocator: std.mem.Allocator, begin: usize, finish: usize) !void {
        const w = self.width;
        // Two response rows, one blur row and three for the wider colour comparison.
        // Low-ISO Q3 and Ricoh detail use two rows and the plain Look.
        const noise = self.q3_detail_pass and q3_noise.supported(self.import_iso);
        const paired_detail = switch (self.sensor) {
            .q3 => self.q3_detail_pass and !noise,
            .gr3_shoulder => true,
            .gr3 => |mode| mode != .standard,
            else => false,
        };
        // The default ISO 500 pass needs two more rows of corrected detail.
        const extra = if (noise) q3_noise.halo * w else if (self.refineRicoh()) 4 * w else if (paired_detail or self.texture != null) 2 * w else 0;
        const start = begin -| extra;
        const end = @min(self.camera.len, finish + extra);
        // Both Sony layouts measured 1.33 BaselineSharpness. Its wider
        // kernel needs four rows before the seven-row scene colour halo.
        // The converted 5D Mark IV reports 1.20. Use the wider kernel
        // only for the second import pass, restoring pre-sharpen chroma.
        const canon_detail = self.sensor == .canon5d4 and self.sensor.canon5d4 != null;
        const sharpness: f64 = switch (self.sensor) {
            .a7iv => 1.33,
            .r6 => 1.25, // BaselineSharpness on the paired ISO 100 conversions.
            .canon5d4 => if (canon_detail) 1.20 else 1,
            else => 1,
        };
        const halo = w * @as(usize, if (sharpness > 1) 4 else 2);
        const first = start -| halo;
        const last = @min(self.camera.len, end + halo);
        const table = self.decode.?;
        const rgb = try allocator.alloc(Camera, last - first);
        defer allocator.free(rgb);
        // Keep the unfiltered Look for the entire detail neighbourhood.
        // The Q3 paired output only owns this worker's non-overlapping rows.
        const detail_plain = if (paired_detail) try allocator.alloc([4]u16, end - start) else null;
        defer if (detail_plain) |ref| allocator.free(ref);
        const plain = detail_plain orelse if (self.plain) |out| out[start..end] else null;
        const replay = if (self.q3_weights != null and self.plain != null) try allocator.alloc(Camera, rgb.len) else null;
        defer if (replay) |codes| allocator.free(codes);
        const transfer = if (self.q3_weights != null) try allocator.alloc(f64, rgb.len) else null;
        defer if (transfer) |t| allocator.free(t);
        if (self.sensor == .zr)
            try self.zrImportCodes(allocator, first, rgb)
        else
            try self.importCodes(allocator, first, rgb, if (plain) |out| .{
                .offset = start - first,
                .pixels = out,
                .guide = if (self.q3_weights) |weights| .{ .weights = weights, .replay = replay, .transfer = transfer.? } else null,
            } else null);
        if (self.q3_controlled) |controlled| {
            // The plain Look already includes the one-row Color halo.
            const origin = begin -| w;
            const ref = detail_plain.?[origin - start .. @min(end, finish + w) - start];
            const work = try allocator.alloc(RGB, ref.len + (finish - begin));
            defer allocator.free(work);
            const input = work[0..ref.len];
            for (input, ref) |*pixel, code| pixel.* = decodePixel(table, code[0..3].*);
            const dst = controlled[begin..finish];
            @memcpy(dst, ref[begin - origin .. finish - origin]);
            try self.colorDetail(input, work[ref.len..], (begin - origin) / w, .standard, dst);
        }
        const light = try allocator.alloc(f64, rgb.len);
        defer allocator.free(light);
        const output = try allocator.alloc(Camera, end - start);
        defer allocator.free(output);
        const top = (start - first) / w;
        if (replay) |codes| {
            // Replay still uses the post-Look lightness lock. Reuse the
            // sharpening buffers before processing the sensor-guided strip.
            try self.sharpenStrip(codes, light, output, top, sharpness);
            for (self.rgba[begin..finish], begin..) |*pixel, i| {
                const code = sharpenLightness(table, codes[i - first], output[i - start]);
                pixel.* = .{ code[0], code[1], code[2], 65535 };
            }
        }
        try self.sharpenStrip(rgb, light, output, top, sharpness);
        if (self.q3_detail_pass or self.texture != null) {
            for (output, rgb[start - first .. end - first]) |*sharp, original| {
                sharp.* = sharpenLightness(table, original, sharp.*);
            }
            if (self.texture) |mode| {
                const lab = try allocator.alloc(RGB, output.len);
                defer allocator.free(lab);
                for (lab, output) |*sample, pixel| sample.* = scene.toLab(decodePixel(table, pixel));
                for (self.rgba[begin..finish], begin - start..) |*dst, i| {
                    const adjusted = import_texture.adjust(lab, w, i, start / w, mode);
                    const code = if (std.mem.eql(f64, &lab[i], &adjusted)) output[i] else protectedCodes(output[i], adjusted);
                    dst.* = .{ code[0], code[1], code[2], 65535 };
                }
                return;
            }
            if (noise) return q3_noise.filter(allocator, table, output, w, begin - start, self.rgba[begin..finish], self.import_iso, self.transform.neutral);
        }
        if (detail_plain) |ref| {
            // Save the replay inputs before importDetail mutates the sharp strip.
            // Neighbouring workers compute the same halo but never publish it.
            if (self.plain) |dst| {
                @memcpy(dst[begin..finish], ref[begin - start .. finish - start]);
                if (replay == null) for (self.rgba[begin..finish], output[begin - start .. finish - start]) |*pixel, code| {
                    pixel.* = .{ code[0], code[1], code[2], 65535 };
                };
            }
            const blend = if (transfer) |t| t[start - first .. end - first] else null;
            return self.importDetail(allocator, output, ref, blend, start, begin, finish);
        }
        for (self.rgba[start..end], rgb[start - first .. end - first], output) |*dst, original, sharp| {
            const code = switch (self.sensor) {
                .q3, .a7iv, .zr, .r6 => sharpenLightness(table, original, sharp),
                .iphone => unreachable,
                .canon5d4 => if (canon_detail) sharpenLightness(table, original, sharp) else sharp,
                .gr3, .gr3_shoulder => sharp,
            };
            dst.* = .{ code[0], code[1], code[2], 65535 };
        }
    }

    fn importDetail(self: *const Render, allocator: std.mem.Allocator, sharp: []Camera, unfiltered: []const [4]u16, transfer: ?[]const f64, first: usize, begin: usize, end: usize) !void {
        const mode: gr3_detail.Chroma = if (self.gr3_import_profile) .balanced else if (self.sensor == .gr3 and self.sensor.gr3 == .detail) .adaptive else .local;
        const table = self.decode.?;
        const samples = try allocator.alloc(scene.DetailSample, sharp.len);
        defer allocator.free(samples);
        for (sharp, samples, unfiltered, 0..) |pixel, *sample, code, i| {
            const plain = code[0..3].*;
            const linear = decodePixel(table, pixel);
            const lab = scene.toLab(linear);
            const reference = scene.toLab(decodePixel(table, plain));
            // Retain the share of (4Δb* − Δa*)/32 not already handled
            // by the sensor guide. Keep sharp minus plain L* intact.
            var delta: RGB = @as(@Vector(3, f64), lab) - @as(@Vector(3, f64), reference);
            if (transfer) |t| {
                delta[1] *= 1 - t[i];
                delta[2] *= 1 - t[i];
            }
            sample.* = .{ .lab = lab, .delta = delta, .y = scene.luminance(linear) };
        }
        const scratch = if (self.sensor == .q3) try allocator.alloc(q3_detail.Blur, 3 * self.width) else null;
        defer if (scratch) |buf| allocator.free(buf);
        const refine = self.refineRicoh();
        const from = if (refine) 0 else begin - first;
        const to = if (refine) sharp.len else end - first;
        for (from / self.width..to / self.width) |y| {
            const blurred = if (scratch) |buf| q3_detail.rows(samples, buf, self.width, y, y * self.width == from) else null;
            for (y * self.width..(y + 1) * self.width) |i| {
                const original = sharp[i];
                const channels: @Vector(3, u16) = original;
                if (@reduce(.Min, channels) == 0 or @reduce(.Max, channels) == 65535) continue;
                const lab = if (blurred) |buf|
                    q3_detail.adjust(samples, buf, self.width, i, first / self.width + y, self.camera.len / self.width)
                else
                    gr3_detail.adjust(samples, self.width, i, self.width == gr3.height, mode);
                if (!std.mem.eql(f64, &lab, &samples[i].lab)) sharp[i] = protectedCodes(original, lab);
            }
        }
        if (refine) {
            // Reuse the strip only after all first-pass reads finish. Keep
            // the original luminance for the shadow and highlight guards.
            for (sharp, samples) |pixel, *sample| {
                const lab = scene.toLab(decodePixel(table, pixel));
                // Isolate the recovered lightness. Colour stays relative
                // to the unfiltered Look, including the first adjustment.
                sample.delta[0] = lab[0] - sample.lab[0];
                inline for (1..3) |c| sample.delta[c] += lab[c] - sample.lab[c];
                sample.lab = lab;
            }
        }
        const destination = self.q3_detail_output orelse self.rgba;
        for (destination[begin..end], begin - first..) |*dst, i| {
            var code = sharp[i];
            if (refine) {
                const lab = gr3_detail.refine(samples, self.width, i);
                if (!std.mem.eql(f64, &lab, &samples[i].lab)) code = protectedCodes(code, lab);
            }
            dst.* = .{ code[0], code[1], code[2], 65535 };
        }
    }

    // Workers never read one another's output.
    fn run(self: *const Render, index: usize, ok: *bool) void {
        const strip = self.width * @as(usize, if (self.treatment == .imported) 64 else 32);
        const allocator = std.heap.page_allocator;
        const workspace = allocator.alloc(RGB, if (self.treatment == .prophoto and self.decode != null) 2 * strip + 2 * self.width else 0) catch return;
        defer allocator.free(workspace);
        // Only bright sites in a qualifying Canon Color frame need
        // a second profile lookup. Keep the directional codes elsewhere.
        const canon_color = !self.canon_early and self.sensor == .canon5d4 and self.sensor.canon5d4 != null and self.treatment == .prophoto;
        const r6_mono = self.treatment == .monochrome and self.sensor == .r6 and self.sensor.r6.extended;
        var plain = self.*;
        if (r6_mono) plain.sensor.r6.extended = false;
        if (canon_color) plain.sensor = .{ .canon5d4 = null };
        var start = index * strip;
        while (start < self.camera.len) : (start += workers * strip) {
            const end = @min(self.camera.len, start + strip);
            if (self.treatment == .imported) {
                self.importStrip(allocator, start, end) catch return;
            } else if (self.decode) |decode| {
                const first = start -| self.width;
                const last = @min(self.camera.len, end + self.width);
                const input = workspace[0 .. last - first];
                const output = workspace[input.len..][0 .. end - start];
                for (input, first..) |*pixel, i| {
                    const rgb = self.develop(i) catch return;
                    var codes: Camera = undefined;
                    // Match the float32 dump and RGB16 boundary before
                    // the independent colour detail pass.
                    for (&codes, rgb, pixel) |*code, value, *v| {
                        code.* = proPhoto(@as(f32, @floatCast(value)));
                        v.* = decode[code.*];
                    }
                    if (i >= start and i < end) self.rgba[i] = .{ codes[0], codes[1], codes[2], 65535 };
                }
                const mode: detail.Mode = if (self.sensor == .gr3_shoulder)
                    .gr3
                else if (self.look) |look|
                    switch (look.mode) {
                        .zr => .zr,
                        .zr_plus_one => .zr_plus_one,
                        else => .standard,
                    }
                else
                    .standard;
                self.colorDetail(input, output, (start - first) / self.width, mode, self.rgba[start..end]) catch return;
            } else {
                for (self.rgba[start..end], start..) |*out, i| {
                    if (self.r6_hue_weight != 0) {
                        const source = plain.linearPixel(i) catch return;
                        const pair = mono_projection.pack(self.look.?, self.response, source);
                        const code = if (r6_mono and pair[0] > r6_start)
                            r6MonoHighlight(pair[0], proPhoto(scene.luminance(self.develop(i) catch return)))
                        else
                            r6Hue(pair[0], pair[1], self.r6_hue_weight);
                        // Keep the contrast guide in red and pass the recovered
                        // projection in green until mono_contrast.finish.
                        const recovered = if (pair[1] -| code > r6_excess and code < r6_start) blk: {
                            const neutral = curves.applyTone(source, self.response, profile.lookup);
                            break :blk r6Recover(code, pair[1], proPhoto(scene.luminance(neutral)), self.r6_hue_weight);
                        } else code;
                        out.* = .{ code, recovered, code, 65535 };
                        continue;
                    }
                    if (self.gr3_hue) |projection| {
                        const code = plain.gr3HueCode(i, projection) catch return;
                        out.* = .{ code, code, code, 65535 };
                        continue;
                    }
                    if (self.hue_projection) {
                        out.* = mono_projection.pack(self.look.?, self.response, plain.linearPixel(i) catch return);
                        continue;
                    }
                    if (self.canon_projection) |plus| {
                        const source = plain.linearPixel(i) catch return;
                        out.* = canon_mono.pack(self.look.?, self.response, source, plus);
                        continue;
                    }
                    const linear = plain.develop(i) catch return;
                    const rgb: Camera = switch (self.treatment) {
                        .srgb => encode(linear),
                        .monochrome => blk: {
                            const shoulder = self.sensor == .gr3_shoulder;
                            const code = self.monoCode(linear);
                            if (self.gr3_mono_pass) {
                                out.* = if (shoulder) gr3_mono.packRed(linear, code) else gr3_mono.packBlue(linear, code);
                                continue;
                            }
                            if (!r6_mono or code <= r6_start) break :blk @splat(code);
                            const alternate = proPhoto(scene.luminance(self.develop(i) catch return));
                            break :blk @splat(r6MonoHighlight(code, alternate));
                        },
                        .sony_mono_noise => @splat(sonyContrast(proPhoto(scene.luminance(linear)))),
                        .prophoto => blk: {
                            const codes = proPhotoCodes(linear);
                            if (!canon_color) break :blk codes;
                            const weight = canonColorWeight(self.camera[i], codes);
                            if (weight == 0) break :blk codes;
                            break :blk canonColorBlend(codes, proPhotoCodes(self.develop(i) catch return), weight);
                        },
                        .imported => unreachable,
                    };
                    out.* = .{ rgb[0], rgb[1], rgb[2], 65535 };
                }
            }
        }
        ok.* = true;
    }

    pub fn render(self: *const Render) !void {
        try parallel(self, run);
    }
};

pub fn parallel(context: anytype, comptime worker: anytype) !void {
    var ok: [workers]bool = @splat(false);
    var threads: [workers - 1]std.Thread = undefined;
    var started: usize = 0;
    {
        defer for (threads[0..started]) |thread| thread.join();
        for (&threads, 0..) |*thread, i| {
            thread.* = try std.Thread.spawn(.{}, worker, .{ context, i, &ok[i] });
            started += 1;
        }
        worker(context, workers - 1, &ok[workers - 1]);
    }
    for (ok) |success| if (!success) return error.InvalidSample;
}

// Caller owns disjoint, tightly packed upright RGBA16 sRGB. Discard on failure.
pub export fn sg_q3_profile(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize) c_int {
    return renderProfile(bytes[0..len], dcp[0..dcp_len], rgba, .standard, w, h, .srgb, null, false);
}

pub fn q3ProfileV2(p: profiles.Profile) bool {
    return std.mem.eql(u8, p.model, "LEICA Q3") and std.mem.eql(u8, p.name, "Adobe Standard v2");
}

pub export fn sg_q3_profile_v2(dcp: [*]const u8, len: usize) bool {
    return q3ProfileV2(profiles.parse(dcp[0..len]) catch return false);
}

pub fn supportsLook(name: []const u8) bool {
    return std.mem.eql(u8, name, "Adobe Standard") or std.mem.eql(u8, name, "Adobe Standard v2");
}

pub fn readLook(table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, mono: bool) !?enhanced.Look {
    if (table_len == 0 and points_len == 0 and !mono) return null;
    if (table == null or points == null) return error.MissingLook;
    return try enhanced.init(table.?[0..table_len], points.?[0..points_len]);
}

pub export fn sg_q3_sdr(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, mono: bool, imported: bool, perturbed: bool) c_int {
    if (imported and (perturbed or mono or table_len == 0 or points_len == 0)) return 8;
    const look = readLook(table, table_len, points, points_len, mono) catch return 8;
    defer if (look) |l| l.deinit();
    const treatment: Treatment = if (imported) .imported else if (mono) .monochrome else .prophoto;
    return renderProfile(bytes[0..len], dcp[0..dcp_len], rgba, .standard, w, h, treatment, look, perturbed);
}

// The hue replay was calibrated on the local-direction neutral.
pub export fn sg_q3_mono_neutral(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, perturbed: bool) c_int {
    return renderProfile(bytes[0..len], dcp[0..dcp_len], rgba, .mono_replay, w, h, .prophoto, null, perturbed);
}

// The calibrated hue replay supplies its own local contrast.
pub export fn sg_q3_sdr_replay(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, perturbed: bool) c_int {
    const look = (readLook(table, table_len, points, points_len, true) catch return 8) orelse return 8;
    defer look.deinit();
    return renderProfile(bytes[0..len], dcp[0..dcp_len], rgba, .mono_replay, w, h, .monochrome, look, perturbed);
}

pub export fn sg_q3_import_pair(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, plain: [*][4]u16, detail_output: ?[*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize) c_int {
    const look = (readLook(table, table_len, points, points_len, false) catch return 8) orelse return 8;
    defer look.deinit();
    return renderProfile(bytes[0..len], dcp[0..dcp_len], rgba, .{ .pair = .{ .plain = plain, .detail = detail_output } }, w, h, .imported, look, false);
}

// Disjoint RGBA16 outputs for untouched import and controlled Adobe Color.
pub export fn sg_q3_color_import(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, controlled: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize) c_int {
    const look = (readLook(table, table_len, points, points_len, false) catch return 8) orelse return 8;
    defer look.deinit();
    return renderProfile(bytes[0..len], dcp[0..dcp_len], rgba, .{ .controlled = controlled }, w, h, .imported, look, false);
}

pub export fn sg_q3_import_detail(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize) c_int {
    const look = (readLook(table, table_len, points, points_len, false) catch return 8) orelse return 8;
    defer look.deinit();
    return renderProfile(bytes[0..len], dcp[0..dcp_len], rgba, .detail, w, h, .imported, look, false);
}

const arw = @import("arw2_input.zig");
const sony_shading = @import("sony_shading.zig");

// Select the desktop LCP without decoding the mosaic. The renderer checks
// calibration coverage once the caller supplies the selected profile's rows.
pub export fn sg_a7iv_import_lens(bytes: ?[*]const u8, len: usize) c_int {
    const input = arw.parse((bytes orelse return 0)[0..len]) catch return 0;
    return sonyImportLens(&input);
}

fn sonyImportLens(input: *const arw.Input) c_int {
    if (!input.supportsProfile()) return 0;
    // Projection checks the exact lens name for this layout and the signed
    // distortion packet, including whether the corrected crop is possible.
    _ = @import("sony_distortion.zig").polynomial(input) catch return 0;
    const focal, const aperture = input.lensSettings() catch return 0;
    const zoom = input.layout == .lossless;
    if (!sony_shading.inRange(focal, aperture, zoom)) return 0;
    return if (zoom) 2 else 1;
}

// The optional lens calibration selects the untouched import
// comparison. Both the Look and the calibration come from local files.
pub export fn sg_a7iv_sdr(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, mono: bool, signed_noise: bool, rows: ?[*]const sony_shading.Row, row_count: usize, zoom: bool, perturbed: bool) c_int {
    return renderSony(bytes, len, dcp, dcp_len, rgba, w, h, table, table_len, points, points_len, mono, if (signed_noise) .signed else .directional, rows, row_count, zoom, perturbed, false);
}

// The calibrated replay supplies local contrast after combining its two inputs.
pub export fn sg_a7iv_sdr_replay(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, perturbed: bool) c_int {
    return renderSony(bytes, len, dcp, dcp_len, rgba, w, h, table, table_len, points, points_len, true, .directional, null, 0, false, perturbed, true);
}

// Controlled neutral and Adobe Color only. No import corrections or monochrome contrast.
pub export fn sg_a7iv_sdr_noise(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, perturbed: bool) c_int {
    return renderSony(bytes, len, dcp, dcp_len, rgba, w, h, table, table_len, points, points_len, false, .colour, null, 0, false, perturbed, false);
}

pub const sony_baseline = 0.35;

fn sonyExposure(neutral: RGB, ev: f64, perturbed: bool) !struct { f64, headroom.PatchShoulder } {
    // On the α7 IV, advancing the shoulder with exposure clipped more
    // whites on every aligned frame. Keep its calibration at base gain.
    const base = @exp2(ev);
    const patch = try headroom.PatchShoulder.init(neutral, base);
    const ramp = if (perturbed) 2 * base else base;
    return .{ ramp, patch };
}

test "Sony desktop import selects only the measured lens, layout and ISO combinations" {
    try std.testing.expectEqual(0, sg_a7iv_import_lens(null, 0));
    try std.testing.expectEqual(0, sg_a7iv_import_lens("II", 2));

    // Synthetic EXIF, lateral CA and common-plane correction at 50 mm f/4.
    var data: [272]u8 = @splat(0);
    data[8] = 1;
    dng.field(&data, 10, .little, 34665, 4, 1, 26);
    data[26] = 4;
    dng.field(&data, 28, .little, 33437, 5, 1, 234);
    dng.field(&data, 40, .little, 37386, 5, 1, 242);
    dng.field(&data, 52, .little, 41989, 3, 1, 50);
    dng.field(&data, 64, .little, 42036, 2, 15, 250);
    data[80] = 4;
    dng.field(&data, 82, .little, 0x7034, 3, 1, 1);
    dng.field(&data, 94, .little, 0x7035, 8, 33, 134);
    dng.field(&data, 106, .little, 0x7036, 3, 1, 17);
    dng.field(&data, 118, .little, 0x7037, 8, 17, 200);
    data[134] = 32;
    data[200] = 16;
    for ([_]u8{ 0, 1, 3, 7, 13, 20, 28, 36, 45, 54, 62, 69, 75, 78, 78, 75 }, 0..) |knot, i|
        data[202 + 2 * i] = knot;
    data[234] = 4;
    data[238] = 1;
    data[242] = 50;
    data[246] = 1;
    @memcpy(data[250..265], "FE 50mm F2.5 G\x00");
    var input = arw.Input{
        .root = try dng.Ifd.init(&data, .little, 8),
        .raw = try dng.Ifd.init(&data, .little, 80),
        .payload = &.{},
        .layout = .{ .compressed = @splat(0) },
        .neutral = .{ 1, 1, 1 },
        .iso = 250,
    };
    try std.testing.expectEqual(1, sonyImportLens(&input));
    data[60] = 35;
    data[242] = 35;
    try std.testing.expectEqual(0, sonyImportLens(&input));
    data[60] = 50;
    data[242] = 50;
    input.iso = 100;
    try std.testing.expectEqual(0, sonyImportLens(&input));
    input.layout = .{ .lossless = @splat(0) };
    try std.testing.expectEqual(0, sonyImportLens(&input));
    dng.field(&data, 64, .little, 42036, 2, 21, 250);
    @memcpy(data[250..271], "FE 24-105mm F4 G OSS\x00");
    try std.testing.expectEqual(2, sonyImportLens(&input));
    // Equivalent focal length, CA, distortion, aperture and lens identity.
    for ([_]usize{ 60, 134, 200, 238, 250 }) |offset| {
        data[offset] ^= 1;
        try std.testing.expectEqual(0, sonyImportLens(&input));
        data[offset] ^= 1;
    }
    for ([_]u8{ 3, 23 }) |aperture| {
        data[234] = aperture;
        try std.testing.expectEqual(0, sonyImportLens(&input));
    }
    data[234] = 4;
    input.iso = 12800;
    try std.testing.expectEqual(0, sonyImportLens(&input));
    input.iso = 100;
    @memset(data[202..234], 0);
    try std.testing.expect(input.supportsProfile());
    try std.testing.expectEqual(0, sonyImportLens(&input));
}

test "Sony +1 EV doubles scene gain and preserves the base shoulder" {
    const wb = RGB{ 0.375, 1, 0.625 };
    const base, const original = try sonyExposure(wb, 0.35, false);
    const gain, const patch = try sonyExposure(wb, 0.35, true);
    try std.testing.expectEqual(@as(f64, @exp2(0.35)), base);
    try std.testing.expectEqual(2 * base, gain);
    try std.testing.expectEqual(try headroom.PatchShoulder.init(wb, base), original);
    try std.testing.expectEqual(original, patch);
}

pub fn finishSonyMono(rgba: [][4]u16, width: usize, lossless: bool, plus: bool) c_int {
    const allocator = std.heap.page_allocator;
    if (lossless) {
        mono_projection.finish(allocator, rgba, width, .a7iv) catch return 7;
    } else {
        @import("mono_texture.zig").finish(allocator, rgba, width, if (plus) .a7iv_plus else .a7iv) catch return 7;
    }
    return 0;
}

fn renderSony(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, mono: bool, mode: @import("arw2_render.zig").Mode, rows: ?[*]const sony_shading.Row, row_count: usize, zoom: bool, perturbed: bool, replay_source: bool) c_int {
    const sony = @import("sony_frame.zig");
    if (w != sony.width or h != sony.height) return 2;
    const imported = rows != null;
    if (imported != (row_count != 0) or row_count > 512 or (!imported and zoom)) return 10;
    if (imported and (perturbed or mono or table_len == 0 or points_len == 0)) return 8;
    if (mode == .signed and !mono and !imported) return 8;
    const look = readLook(table, table_len, points, points_len, mono) catch return 8;
    defer if (look) |l| l.deinit();
    const input = arw.parse(bytes[0..len]) catch |err| {
        return if ((imported or mode != .directional) and err == error.InvalidIso) 9 else 1;
    };
    const p = profiles.parse(dcp[0..dcp_len]) catch return 4;
    if (!std.ascii.eqlIgnoreCase(p.model, "Sony ILCE-7M4")) return 4;
    if (look != null and !supportsLook(p.name)) return 8;
    // Both measured ARW layouts use +0.35 EV. The converted DNG's
    // camera calibration varies between bodies. Infer the illuminant
    // directly from this original's neutral and the supplied DCP.
    const ev = sony_baseline + p.exposure_offset;
    if (p.curve != null or p.disable_black or !(ev >= 0 and ev <= 32)) return 4;
    const allocator = std.heap.page_allocator;
    const shading = if (rows) |samples| blk: {
        if (zoom != (input.layout == .lossless)) return 10;
        const focal, const aperture = input.lensSettings() catch return 1;
        break :blk sony_shading.interpolate(focal, aperture, zoom, samples[0..row_count]) catch return 10;
    } else null;
    // Keep the existing decode buffer until the signed Monochrome pass
    // finishes. The other Sony modes release it after reconstruction.
    const stride, const rows_raw = input.rawSize();
    const retain = mode == .signed and mono and input.layout == .lossless and input.iso == 12800;
    const retained = if (retain) allocator.alloc(u16, stride * rows_raw) catch return 5 else null;
    defer if (retained) |raw| allocator.free(raw);
    const transform = Transform.init(p, "Sony ILCE-7M4", 0, input.neutral) catch return 4;
    const ramp, const patch = sonyExposure(transform.neutral, ev, perturbed) catch return headroom.unsupported_gain;
    const camera = sony.corrected(allocator, &input, mode, if (shading) |*values| values else null, retained) catch |err| {
        return switch (err) {
            error.ExpectedLosslessIso12800 => 9,
            error.OutOfMemory => 5,
            else => 1,
        };
    };

    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    const native_mono = mono and mode == .directional and !replay_source and input.supportsProfile();
    const status = runProfile(.{
        .sensor = .{ .a7iv = patch },
        .hue_projection = native_mono and input.layout == .lossless,
        .texture = if (imported and mode == .directional and input.supportsProfile()) .a7iv else null,
        .camera_chroma = if (imported and mode == .signed) 1 else 0,
        .look = look,
        .import_iso = if (imported) input.iso else 0,
        .treatment = if (imported) .imported else if (mode == .signed) .sony_mono_noise else if (mono) .monochrome else .prophoto,
        .camera = camera,
        .rgba = rgba[0 .. w * h],
        .width = w,
        .transform = transform,
        .ramp = ramp,
        .response = &response,
    });
    allocator.free(camera);
    if (status != 0) return status;
    if (native_mono) return finishSonyMono(rgba[0 .. w * h], w, input.layout == .lossless, perturbed);
    if (mode == .colour) @import("sony_color_detail.zig").finish(allocator, rgba[0 .. w * h], w) catch return 7;
    if (retained) |raw| {
        // cameraFrame compacts the rows before interpolation. The green
        // plane keeps the unwarped sensor coordinates in this crop.
        const start = arw.crop[1] * arw.active_width + arw.crop[0];
        @import("sony_mono_detail.zig").finish(rgba[0 .. w * h], w, raw[start..], arw.active_width, perturbed);
    }
    return 0;
}

// Match the opt-in signed reconstruction's encoded RGB16 point curve.
fn sonyContrast(gray: u16) u16 {
    const z = @as(f64, @floatFromInt(gray)) / 65535;
    return quantize(65535 * (z + 0.08 * z * (1 - z) * (2 * z - 1)));
}

test "Sony noise contrast preserves endpoints, symmetry and grey order" {
    try std.testing.expectEqual(0, sonyContrast(0));
    try std.testing.expectEqual(1, sonyContrast(1));
    try std.testing.expectEqual(15892, sonyContrast(16384));
    for (1..65536) |i| {
        const code: u16 = @intCast(i);
        try std.testing.expect(sonyContrast(code) >= sonyContrast(code - 1));
        try std.testing.expectEqual(65535 - sonyContrast(code), sonyContrast(65535 - code));
    }
}

test "Sony rejects mismatched dimensions, treatments and malformed originals before writing" {
    var pixel = [1][4]u16{.{ 1, 2, 3, 4 }};
    try std.testing.expectEqual(@as(c_int, 2), sg_a7iv_sdr_noise("", 0, "", 0, &pixel, 1, 1, null, 0, null, 0, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_a7iv_sdr_noise("", 0, "", 0, &pixel, 7008, 4672, null, 1, null, 0, false));
    try std.testing.expectEqual(@as(c_int, 1), sg_a7iv_sdr_noise("", 0, "", 0, &pixel, 7008, 4672, null, 0, null, 0, false));
    try std.testing.expectEqual(@as(c_int, 2), sg_a7iv_sdr("", 0, "", 0, &pixel, 1, 1, null, 0, null, 0, false, false, null, 0, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_a7iv_sdr("", 0, "", 0, &pixel, 7008, 4672, null, 0, null, 0, false, true, null, 0, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_a7iv_sdr("", 0, "", 0, &pixel, 7008, 4672, null, 0, null, 0, true, false, null, 0, false, false));
    try std.testing.expectEqual(@as(c_int, 1), sg_a7iv_sdr("", 0, "", 0, &pixel, 7008, 4672, null, 0, null, 0, false, false, null, 0, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_a7iv_sdr_replay("", 0, "", 0, &pixel, 7008, 4672, null, 0, null, 0, false));
    try std.testing.expectEqual(@as(c_int, 2), sg_a7iv_sdr_replay("", 0, "", 0, &pixel, 7008, 4671, null, 0, null, 0, true));
    const lens = [_]sony_shading.Row{.{ 50, 4, -1, 0, 0 }};
    try std.testing.expectEqual(@as(c_int, 8), sg_a7iv_sdr("", 0, "", 0, &pixel, 7008, 4672, null, 0, null, 0, false, false, &lens, 1, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_a7iv_sdr("", 0, "", 0, &pixel, 7008, 4672, null, 0, null, 0, false, true, &lens, 1, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_a7iv_sdr("", 0, "", 0, &pixel, 7008, 4672, null, 0, null, 0, true, true, &lens, 1, false, false));
    try std.testing.expectEqual(@as(c_int, 1), sg_a7iv_sdr_noise("", 0, "", 0, &pixel, 7008, 4672, null, 0, null, 0, true));
    try std.testing.expectEqual(@as(c_int, 1), sg_a7iv_sdr("", 0, "", 0, &pixel, 7008, 4672, null, 0, null, 0, false, false, null, 0, false, true));
    try std.testing.expectEqual([4]u16{ 1, 2, 3, 4 }, pixel[0]);
}

const zr = @import("zr_correct.zig");
const nef = @import("zr_frame.zig");

fn controlledExposure(neutral: RGB, ev: f64, perturbed: bool) !struct { f64, headroom.PatchShoulder } {
    const exposure: f64 = if (perturbed) 1 else 0;
    const ramp = @exp2(ev + exposure);
    // Preserve the full exposure. Only the shoulder lookup stops at the
    // largest calibrated peak gain, as on the GR III.
    const limit = 4 * @min(neutral[0], neutral[1], neutral[2]);
    const patch = try headroom.PatchShoulder.init(neutral, if (perturbed) @min(ramp, limit) else ramp);
    return .{ ramp, patch };
}

test "controlled +1 EV doubles scene gain even beyond the last shoulder knot" {
    const within = RGB{ 0.625, 1, 0.75 };
    const lifted = try controlledExposure(within, 0, true);
    try std.testing.expectEqual(try headroom.PatchShoulder.init(within, 2), lifted[1]);
    const wb = RGB{ 0.375, 1, 0.625 };
    const gain, const patch = try controlledExposure(wb, 0, true);
    try std.testing.expectEqual(@as(f64, 2), gain);
    try std.testing.expectEqual(try headroom.PatchShoulder.init(wb, 1.5), patch);
    try std.testing.expectError(error.UnsupportedGain, controlledExposure(wb, 1, false));
}

pub export fn sg_zr_sdr(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, mono: bool, imported: bool, perturbed: bool) c_int {
    if (w != nef.crop[2] or h != nef.crop[3]) return 2;
    if (imported and (perturbed or mono or table_len == 0 or points_len == 0)) return 8;
    const look = readLook(table, table_len, points, points_len, mono) catch return 8;
    defer if (look) |l| l.deinit();
    const input = zr.parse(bytes[0..len]) catch return 1;
    const iso = dng.importIso(input.root) catch 0;
    if (imported and iso == 0) return 9;
    return finishZr(.{ .lossless = input }, iso, dcp[0..dcp_len], rgba[0 .. w * h], look, mono, imported, perturbed);
}

const ZrLens = @import("zr_lens.zig").Lens;
const ZrSource = union(enum) {
    lossless: zr.Metadata,
    he_star: struct { raw: []const u16, neutral: RGB, lens: ZrLens, vignette: [5]f64 },
};

// Offline only. The caller checks HE★ sensitivity, lens and treatment,
// supplies its NEFInfo corrections and unprocessed full RGGB sensor plane.
// Modes 0, 1 and 2 select import, controlled Color and controlled Monochrome.
pub export fn sg_zr_he_sdr(raw: [*]const u16, count: usize, neutral: *const RGB, lens: *const ZrLens, vignette: *const [5]f64, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: [*]const u8, table_len: usize, points: [*]const u8, points_len: usize, iso: u16, mode: u8) c_int {
    if (count != nef.width * nef.height or w != nef.crop[2] or h != nef.crop[3]) return 2;
    if (mode > 2 or iso < 100 or (iso > 2800 and iso != 5600)) return 9;
    if (mode == 0 and iso > 160 and iso < 400) return 9;
    if (table_len == 0 or points_len == 0) return 8;
    const mono = mode == 2;
    const look = readLook(table, table_len, points, points_len, mono) catch return 8;
    defer if (look) |l| l.deinit();
    const source = ZrSource{ .he_star = .{ .raw = raw[0..count], .neutral = neutral.*, .lens = lens.*, .vignette = vignette.* } };
    // The tested HE★ modes share the ISO 100 processing calibration.
    // This selects the Look and detail passes, independent of capture ISO.
    const status = finishZr(source, 100, dcp[0..dcp_len], rgba[0 .. w * h], look, mono, mode == 0, false);
    if (status != 0 or iso == 100 or mono) return status;
    const frame = rgba[0 .. w * h];
    const allocator = std.heap.page_allocator;
    // Low ISO imports retain fine chroma detail without the noise passes.
    if (mode == 0 and iso >= 400) {
        const edges = @import("zr_import_edges.zig").Guide.capture(allocator, frame, w) catch return 7;
        defer edges.deinit(allocator);
        @import("zr_import_noise.zig").finish(allocator, frame, w, iso) catch return 7;
        heShadows(allocator, frame, w, iso) catch return 7;
        edges.restore(allocator, frame) catch return 7;
    } else {
        heShadows(allocator, frame, w, if (mode == 0) iso else null) catch return 7;
    }
    return 0;
}

// Match the measured lift without scaling away the difference between
// channels. Subtract a common offset until the boost relative to grey
// reaches 15% or the darkest channel would lose over half its value.
fn heShadowPixel(rgb: RGB, lab: RGB, stops: f64, noise: f64) RGB {
    const y = scene.luminance(rgb);
    if (y <= 0) return rgb;
    const gain = @exp2(-stops * @exp2((20 - lab[0]) / 10));
    const low = @min(rgb[0], rgb[1], rgb[2]);
    var scale = @min(1, gain * (1 + @min(0.15, 0.5 * low / y)));
    // In nearly black imports, the remaining colour noise can exceed
    // the signal. Fade weak chroma towards grey without changing Y.
    if (lab[0] < noise and noise > 0) {
        const t = 1 - lab[0] / noise;
        const power = lab[1] * lab[1] + lab[2] * lab[2];
        scale *= 1 - t * t / (1 + power / 4);
    }
    var out: RGB = undefined;
    for (&out, rgb) |*v, channel| v.* = gain * y + scale * (channel - y);
    return out;
}

// Measure the lower tail on the same grid as estimateFloor, in rendered
// L* rather than raw codes. Controlled Color has no import noise pass.
fn heShadows(allocator: std.mem.Allocator, frame: [][4]u16, width: usize, import_iso: ?u16) !void {
    const height = frame.len / width;
    if (width <= 8 or height <= 8) return;
    const cols = 1 + (width - 9) / 17;
    const rows = 1 + (height - 9) / 17;
    if (cols * rows < 2) return;
    const table = try allocator.create([65536]f64);
    defer allocator.destroy(table);
    decodeTable(table);
    const samples = try allocator.alloc(f64, cols * rows);
    defer allocator.free(samples);
    for (0..rows) |y| {
        for (0..cols) |x| {
            const pixel = frame[(8 + 17 * y) * width + 8 + 17 * x];
            samples[y * cols + x] = scene.toLab(decodePixel(table, pixel[0..3].*))[0];
        }
    }
    std.mem.sortUnstable(f64, samples, {}, std.sort.asc(f64));
    const strength = @min(1, percentile(samples, 0.0005) / 2);
    if (strength <= 0 and import_iso == null) return;
    const stops = strength * @as(f64, if (import_iso == null) 0.24 else 0.08);
    const noise = if (import_iso) |iso| @as(f64, @floatFromInt(iso)) / 2000 else 0;
    pixels: for (frame) |*pixel| {
        for (pixel[0..3]) |v| if (v == 0 or v == 65535) continue :pixels;
        const rgb = decodePixel(table, pixel[0..3].*);
        const lab = scene.toLab(rgb);
        if (stops == 0 and lab[0] >= noise) continue;
        var out = heShadowPixel(rgb, lab, stops, noise);
        // At low ISO keep the original chroma and apply only the change
        // in lightness. Skip corrections outside the gamut.
        if (import_iso != null and import_iso.? <= 160) {
            out = scene.fromLab(.{ scene.toLab(out)[0], lab[1], lab[2] });
            if (scene.atEndpoint(out)) continue;
        }
        // One channel rounding down to zero must not undo the shadow
        // correction in the other two. Preserve the interior code range.
        for (&out) |*v| v.* = @max(table[1], v.*);
        pixel[0..3].* = scene.proPhotoCodes(out);
    }
}

test "HE star a one-code blue step does not switch off the shadow correction" {
    const w = 30;
    var frame: [w * w][4]u16 = @splat(.{ 12000, 12000, 12000, 65535 });
    frame[0] = .{ 1600, 1600, 1, 65535 };
    frame[1] = .{ 1600, 1600, 2, 65535 };
    try heShadows(std.testing.allocator, &frame, w, null);
    try std.testing.expectEqual(1, frame[0][2]);
    try std.testing.expect(frame[0][0] < 1600);
    try std.testing.expectEqualSlices(u16, frame[0][0..2], frame[1][0..2]);
}

test "HE star shadow pedestal keeps channel differences and bounds saturated colours" {
    const rgb = RGB{ 0.055, 0.05, 0.04 };
    const out = heShadowPixel(rgb, scene.toLab(rgb), 0.24, 0);
    try std.testing.expectApproxEqAbs(rgb[0] - rgb[2], out[0] - out[2], 1e-12);
    try std.testing.expect(out[2] < rgb[2]);
    const red = RGB{ 0.03, 0.0001, 0.0001 };
    const dark = heShadowPixel(red, scene.toLab(red), 0.24, 0);
    try std.testing.expect(dark[1] > 0 and dark[0] > dark[1] and dark[1] == dark[2]);
}

test "HE star near-black import noise fades without darkening" {
    const rgb = RGB{ 0.0004, 0.0002, 0.0006 };
    const lab = scene.toLab(rgb);
    const out = heShadowPixel(rgb, lab, 0, 2.8);
    try std.testing.expectApproxEqAbs(scene.luminance(rgb), scene.luminance(out), 1e-12);
    try std.testing.expect(out[2] - out[1] < rgb[2] - rgb[1]);
    try std.testing.expectApproxEqAbs(rgb[2], heShadowPixel(rgb, lab, 0, 0.2)[2], 1e-12);
}

test "HE star low ISO import lowers lightness without changing chroma" {
    const w = 30;
    const sample = [4]u16{ 14000, 11000, 9000, 65535 };
    var frame: [w * w][4]u16 = @splat(sample);
    frame[0] = .{ 0, 8000, 12000, 65535 };
    const clipped = frame[0];
    // Lowering L* at fixed a* and b* would drive blue below zero.
    const near_gamut = [4]u16{ 14000, 11000, 1, 65535 };
    frame[2] = near_gamut;
    try heShadows(std.testing.allocator, &frame, w, 140);
    try std.testing.expectEqual(clipped, frame[0]);
    try std.testing.expectEqual(near_gamut, frame[2]);
    try std.testing.expectEqual(sample[3], frame[1][3]);
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    decodeTable(table);
    const before = scene.toLab(decodePixel(table, sample[0..3].*));
    const after = scene.toLab(decodePixel(table, frame[1][0..3].*));
    try std.testing.expect(after[0] < before[0]);
    try std.testing.expectApproxEqAbs(before[1], after[1], 0.01);
    try std.testing.expectApproxEqAbs(before[2], after[2], 0.01);
}

test "HE star controlled Color shadows taper with a black floor and retain endpoints" {
    const w = 30;
    const grey = [4]u16{ 12000, 12000, 12000, 65535 };
    var frame: [w * w][4]u16 = @splat(grey);
    frame[0] = .{ 0, 1000, 12000, 65535 };
    frame[1] = .{ 12000, 65535, 12000, 65535 };
    const original = frame;
    try heShadows(std.testing.allocator, &frame, w, null);
    try std.testing.expectEqualSlices([4]u16, original[0..2], frame[0..2]);
    try std.testing.expect(frame[2][0] < grey[0] and frame[2][0] == frame[2][1]);
    frame = original;
    for ([_]usize{ 8, 25 }) |y| {
        for ([_]usize{ 8, 25 }) |x| frame[y * w + x] = .{ 0, 0, 0, 65535 };
    }
    try heShadows(std.testing.allocator, &frame, w, null);
    try std.testing.expectEqual(grey, frame[2]);
}

pub const zr_baseline = 0.25;

pub fn zrLosslessDirections(iso: u16, has_look: bool) bayer.DirectionMode {
    return if (iso == 100 and has_look) .shared else .local;
}

test "ZR lossless shares green directions only for ISO 100 with a Look" {
    try std.testing.expectEqual(.shared, zrLosslessDirections(100, true));
    try std.testing.expectEqual(.local, zrLosslessDirections(100, false));
    for ([_]u16{ 0, 99, 101, 200 }) |iso|
        try std.testing.expectEqual(.local, zrLosslessDirections(iso, true));
}

pub fn zrLookMode(iso: u16, plus: bool) @import("dcp_map.zig").LookMode {
    if (iso != 100) return .standard;
    return if (plus) .zr_plus_one else .zr;
}

pub fn finishZrMono(rgba: [][4]u16, width: usize, iso: u16) c_int {
    if (iso == 100)
        @import("mono_texture.zig").finish(std.heap.page_allocator, rgba, width, .zr) catch return 7;
    return 0;
}

fn finishZr(source: ZrSource, calibration_iso: u16, dcp: []const u8, rgba: [][4]u16, source_look: ?enhanced.Look, mono: bool, imported: bool, perturbed: bool) c_int {
    var look = source_look;
    if (look) |*l| {
        if (!mono and !imported) l.mode = zrLookMode(calibration_iso, perturbed);
    }
    const p = profiles.parse(dcp) catch return 4;
    if (look != null and !supportsLook(p.name)) return 8;
    // The six matched lossless conversions have identity calibration
    // and +0.25 EV baseline exposure. Use the original NEF white balance.
    const ev = zr_baseline + p.exposure_offset;
    if (p.curve != null or p.disable_black or !(ev >= 0 and ev <= 32)) return 4;
    const neutral = switch (source) {
        .lossless => |input| input.neutral,
        .he_star => |input| input.neutral,
    };
    const transform = Transform.init(p, "Nikon ZR", 0, neutral) catch return 4;
    const ramp, const patch = controlledExposure(transform.neutral, ev, perturbed) catch return headroom.unsupported_gain;
    const allocator = std.heap.page_allocator;
    const camera = (switch (source) {
        .lossless => |input| zr.cameraFrame(allocator, input, zrLosslessDirections(calibration_iso, look != null)),
        .he_star => |input| zr.heCameraFrame(allocator, input.raw, input.neutral, input.lens, input.vignette),
    }) catch |err| return if (err == error.OutOfMemory) 5 else 1;
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    const iso = if (imported) calibration_iso else 0;
    const w = nef.crop[2];
    const status = runProfile(.{
        .sensor = .{ .zr = patch },
        .texture = if (iso == 100) .zr else null,
        .look = look,
        .import_iso = iso,
        .treatment = if (imported) .imported else if (mono) .monochrome else .prophoto,
        .camera = camera,
        .rgba = rgba,
        .width = w,
        .transform = transform,
        .ramp = ramp,
        .response = &response,
    });
    allocator.free(camera);
    if (status != 0 or !mono) return status;
    return finishZrMono(rgba, w, calibration_iso);
}

test "ZR HE star requires the entire sensor, exact crop, known mode and complete Look" {
    const raw = [_]u16{1008};
    const neutral = RGB{ 0.5, 1, 0.75 };
    const lens = ZrLens{ .shift = @splat(0), .radial = .{ 1, 0, 0, 0 }, .red = @splat(0), .blue = @splat(0) };
    const v = [5]f64{ 0, 0, 0, 0, 1 };
    var pixel = [_][4]u16{.{ 1, 2, 3, 4 }};
    const count = nef.width * nef.height;
    try std.testing.expectEqual(2, sg_zr_he_sdr(&raw, 1, &neutral, &lens, &v, "", 0, &pixel, 6048, 4032, "", 0, "", 0, 100, 0));
    try std.testing.expectEqual(2, sg_zr_he_sdr(&raw, count, &neutral, &lens, &v, "", 0, &pixel, 6064, 4040, "", 0, "", 0, 100, 0));
    try std.testing.expectEqual(9, sg_zr_he_sdr(&raw, count, &neutral, &lens, &v, "", 0, &pixel, 6048, 4032, "", 0, "", 0, 100, 3));
    try std.testing.expectEqual(8, sg_zr_he_sdr(&raw, count, &neutral, &lens, &v, "", 0, &pixel, 6048, 4032, "", 0, "", 0, 160, 0));
    try std.testing.expectEqual(9, sg_zr_he_sdr(&raw, count, &neutral, &lens, &v, "", 0, &pixel, 6048, 4032, "", 0, "", 0, 161, 0));
    try std.testing.expectEqual(9, sg_zr_he_sdr(&raw, count, &neutral, &lens, &v, "", 0, &pixel, 6048, 4032, "", 0, "", 0, 399, 0));
    try std.testing.expectEqual(8, sg_zr_he_sdr(&raw, count, &neutral, &lens, &v, "", 0, &pixel, 6048, 4032, "", 0, "", 0, 399, 1));
    try std.testing.expectEqual(9, sg_zr_he_sdr(&raw, count, &neutral, &lens, &v, "", 0, &pixel, 6048, 4032, "", 0, "", 0, 2801, 2));
    for ([_]u8{ 0, 1, 2 }) |mode| {
        try std.testing.expectEqual(8, sg_zr_he_sdr(&raw, count, &neutral, &lens, &v, "", 0, &pixel, 6048, 4032, "x", 1, "", 0, 100, mode));
    }
    try std.testing.expectEqual([4]u16{ 1, 2, 3, 4 }, pixel[0]);
}

test "controlled Nikon ZR rejects wrong crop, missing Monochrome Look and invalid input before writing" {
    var pixel = [_][4]u16{.{ 1, 2, 3, 4 }};
    try std.testing.expectEqual(@as(c_int, 2), sg_zr_sdr("", 0, "", 0, &pixel, 6064, 4040, null, 0, null, 0, false, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_zr_sdr("", 0, "", 0, &pixel, 6048, 4032, null, 0, null, 0, true, false, false));
    try std.testing.expectEqual(@as(c_int, 1), sg_zr_sdr("", 0, "", 0, &pixel, 6048, 4032, null, 0, null, 0, false, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_zr_sdr("", 0, "", 0, &pixel, 6048, 4032, null, 0, null, 0, false, true, false));
    try std.testing.expectEqual(@as(c_int, 1), sg_zr_sdr("", 0, "", 0, &pixel, 6048, 4032, null, 0, null, 0, false, false, true));
    try std.testing.expectEqual([4]u16{ 1, 2, 3, 4 }, pixel[0]);
}

// Both camera buffers are scratch space owned by the caller. Use the first
// import as a fallback when the second pass runs out of headroom.
fn runCanonImport(settings: Render, storage: []Camera, floor: f64, pair: canon.Shadows) c_int {
    const allocator = std.heap.page_allocator;
    const camera = settings.camera;
    const cross = @import("camera_chroma.zig").cross;
    const w = settings.width;
    const neutral = settings.transform.neutral;
    const filtered = allocator.alloc(Camera, camera.len) catch return 5;
    defer allocator.free(filtered);
    cross(camera, filtered, w, 0, neutral, true) catch return 5;
    var job = settings;
    job.camera = filtered;
    const original = runProfile(job);
    if (original != 0) return original;
    const patch = headroom.PatchShoulder.init(neutral, job.ramp) catch return 0;

    // On a textured frame the retained buffer contains the relative
    // blend. Otherwise reuse the directional input and leave green detail
    // to the wider lightness filter. Keep the input for highlight recovery.
    const weight = pair.weight;
    const blend = if (weight > 0) storage else camera;
    job.camera = if (weight > 0) camera else storage;
    cross(blend, job.camera, w, 0, neutral, false) catch return 5;
    for (filtered, job.rgba) |*base, pixel| base.* = pixel[0..3].*;
    job.sensor = .{ .canon5d4 = patch };
    job.canon_bias = @min(128.0 / 65535.0, 0.625 * floor);
    const adjusted = runProfile(job);
    if (adjusted != 0) return adjusted;
    const imports = @import("canon_import.zig");
    if (!pair.highlights) {
        imports.finish(allocator, job.rgba, filtered, blend, w, weight) catch return 7;
    } else {
        imports.finishHighlights(allocator, job.rgba, filtered, blend, job.camera, w, weight) catch return 7;
    }
    return 0;
}

fn finishCanonMono(pixels: [][4]u16, width: usize, shoulder: bool, plus: bool) void {
    if (shoulder) {
        canon_mono.finish(pixels, width, .sensor_shoulder);
    } else if (plus) {
        canon_mono.finish(pixels, width, .plus_one);
    }
}

pub export fn sg_5d4_dimensions(bytes: [*]const u8, len: usize, width: *usize, height: *usize) bool {
    const input = cr2.parse(bytes[0..len]) catch return false;
    width.*, height.* = canon.dimensions(input.orientation);
    return true;
}

pub export fn sg_5d4_sdr(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, mono: bool, imported: bool, perturbed: bool, color_detail: bool, replay_source: bool) c_int {
    if (replay_source and (imported or color_detail or (!mono and (table_len != 0 or points_len != 0)))) return 8;
    if (imported and (perturbed or color_detail)) return 8;
    if ((imported or color_detail) and (mono or table_len == 0 or points_len == 0)) return 8;
    const input = cr2.parse(bytes[0..len]) catch return 1;
    if (color_detail and (input.iso < 2500 or input.iso > 8000)) return 9;
    const width, const height = canon.dimensions(input.orientation);
    if (w != width or h != height) return 2;
    const look = readLook(table, table_len, points, points_len, mono) catch return 8;
    defer if (look) |l| l.deinit();
    const p = profiles.parse(dcp[0..dcp_len]) catch return 4;
    if (look != null and !supportsLook(p.name)) return 8;
    // Match the measured standard and Dual Pixel controls. The standalone
    // DCP supplies its own offset on top of the 5D Mark IV baseline.
    const ev = 0.35 + p.exposure_offset;
    if (p.curve != null or p.disable_black or !(ev >= 0 and ev <= 32)) return 4;
    const transform = Transform.init(p, "Canon EOS 5D Mark IV", 0, input.neutral) catch return 4;
    const allocator = std.heap.page_allocator;
    const upright_low = input.uprightIso100();
    var shadows = canon.Shadows{ .mono = mono };
    // The offline hue replay was calibrated on directional source images.
    const paired = !replay_source and upright_low;
    const camera = canon.cameraFrame(allocator, input, imported, color_detail, if (paired) &shadows else null) catch |err| switch (err) {
        error.ExpectedHighPedestal => return 9,
        else => return 5,
    };
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    const needs_shoulder = !imported and (mono or look != null) and upright_low and
        canon_mono.needsShoulder(camera, w, transform.neutral);
    const patch = if (needs_shoulder)
        headroom.PatchShoulder.init(transform.neutral, @exp2(ev)) catch null
    else
        null;
    // The shoulder is calibrated at the sensor baseline. Apply the
    // Develop stop to scene gain without changing that calibration.
    const exposure: f64 = if (perturbed) 1 else 0;
    var job = Render{
        .response = &response,
        .sensor = .{ .canon5d4 = patch },
        .canon_mono_pass = mono and paired,
        .canon_projection = if (mono and paired and look != null and !needs_shoulder and shadows.storage == null) perturbed else null,
        .import_iso = if (imported) input.iso else 0,
        .look = look,
        .treatment = if (imported) .imported else if (mono) .monochrome else .prophoto,
        .camera = camera,
        .rgba = rgba[0 .. w * h],
        .width = w,
        .transform = transform,
        .ramp = @exp2(ev + exposure),
    };
    if (shadows.storage) |storage| pair: {
        defer allocator.free(camera);
        defer allocator.free(storage);
        const floor = estimateBlack(allocator, camera, w, transform.neutral) catch return 6;
        if (imported) return runCanonImport(job, storage[0..camera.len], floor, shadows);
        // Reuse the directional buffer for fallback codes, including
        // the ordinary Monochrome finish before any endpoint checks.
        const original = runProfile(job);
        if (original != 0) return original;
        if (mono) finishCanonMono(job.rgba, w, patch != null, perturbed and !needs_shoulder);
        for (camera, job.rgba) |*base, pixel| base.* = pixel[0..3].*;
        job.camera = storage[0..camera.len];
        job.canon_bias = canon_shadow.offset(floor, job.ramp, shadows.weight);
        if (perturbed) {
            // The extra stop moves the shoulder ahead of both Looks.
            // Keep its sensor calibration at the original exposure.
            job.sensor = .{ .canon5d4 = headroom.PatchShoulder.init(transform.neutral, @exp2(ev)) catch break :pair };
            job.canon_early = true;
        }
        const adjusted = runProfile(job);
        if (adjusted != 0) return adjusted;
        if (mono) finishCanonMono(job.rgba, w, job.sensor.canon5d4 != null, false);
        for (camera, job.rgba, job.camera) |base, *pixel, sensor| {
            pixel[0..3].* = canon_shadow.finish(base, pixel[0..3].*, sensor, perturbed and look == null, if (perturbed) shadows.weight else 1);
        }
        if (perturbed) @import("canon_plus_detail.zig").finish(job.rgba, camera[0..w], shadows.weight);
    } else {
        const result = runProfile(job);
        allocator.free(camera);
        if (result != 0) return result;
        if (mono and upright_low) finishCanonMono(job.rgba, w, patch != null, perturbed and !needs_shoulder);
    }
    // Apply local contrast once to the final RGB16 codes, after both
    // camera buffers have been released. Replays supply their own pass.
    if (job.canon_mono_pass) {
        @import("mono_contrast.zig").finish(allocator, job.rgba, w, .canon5d4) catch return 7;
        if (job.canon_projection) |plus| canon_mono.finishProjection(job.rgba, w, plus);
        return 0;
    }
    if (color_detail) {
        @import("canon_color_detail.zig").finish(allocator, job.rgba, w, input.orientation, perturbed, input.iso) catch return 7;
        return 0;
    }
    if (!mono or input.iso < 2500 or input.iso > 8000) return 0;

    // Keep the directional result for near-black and near-white detail.
    // A high ISO alone does not establish the measured sensor pedestal.
    const lifted = perturbed and input.iso >= 6400;
    var mosaic: ?@import("canon_sensor_detail.zig").Sensor = if (lifted) .{
        .raw = allocator.alloc(u16, (w + 8) * (h + 8)) catch return 6,
        .neutral = input.neutral,
        .black = undefined, // Filled from the masked columns during the detail decode.
    } else null;
    defer if (mosaic) |buf| allocator.free(buf.raw);
    job.camera = canon.monoFrame(allocator, input, if (mosaic) |*buf| buf else null) catch |err| switch (err) {
        error.ExpectedHighPedestal, error.UnsupportedBlack => return 0,
        else => return 5,
    };
    defer allocator.free(job.camera);
    const plain = allocator.alloc(u16, job.rgba.len) catch return 6;
    defer allocator.free(plain);
    for (plain, job.rgba) |*code, pixel| code.* = pixel[0];
    const black = estimateFloor(allocator, job.camera, w, transform.neutral, .noise) catch return 6;
    job.black = @min(1.0 / 256.0, job.ramp * black);
    const status = runProfile(job);
    if (status != 0) return status;
    @import("canon_mono_detail.zig").finish(allocator, job.rgba, w, input.orientation, plain, lifted, mosaic) catch return 7;
    return 0;
}

test "5D IV Color recovery requires both bright output and camera headroom" {
    const white: Camera = @splat(65535);
    const bright: Camera = @splat(57344);
    try std.testing.expectEqual(0.0, canonColorWeight(white, white));
    try std.testing.expectEqual(0.0, canonColorWeight(@splat(45056), white));
    try std.testing.expectEqual(0.0, canonColorWeight(@splat(24000), .{ 64000, 49152, 65000 }));
    try std.testing.expectEqual(0.25, canonColorWeight(.{ 28672, 60000, 50000 }, bright));
    try std.testing.expectEqual(0.125, canonColorWeight(@splat(36864), bright));
    // Near neutral use half of each channel's deviation from the shared change.
    try std.testing.expectEqual(Camera{ 57319, 57119, 57119 }, canonColorBlend(bright, .{ 57844, 56244, 56244 }, 0.25));
    // Halfway through the colour taper the share falls to one quarter.
    try std.testing.expectEqual(Camera{ 57244, 57144, 57052 }, canonColorBlend(bright, .{ 57844, 56244, 54772 }, 0.25));
    // A wider spread shares the same change across all three channels.
    try std.testing.expectEqual(Camera{ 57169, 57169, 57169 }, canonColorBlend(bright, .{ 57844, 56244, 52000 }, 0.25));
    try std.testing.expectEqual(Camera{ 57342, 57342, 57342 }, canonColorBlend(bright, @splat(57334), 0.25));
}

test "5D IV invalid source or import treatment leaves dimensions and pixels alone" {
    var w: usize = 1;
    var h: usize = 2;
    var pixel = [1][4]u16{.{ 1, 2, 3, 4 }};
    try std.testing.expect(!sg_5d4_dimensions("", 0, &w, &h));
    try std.testing.expectEqual([2]usize{ 1, 2 }, [2]usize{ w, h });
    for ([_]bool{ false, true }) |perturbed| {
        try std.testing.expectEqual(@as(c_int, 1), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, null, 0, null, 0, false, false, perturbed, false, true));
        try std.testing.expectEqual(@as(c_int, 1), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, &.{1}, 1, &.{1}, 1, true, false, perturbed, false, true));
        try std.testing.expectEqual(@as(c_int, 8), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, &.{1}, 1, &.{1}, 1, false, false, perturbed, false, true));
    }
    try std.testing.expectEqual(@as(c_int, 1), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, null, 0, null, 0, false, false, false, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, null, 0, null, 0, false, true, false, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, null, 0, null, 0, true, true, false, false, false));
    try std.testing.expectEqual(@as(c_int, 1), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, null, 0, null, 0, false, false, true, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, &.{1}, 1, &.{1}, 1, false, true, true, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, null, 0, null, 0, false, false, false, true, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, &.{1}, 1, &.{1}, 1, true, false, false, true, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_5d4_sdr("", 0, "", 0, &pixel, 6720, 4480, &.{1}, 1, &.{1}, 1, false, true, false, true, false));
    try std.testing.expectEqual([4]u16{ 1, 2, 3, 4 }, pixel[0]);
}

pub export fn sg_iphone_sdr(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, mono: bool, perturbed: bool, mono_neutral: bool, replay_source: bool) c_int {
    if (w != phone.width or h != phone.height) return 2;
    if (replay_source and !mono) return 8;
    if (mono_neutral and (mono or table_len != 0 or points_len != 0)) return 8;
    var look = readLook(table, table_len, points, points_len, mono) catch return 8;
    defer if (look) |l| l.deinit();
    if (look) |*l| {
        if (!mono) l.mode = if (perturbed) .iphone_plus_one else .iphone;
    }
    const input = @import("iphone_dng.zig").parse(bytes[0..len]) catch return 1;
    const p = profiles.parse(dcp[0..dcp_len]) catch return 4;
    // Keep the as-shot white and fitted response fixed. Match the Lightroom
    // exposure control by increasing the scene gain before the profile tone.
    const exposure: f64 = if (perturbed) 1 else 0;
    const baseline = if (mono or mono_neutral) input.baseline else @import("dcp_neutral.zig").iphoneBaseline(input.baseline);
    const ev = baseline + exposure + p.exposure_offset;
    if (p.curve != null or p.disable_black or !(ev >= 0 and ev <= 32)) return 4;
    const wb = @import("dcp_neutral.zig");
    const white = (if (mono or mono_neutral)
        wb.iphoneNeutral(p, input.model, input.first, input.second, input.analog)
    else
        wb.iphoneRoundedNeutral(p, input.model, input.first, input.second, input.analog)) catch return 4;
    const transform = Transform.init(p, input.model, white[0], white[1..4].*) catch return 4;
    const allocator = std.heap.page_allocator;
    var storage: @import("dcp_map.zig").PhoneLook = undefined;
    const frame = phone.cameraFrame(allocator, &input) catch return 5;
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    const status = runProfile(.{
        .response = &response,
        .hue_projection = mono and !replay_source,
        .sensor = .{ .iphone = if (!mono and !mono_neutral) profile.Phone.init(transform.neutral, @exp2(ev), transform.look, look, &storage) else null },
        .look = look,
        .treatment = if (mono) .monochrome else .prophoto,
        .camera = frame,
        .rgba = rgba[0 .. w * h],
        .width = w,
        .transform = transform,
        .ramp = @exp2(ev),
    });
    allocator.free(frame);
    if (status != 0) return status;
    if (mono and !replay_source) {
        mono_projection.finish(allocator, rgba[0 .. w * h], w, .iphone) catch return 7;
    }
    return 0;
}

test "iPhone SDR rejects unsupported dimensions, missing Look and invalid DNG before writing" {
    var pixel: [1][4]u16 = @splat(@splat(11));
    try std.testing.expectEqual(@as(c_int, 2), sg_iphone_sdr("", 0, "", 0, &pixel, 8064, 6048, null, 0, null, 0, false, false, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_iphone_sdr("", 0, "", 0, &pixel, 6048, 8064, null, 0, null, 0, true, true, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_iphone_sdr("", 0, "", 0, &pixel, 6048, 8064, null, 0, null, 0, true, false, true, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_iphone_sdr("", 0, "", 0, &pixel, 6048, 8064, "x", 1, null, 0, false, true, true, false));
    try std.testing.expectEqual(@as(c_int, 1), sg_iphone_sdr("", 0, "", 0, &pixel, 6048, 8064, null, 0, null, 0, false, false, false, false));
    for ([_]bool{ false, true }) |perturbed| {
        try std.testing.expectEqual(@as(c_int, 8), sg_iphone_sdr("", 0, "", 0, &pixel, 6048, 8064, null, 0, null, 0, false, perturbed, false, true));
        try std.testing.expectEqual(@as(c_int, 8), sg_iphone_sdr("", 0, "", 0, &pixel, 6048, 8064, null, 0, null, 0, false, perturbed, true, true));
        try std.testing.expectEqual(@as(c_int, 1), sg_iphone_sdr("", 0, "", 0, &pixel, 6048, 8064, null, 0, null, 0, false, perturbed, true, false));
    }
    try std.testing.expectEqual([4]u16{ 11, 11, 11, 11 }, pixel[0]);
}

pub export fn sg_gr3_dimensions(bytes: [*]const u8, len: usize, width: *usize, height: *usize) bool {
    const input = gr3.parse(bytes[0..len]) catch return false;
    width.*, height.* = gr3.dimensions(input.orientation);
    return true;
}

// Desktop preflight. Import also needs the EXIF ISO.
pub export fn sg_gr3_profile_supported(bytes: [*]const u8, len: usize, imported: bool) bool {
    _ = gr3.parse(bytes[0..len]) catch return false;
    if (imported) _ = gr3.importIso(bytes[0..len]) catch return false;
    return true;
}

test "GR III preflight only requires a valid ISO for import" {
    const data = gr3.fixture();
    try std.testing.expect(sg_gr3_profile_supported(&data, data.len, false));
    try std.testing.expect(!sg_gr3_profile_supported(&data, data.len, true));
    try std.testing.expect(!sg_gr3_profile_supported(&data, data.len - 1, false));
}

pub fn gr3Shoulder(neutral: RGB, ramp: f64, treatment: Treatment, iso: u16, perturbed: bool) !?headroom.PatchShoulder {
    if (treatment == .imported) {
        // Keep higher sensitivities on the directional path, including
        // both ISO 500 modes with their paired black estimate.
        if (iso < 100 or iso > 400) return null;
    } else if (!perturbed and treatment != .prophoto) return null;
    // Cap only the lookup. At 0 EV retain the original rendering below
    // the first measured knot. The +1 EV probe still requires a shoulder.
    const limit = 4 * @min(neutral[0], neutral[1], neutral[2]);
    return headroom.PatchShoulder.init(neutral, @min(ramp, limit)) catch |err| {
        if (perturbed) return err;
        return null;
    };
}

test "GR III shares the calibrated shoulder across colour exposures and preserves the 0 EV fallback" {
    const wb = RGB{ 0.5, 1, 0.625 };
    const first = try headroom.PatchShoulder.init(wb, 0.75);
    const last = try headroom.PatchShoulder.init(wb, 2);
    try std.testing.expectEqual(first, (try gr3Shoulder(wb, 0.75, .prophoto, 0, false)).?);
    try std.testing.expectEqual(last, (try gr3Shoulder(wb, 3, .prophoto, 0, true)).?);
    try std.testing.expectEqual(last, (try gr3Shoulder(wb, 2, .monochrome, 0, true)).?);
    try std.testing.expect(try gr3Shoulder(wb, 1, .monochrome, 0, false) == null);
    for ([_]u16{ 100, 200, 320, 400 }) |iso|
        try std.testing.expectEqual(first, (try gr3Shoulder(wb, 0.75, .imported, iso, false)).?);
    for ([_]u16{ 99, 401, 500, 3200 }) |iso|
        try std.testing.expect(try gr3Shoulder(wb, 1, .imported, iso, false) == null);
    try std.testing.expect(try gr3Shoulder(wb, 0.74, .imported, 100, false) == null);
    try std.testing.expect(try gr3Shoulder(wb, 0.74, .prophoto, 0, false) == null);
    try std.testing.expectError(error.UnsupportedGain, gr3Shoulder(wb, 0.74, .prophoto, 0, true));
}

pub export fn sg_gr3_sdr(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, mono: bool, imported: bool, detail_import: bool, perturbed: bool) c_int {
    if (detail_import and !imported) return 8;
    if (imported and (perturbed or mono or table_len == 0 or points_len == 0)) return 8;
    const look = readLook(table, table_len, points, points_len, mono) catch return 8;
    defer if (look) |l| l.deinit();
    const treatment: Treatment = if (imported) .imported else if (mono) .monochrome else .prophoto;
    return renderGr3(bytes[0..len], dcp[0..dcp_len], rgba, w, h, treatment, look, detail_import, perturbed, false);
}

// Both replays need the detail response used to calibrate their weights.
pub export fn sg_gr3_sdr_replay(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*][4]u16, w: usize, h: usize, table: ?[*]const u8, table_len: usize, points: ?[*]const u8, points_len: usize, imported: bool, perturbed: bool) c_int {
    if (imported and perturbed) return 8;
    const look = (readLook(table, table_len, points, points_len, !imported) catch return 8) orelse return 8;
    defer look.deinit();
    const treatment: Treatment = if (imported) .imported else .monochrome;
    return renderGr3(bytes[0..len], dcp[0..dcp_len], rgba, w, h, treatment, look, false, perturbed, true);
}

fn renderGr3(data: []const u8, dcp: []const u8, rgba: [*][4]u16, w: usize, h: usize, treatment: Treatment, look: ?enhanced.Look, detail_import: bool, perturbed: bool, replay_only: bool) c_int {
    std.debug.assert(!replay_only or treatment == .monochrome or treatment == .imported);
    const imported = treatment == .imported;
    const input = gr3.parse(data) catch return 1;
    const width, const height = gr3.dimensions(input.orientation);
    if (w != width or h != height) return 2;
    const iso = if (imported) gr3.importIso(data) catch return 9 else 0;
    const iso500 = gr3_detail.supported(iso, input.black, input.white);
    if (detail_import and !iso500) return 9;
    const p = profiles.parse(dcp) catch return 4;
    if (look != null and !supportsLook(p.name)) return 8;
    const exposure: f64 = if (perturbed) 1 else 0;
    const ev = input.baseline + p.exposure_offset + exposure;
    if (p.curve != null or p.disable_black or !std.math.isFinite(ev) or @abs(ev) > 32) return 4;
    const transform = Transform.init(p, "RICOH GR III", 0, input.neutral) catch return 4;
    const ramp = @exp2(ev);
    const patch = gr3Shoulder(transform.neutral, ramp, treatment, iso, perturbed) catch return 4;
    const allocator = std.heap.page_allocator;
    // Monochrome and its calibrated replay must agree on black and white.
    const interpolation: ricoh.Interpolation = if (imported and patch == null)
        .directional
    else if (treatment == .monochrome or replay_only)
        .edge_green
    else
        .profile;
    const frame = ricoh.cameraFrame(allocator, input, interpolation) catch return 5;
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    // Keep controlled black estimation independent of import defaults.
    const mono_iso = if (treatment == .monochrome and !replay_only) gr3.importIso(data) catch 0 else 0;
    const mono_pass = mono_iso == 100;
    const status = runProfile(.{
        .response = &response,
        .sensor = if (patch) |curve|
            .{ .gr3_shoulder = curve }
        else
            .{ .gr3 = if (detail_import) .detail else if (!iso500) .standard else if (replay_only) .replay else .iso500 },
        .import_iso = iso,
        .gr3_import_profile = imported and patch != null and !replay_only,
        .gr3_mono_pass = mono_pass,
        .gr3_hue = if (look != null) gr3_mono.projection(mono_iso, input.black, input.white, perturbed) else null,
        .gr3_whites = if (!perturbed and look != null)
            gr3Whites(mono_iso, input.black, input.white, transform.neutral, ramp) catch return 4
        else
            null,
        .look = look,
        .treatment = treatment,
        .camera = frame[0 .. w * h],
        .rgba = rgba[0 .. w * h],
        .width = w,
        .transform = transform,
        .ramp = ramp,
    });
    allocator.free(frame);
    if (status != 0) return status;
    const result = finishGr3Mono(rgba[0 .. w * h], w, mono_iso, perturbed);
    if (result != 0) return result;
    if (input.orientation == 6) std.mem.reverse([4]u16, rgba[0 .. w * h]);
    return 0;
}

pub fn gr3Whites(iso: u16, black: u16, white: u16, neutral: RGB, ramp: f64) !?headroom.PatchShoulder {
    if (iso != 200 or ramp <= 1 or black != 64 or white != 16312) return null;
    return gr3Shoulder(neutral, ramp, .prophoto, 0, false);
}

pub fn finishGr3Mono(rgba: [][4]u16, w: usize, mono_iso: u16, perturbed: bool) c_int {
    const allocator = std.heap.page_allocator;
    if (mono_iso == 100) {
        const table = &tables().decode;
        if (perturbed) gr3_mono.finish(true, rgba, w, table) else gr3_mono.finish(false, rgba, w, table);
    } else if (mono_iso >= 320 and mono_iso <= 500) {
        @import("mono_contrast.zig").finish(allocator, rgba, w, if (perturbed) .gr3_plus else .gr3) catch return 7;
    }
    return 0;
}

test "GR III SDR rejects wrong dimensions, invalid inputs and missing Looks before writing" {
    var pixel = [1][4]u16{.{ 1, 2, 3, 4 }};
    var w: usize = 1;
    var h: usize = 2;
    try std.testing.expectEqual(@as(c_int, 8), sg_gr3_sdr("", 0, "", 0, &pixel, 6000, 4000, null, 0, null, 0, false, false, true, false));
    var data = gr3.fixture();
    data[54] = 8; // Orientation 8.
    try std.testing.expect(!sg_gr3_dimensions("", 0, &w, &h));
    try std.testing.expectEqual([2]usize{ 1, 2 }, [2]usize{ w, h });
    try std.testing.expect(sg_gr3_dimensions(&data, data.len, &w, &h));
    try std.testing.expectEqual([2]usize{ 4000, 6000 }, [2]usize{ w, h });
    try std.testing.expectEqual(@as(c_int, 2), sg_gr3_sdr(&data, data.len, "", 0, &pixel, h, w, null, 0, null, 0, false, false, false, false));
    try std.testing.expectEqual(@as(c_int, 1), sg_gr3_sdr("", 0, "", 0, &pixel, 6000, 4000, null, 0, null, 0, false, false, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_gr3_sdr("", 0, "", 0, &pixel, 6000, 4000, null, 0, null, 0, true, false, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_gr3_sdr("", 0, "", 0, &pixel, 6000, 4000, null, 0, null, 0, false, true, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_gr3_sdr_replay("", 0, "", 0, &pixel, 6000, 4000, null, 0, null, 0, false, true));
    try std.testing.expectEqual(@as(c_int, 8), sg_gr3_sdr_replay("", 0, "", 0, &pixel, 6000, 4000, "x", 1, null, 0, false, false));
    try std.testing.expectEqual(@as(c_int, 8), sg_gr3_sdr_replay("", 0, "", 0, &pixel, 6000, 4000, null, 0, null, 0, true, true));
    try std.testing.expectEqual([4]u16{ 1, 2, 3, 4 }, pixel[0]);
}

fn monoLuminance(y: f64, noise: f64) f64 {
    // Reduce the near-black lift smoothly without discarding dim
    // transitions. The correction is bounded by 1/1024 in linear Y.
    if (noise == 0 or y <= 0 or y >= 1) return y;
    return y * (1 - 0.1875 * noise * (1 - y) / (1 + 256 * y));
}

test "Q3 Monochrome sensor response fades in and leaves white fixed" {
    try std.testing.expectEqual(0, bayer.isoStrength(0));
    try std.testing.expectEqual(0, bayer.isoStrength(800));
    try std.testing.expectEqual(1.0 / 3.0, bayer.isoStrength(1600));
    try std.testing.expectEqual(1, bayer.isoStrength(3200));
    try std.testing.expectEqual(1, bayer.isoStrength(12500));
    try std.testing.expectEqual(0.125, monoLuminance(0.125, 0));
    try std.testing.expectEqual(0, monoLuminance(0, 1));
    var previous: f64 = 0;
    for (1..65536) |level| {
        const y = @as(f64, @floatFromInt(level)) / 65535;
        const mapped_y = monoLuminance(y, 1);
        try std.testing.expect(mapped_y > previous and mapped_y <= y);
        try std.testing.expect(y - mapped_y < 1.0 / 1024.0);
        previous = mapped_y;
    }
    try std.testing.expect(monoLuminance(4.0 / 65535.0, 1) > 0);
    try std.testing.expectEqual(1, monoLuminance(1, 1));
}

const Q3Output = union(enum) { standard, mono_replay, pair: struct { plain: [*][4]u16, detail: ?[*][4]u16 }, detail, controlled: [*][4]u16 };

pub fn q3Noise(treatment: Treatment, has_look: bool, iso: u16, v2: bool) bayer.Q3Noise {
    // Share the green estimate between Standard and Color before applying
    // the Look. Native Monochrome keeps its calibrated green plane.
    return .{
        .iso = if (treatment == .prophoto and !has_look) 0 else iso,
        .low_iso_colour = (treatment == .prophoto or treatment == .imported) and v2 and iso >= 100 and iso <= 500,
        .colour = treatment == .imported or (treatment == .prophoto and has_look),
    };
}

test "Q3 Standard shares low ISO directions with Color without enabling noise reduction" {
    const expect = std.testing.expectEqual;
    for ([_]u16{ 100, 500 }) |iso| {
        try expect(bayer.Q3Noise{ .low_iso_colour = true }, q3Noise(.prophoto, false, iso, true));
        const color = bayer.Q3Noise{ .iso = iso, .colour = true, .low_iso_colour = true };
        try expect(color, q3Noise(.prophoto, true, iso, true));
        try expect(color, q3Noise(.imported, true, iso, true));
        try expect(bayer.Q3Noise{ .iso = iso }, q3Noise(.monochrome, true, iso, true));
        try expect(bayer.Q3Noise{}, q3Noise(.prophoto, false, iso, false));
    }
    for ([_]u16{ 0, 99, 501, 3200 }) |iso| {
        try expect(bayer.Q3Noise{}, q3Noise(.prophoto, false, iso, true));
        try expect(bayer.Q3Noise{ .iso = iso, .colour = true }, q3Noise(.prophoto, true, iso, true));
    }
}

fn q3MonoContrast(output: Q3Output, treatment: Treatment, iso: u16) bool {
    return output == .standard and treatment == .monochrome and iso >= 100 and iso <= 500;
}

fn renderProfile(data: []const u8, dcp: []const u8, rgba: [*][4]u16, output: Q3Output, w: usize, h: usize, treatment: Treatment, look: ?enhanced.Look, perturbed: bool) c_int {
    var geometry: [17]f64 = undefined;
    if (!dng.sg_q3_geometry(data.ptr, data.len, &geometry)) return 1;
    if (w != @as(usize, @intFromFloat(geometry[0])) or h != @as(usize, @intFromFloat(geometry[1]))) return 2;
    const calibration = dng.q3Calibration(data) catch return 3;
    const iso = if (treatment == .imported) dng.q3ImportIso(data) catch return 9 else 0;
    const low_iso = iso >= 100 and iso <= 500;
    const detail_output = if (output == .pair) output.pair.detail else null;
    if ((output == .pair or output == .controlled) and !low_iso) return 9;
    if (output == .detail and !low_iso and !q3_noise.supported(iso)) return 9;
    // The fitted SDR response requires default black treatment, no
    // profile tone curve and a non-negative exposure offset for the early shoulder.
    const p = profiles.parse(dcp) catch return 4;
    if (look != null and !supportsLook(p.name)) return 8;
    if ((detail_output != null or output == .controlled) and !q3ProfileV2(p)) return 4;
    if (p.curve != null or p.disable_black or !(p.exposure_offset >= 0 and p.exposure_offset <= 32)) return 4;
    const transform = Transform.init(p, "LEICA Q3", 0, calibration.neutral) catch return 4;
    const ramp, const patch = controlledExposure(transform.neutral, p.exposure_offset, perturbed) catch return headroom.unsupported_gain;
    const allocator = std.heap.page_allocator;
    const sensor_iso = if (treatment == .monochrome or (treatment == .prophoto and output == .standard))
        dng.q3ImportIso(data) catch 0
    else
        iso;
    const noise = q3Noise(treatment, look != null, sensor_iso, q3ProfileV2(p));
    const camera = corrected(allocator, data, geometry, calibration.neutral, w, h, treatment != .srgb, noise) catch return 5;
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    const guided = low_iso and q3ProfileV2(p) and (output != .pair or detail_output != null);
    const result = runProfile(.{
        .sensor = .{ .q3 = patch },
        .q3_weights = if (guided) q3_detail.sensorWeights(transform.forward, transform.neutral) catch null else null,
        .plain = if (output == .pair) output.pair.plain[0 .. w * h] else null,
        .q3_detail_output = if (detail_output) |dst| dst[0 .. w * h] else null,
        .q3_controlled = if (output == .controlled) output.controlled[0 .. w * h] else null,
        .q3_detail_pass = output == .controlled or detail_output != null or output == .detail or (output == .standard and low_iso and q3ProfileV2(p)),
        .mono_noise = bayer.isoStrength(noise.iso),
        .camera_chroma = bayer.isoStrength(iso),
        .import_iso = iso,
        .look = look,
        .treatment = treatment,
        .camera = camera,
        .rgba = rgba[0 .. w * h],
        .width = w,
        .transform = transform,
        .ramp = ramp,
        .response = &response,
    });
    allocator.free(camera);
    if (result != 0) return result;
    if (q3MonoContrast(output, treatment, noise.iso)) {
        @import("mono_contrast.zig").finish(allocator, rgba[0 .. w * h], w, if (perturbed) .q3_plus else .q3) catch return 7;
    }
    return 0;
}

fn runProfile(settings: Render) c_int {
    const allocator = std.heap.page_allocator;
    var job = settings;
    // The CR2 and lossless ZR controls use the sensor black level alone.
    if (job.sensor != .canon5d4 and (job.sensor != .zr or job.treatment == .imported)) {
        const paired = job.sensor == .gr3 and job.sensor.gr3 != .standard;
        const black = estimateFloor(allocator, job.camera, job.width, job.transform.neutral, if (paired) .gr3_import else .standard) catch return 6;
        // Halve the scene estimate before exposure and the cap on paired ZR imports.
        const floor = if (job.sensor == .zr) black * 0.5 else black;
        job.black = @min(1.0 / 256.0, job.ramp * floor);
    }
    if (job.camera_chroma > 0) {
        @import("camera_guide.zig").filter(allocator, job.camera, job.width, job.transform.neutral, job.camera_chroma) catch return 6;
    }
    return finishProfile(job);
}

// The prepared Develop path has already measured black at sensor resolution.
pub fn finishProfile(settings: Render) c_int {
    var job = settings;
    if (job.treatment == .imported or ((job.sensor == .q3 or job.sensor == .zr or job.sensor == .gr3_shoulder) and job.treatment == .prophoto)) {
        job.decode = &tables().decode;
    }
    job.render() catch return 7;
    if (job.gr3_whites) |curve| {
        const strength = gr3_mono.whiteStrength(job.rgba);
        if (strength == 0) return 0;
        const table = &tables().decode;
        // Reuse the same camera samples, black estimate and Look. Keep
        // the original grey in alpha until the rolling pass has finished.
        job.sensor = .{ .gr3_shoulder = curve };
        for (job.rgba, job.camera, 0..) |*p, rgb, i| {
            const grey = p[0];
            const alternate = if (table[grey] > 0.75) proPhoto(scene.luminance(job.develop(i) catch return 7)) else grey;
            p.* = .{ alternate, grey, @min(rgb[0], rgb[1], rgb[2]), grey };
        }
        gr3_mono.finishWhites(job.rgba, job.width, table, strength);
    }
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
pub fn estimateBlack(allocator: std.mem.Allocator, pixels: []const Camera, width: usize, neutral: RGB) !f64 {
    return estimateFloor(allocator, pixels, width, neutral, .standard);
}

fn estimateFloor(allocator: std.mem.Allocator, pixels: []const Camera, width: usize, neutral: RGB, mode: enum { standard, noise, gr3_import }) !f64 {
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
    const first = sampleFloor(pixels, width, white, samples, cols, 8, 8, mode == .noise);
    if (mode != .gr3_import) return first;

    // A GR III quarter turn reverses the long axis. Reflect the grid
    // along that axis so both orientations use the same two sets of
    // sites. Take the smaller subtraction to protect shadow detail.
    const x = if (width > height) (width - 9) % 17 else 8;
    const y = if (width > height) 8 else (height - 9) % 17;
    return @min(first, sampleFloor(pixels, width, white, samples, cols, x, y, false));
}

fn sampleFloor(pixels: []const Camera, width: usize, white: RGB, samples: []f64, cols: usize, x0: usize, y0: usize, noise: bool) f64 {
    for (0..samples.len / cols) |y| {
        const first = (y0 + 17 * y) * width + x0;
        for (0..cols) |x| {
            const rgb = pixels[first + 17 * x];
            samples[y * cols + x] = minimumChannel(rgb, white);
        }
    }
    return floorPercentiles(samples, noise);
}

fn minimumChannel(rgb: Camera, white: RGB) f64 {
    return @min(
        @as(f64, @floatFromInt(rgb[0])) / white[0],
        @as(f64, @floatFromInt(rgb[1])) / white[1],
        @as(f64, @floatFromInt(rgb[2])) / white[2],
    );
}

// Linear DNGs need the external DCP to resolve white. Keep only the
// original black sampling sites so reduced frames can resolve it too.
pub fn blackSites(allocator: std.mem.Allocator, pixels: []const Camera, width: usize) ![]Camera {
    const cols = 1 + (width - 9) / 17;
    const rows = 1 + (pixels.len / width - 9) / 17;
    const sites = try allocator.alloc(Camera, cols * rows);
    for (0..rows) |y| {
        for (0..cols) |x| sites[y * cols + x] = pixels[(8 + 17 * y) * width + 8 + 17 * x];
    }
    return sites;
}

pub fn siteBlack(allocator: std.mem.Allocator, sites: []const Camera, neutral: RGB) !f64 {
    var white = try matrix.cameraWhite(neutral);
    for (&white) |*v| v.* *= 65535;
    const samples = try allocator.alloc(f64, sites.len);
    defer allocator.free(samples);
    for (sites, samples) |rgb, *v| v.* = minimumChannel(rgb, white);
    return floorPercentiles(samples, false);
}

fn floorPercentiles(samples: []f64, noise: bool) f64 {
    std.mem.sortUnstable(f64, samples, {}, std.sort.asc(f64));
    if (noise) {
        const median = percentile(samples, 0.005);
        return @min(median / 2, percentile(samples, 0.01) - median);
    }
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

test "GR III ISO 500 imports use the smaller black estimate in either orientation" {
    const allocator = std.testing.allocator;
    const neutral = RGB{ 2, 5, 3 };
    const height = 45;
    inline for (.{ 66, 67, 68 }) |width| {
        var pixels: [width * height]Camera = undefined;
        var rotated: [pixels.len]Camera = undefined;
        for (&pixels, 0..) |*rgb, i| {
            for (rgb, 0..) |*v, c| v.* = @truncate((3 * i + c) * 7919 + 2345);
            rotated[(width - 1 - i % width) * height + i / width] = rgb.*;
        }
        const a = try estimateBlack(allocator, &pixels, width, neutral);
        const b = try estimateBlack(allocator, &rotated, height, neutral);
        // One grid wins at width 66, the other at 67. At 68 they coincide.
        if (width == 66) try std.testing.expect(a < b);
        if (width == 67) try std.testing.expect(b < a);
        if (width == 68) try std.testing.expectEqual(a, b);
        try std.testing.expectEqual(@min(a, b), try estimateFloor(allocator, &pixels, width, neutral, .gr3_import));
        try std.testing.expectEqual(@min(a, b), try estimateFloor(allocator, &rotated, height, neutral, .gr3_import));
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
    // With 100 samples, the darkest interval spans both percentiles.
    // First the gap limits subtraction, then half the lower percentile.
    try std.testing.expectApproxEqAbs(40 * 0.005 * 99 / 65535.0, try estimateFloor(alloc, &pixels, 170, n, .noise), 1e-16);
    pixels[8 * 170 + 8][0] = 0;
    try std.testing.expectApproxEqAbs(240 * 0.005 * 99 / 2.0 / 65535.0, try estimateFloor(alloc, &pixels, 170, n, .noise), 1e-16);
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

const quantize = @import("warp_probe.zig").quantize;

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

test "Q3 desktop profiles require the matching Adobe Standard v2 DCP" {
    try std.testing.expect(!sg_q3_profile_v2("", 0));
    try std.testing.expect(q3ProfileV2(.{ .model = "LEICA Q3", .name = "Adobe Standard v2" }));
    try std.testing.expect(!q3ProfileV2(.{ .model = "LEICA Q3", .name = "Adobe Standard" }));
    try std.testing.expect(!q3ProfileV2(.{ .model = "Other", .name = "Adobe Standard v2" }));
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
        .sensor = .{ .q3 = try headroom.PatchShoulder.init(transform.neutral, 1) },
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

    // Compare worker strips with one continuous ProPhoto pass. Include
    // an edge at each worker boundary and a partial final strip.
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    decodeTable(table);
    const a = Camera{ 14000, 21000, 6000 };
    const b = Camera{ 13000, 13000, 7000 };
    const c = Camera{ 18000, 24000, 5000 };
    const patch = [_]Camera{ a, a, b, a, c, b, a, b, b };
    for (&camera, 0..) |*pixel, i| pixel.* = patch[i % patch.len];
    var input: [camera.len]RGB = undefined;
    var output: [camera.len]RGB = undefined;
    for (&input, 0..) |*pixel, i| {
        const rgb = try job.develop(i);
        for (pixel, rgb) |*v, x| v.* = table[proPhoto(@as(f32, @floatCast(x)))];
    }
    try std.testing.expectEqual(0, detail.sg_colour_detail(&input, input.len, &output, output.len, w, 0));
    var filtered = job;
    filtered.treatment = .prophoto;
    filtered.decode = table;
    try filtered.render();
    for (rgba, output) |actual, expected| {
        const code = Camera{ proPhoto(expected[0]), proPhoto(expected[1]), proPhoto(expected[2]) };
        try std.testing.expectEqual([4]u16{ code[0], code[1], code[2], 65535 }, actual);
    }
    try std.testing.expectEqual([4]u16{ 58218, 48290, 34946, 65535 }, rgba[31 * w + 1]);
    try std.testing.expectEqual([4]u16{ 53202, 40612, 41500, 65535 }, rgba[32 * w + 1]);

    // Hold the gain and shoulder fixed to isolate Ricoh colour detail.
    const standard = rgba;
    try std.testing.expectEqual(0, detail.render(&input, &output, w, 0, .gr3));
    filtered.sensor = .{ .gr3_shoulder = job.sensor.q3 };
    try filtered.render();
    try std.testing.expect(!std.mem.eql([4]u16, &standard, &rgba));
    for (rgba, output) |actual, expected| {
        try std.testing.expectEqual([4]u16{ proPhoto(expected[0]), proPhoto(expected[1]), proPhoto(expected[2]), 65535 }, actual);
    }
}

test "imports at both sharpening radii match one continuous pass across every worker boundary" {
    const alloc = std.testing.allocator;
    const forward = [9]f64{ 0.7977, 0.1352, 0.0313, 0.2880, 0.7119, 0.0001, 0, 0, 0.8249 };
    const p = profiles.Profile{ .model = "Test", .matrix1 = forward, .forward1 = forward };
    const transform = try Transform.init(p, "Test", 5000, .{ 0.5, 1, 0.5 });
    const table = try alloc.create([65536]f64);
    defer alloc.destroy(table);
    decodeTable(table);
    // Independent RGB16 vectors from Scripts/prophoto.py. Preserve both
    // existing endpoints and pixels pushed out of gamut by Lab recombination.
    try std.testing.expectEqual(Camera{ 20103, 33313, 54920 }, sharpenLightness(table, .{ 18350, 31250, 52410 }, .{ 19634, 33438, 56079 }));
    for ([_]Camera{ .{ 65530, 30000, 50444 }, .{ 0, 43000, 50676 } }) |pixel| {
        try std.testing.expectEqual(pixel, sharpenLightness(table, pixel, .{ 65534, 30300, 50700 }));
    }
    const endian = @import("builtin").cpu.arch.endian();
    const entries = [_]f32{ 0, 1, 1, 0, 0.9, 1 };
    const points = [_]f32{ 0, 0, 0.5, 0.6, 1, 1 };
    const curve = try curves.Curve.init(alloc, .{ .bytes = std.mem.asBytes(&points), .endian = endian });
    defer curve.deinit(alloc);
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);

    const width = 9;
    const count = width * (64 * workers + 3);
    var camera: [count]Camera = undefined;
    for (&camera, 0..) |*rgb, i| {
        const base: u16 = if (i / width % 17 < 8) 11000 else 15800;
        const offset: u16 = @intCast(i * 3271 % 831);
        rgb.* = .{ base + offset, 2 * base, base - offset };
    }
    var expected: [count][4]u16 = undefined;
    var actual: [count][4]u16 = undefined;
    var job = Render{
        .camera = &camera,
        .rgba = &expected,
        .width = width,
        .transform = transform,
        .ramp = 1,
        .sensor = .{ .q3 = try headroom.PatchShoulder.init(transform.neutral, 1) },
        .black = 0,
        .response = &response,
        .treatment = .imported,
        .look = .{
            .table = .{ .hues = 1, .sats = 2, .vals = 1, .srgb = false, .bytes = std.mem.asBytes(&entries), .endian = endian },
            .curve = curve,
        },
        .decode = table,
        .import_iso = 100,
    };
    // Constant rows cancel the spatial terms. Scripts/prophoto.py gives
    // sharp minus plain Lab of (1.36567, -18.28984, 12.33295). Retain
    // all, three quarters or none of the chroma term and the same ΔL*.
    {
        var probe = job;
        probe.width = 3;
        probe.camera = camera[0..3];
        var sharp: [3]Camera = @splat(@splat(32768));
        const reference: [3][4]u16 = @splat(.{ 35500, 30200, 37000, 65535 });
        try probe.importDetail(alloc, &sharp, &reference, &.{ 0, 0.25, 1 }, 0, 0, 3);
        for (probe.rgba[0..3], [_]u16{ 33902, 33639, 32586 }) |pixel, gray| {
            try std.testing.expectEqual([4]u16{ gray, gray, gray, 65535 }, pixel);
        }
    }
    // The unfiltered half of a pair must match the direct Look even
    // across strip boundaries and the short final strip.
    var plain: [count][4]u16 = @splat(@splat(0));
    job.plain = &plain;
    try job.render();
    job.plain = null;
    job.rgba = &actual;
    try job.importStrip(alloc, 0, count);
    try std.testing.expectEqualSlices([4]u16, &expected, &actual);
    for (plain, 0..) |pixel, i| {
        const direct = try job.develop(i);
        for (pixel[0..3], direct) |code, v| try std.testing.expectEqual(proPhoto(@as(f32, @floatCast(v))), code);
        try std.testing.expectEqual(65535, pixel[3]);
    }
    try std.testing.expect(!std.mem.eql(u8, std.mem.asBytes(&plain), std.mem.asBytes(&expected)));
    job.q3_detail_pass = true;
    job.rgba = &actual;
    try job.render();
    try std.testing.expect(!std.mem.eql([4]u16, &expected, &actual));
    // Request all three together. Compare every seam and the final three rows
    // with the separate pair and ordinary import detail renders above.
    var combined = job;
    var combined_native: [count][4]u16 = undefined;
    var combined_plain: [count][4]u16 = undefined;
    var combined_detail: [count][4]u16 = undefined;
    combined.rgba = &combined_native;
    combined.plain = &combined_plain;
    combined.q3_detail_output = &combined_detail;
    try combined.render();
    try std.testing.expectEqualSlices([4]u16, &expected, &combined_native);
    try std.testing.expectEqualSlices([4]u16, &plain, &combined_plain);
    try std.testing.expectEqualSlices([4]u16, &actual, &combined_detail);
    // Filter the original pair in one pass, independently of the
    // sharpening and plain-image halos used by the worker strips.
    var native: [count]Camera = undefined;
    for (&native, expected) |*pixel, rgba| pixel.* = rgba[0..3].*;
    job.rgba = &expected;
    try job.importDetail(alloc, &native, &plain, null, 0, 0, count);
    try std.testing.expectEqualSlices([4]u16, &expected, &actual);
    // A combined request keeps the original sharp and plain replay
    // pixels, but the detail must match a standalone sensor-guided render.
    job.q3_weights = try q3_detail.sensorWeights(transform.forward, transform.neutral);
    try job.importStrip(alloc, 0, count);
    try std.testing.expect(!std.mem.eql([4]u16, &expected, &actual));
    combined.q3_weights = job.q3_weights;
    @memset(&combined_native, @splat(0));
    @memset(&combined_plain, @splat(0));
    @memset(&combined_detail, @splat(0));
    try combined.render();
    try std.testing.expectEqualSlices([4]u16, &plain, &combined_plain);
    try std.testing.expectEqualSlices([4]u16, &expected, &combined_detail);
    // Preserve the source triplet when the Color pass returns an endpoint.
    {
        const src: [width]RGB = @splat(.{ 0, 0.5, 1 });
        var out: [width]RGB = undefined;
        var dst: [width][4]u16 = @splat(.{ 0, 42000, 65535, 65535 });
        const before = dst;
        try job.colorDetail(&src, &out, 0, .standard, &dst);
        try std.testing.expectEqualSlices([4]u16, &before, &dst);
    }
    // Compare the two-output path with independent renders at every seam.
    var color = job;
    color.treatment = .prophoto;
    color.q3_detail_pass = false;
    color.q3_weights = null;
    color.import_iso = 0;
    color.rgba = &actual;
    try color.render();
    var fused = job;
    @memset(&combined_detail, @splat(0));
    @memset(&combined_plain, @splat(0));
    fused.rgba = &combined_detail;
    fused.q3_controlled = &combined_plain;
    try fused.render();
    try std.testing.expectEqualSlices([4]u16, &expected, &combined_detail);
    try std.testing.expectEqualSlices([4]u16, &actual, &combined_plain);
    try std.testing.expect(!std.mem.eql([4]u16, &actual, &plain));
    job.q3_weights = null;
    job.q3_detail_pass = false;
    try job.importStrip(alloc, 0, count);
    try std.testing.expectEqualSlices([4]u16, &expected, &combined_native);
    // Feed the high-ISO filter a complete, independently sharpened
    // render. Compare every worker seam and the final short strip.
    job.q3_detail_pass = false;
    job.import_iso = 8000;
    try job.importStrip(alloc, 0, count);
    for (&native, expected) |*pixel, rgba| pixel.* = rgba[0..3].*;
    job.rgba = &actual;
    job.q3_detail_pass = true;
    try job.render();
    try std.testing.expect(!std.mem.eql([4]u16, &expected, &actual));
    try q3_noise.filter(alloc, table, &native, width, 0, &expected, job.import_iso, transform.neutral);
    try std.testing.expectEqualSlices([4]u16, &expected, &actual);
    job.q3_detail_pass = false;
    const patch = job.sensor.q3;
    for ([_]@TypeOf(job.sensor){ .{ .q3 = patch }, .{ .r6 = patch }, .{ .a7iv = patch }, .{ .zr = patch }, .{ .gr3_shoulder = patch }, .{ .gr3 = .standard }, .{ .gr3 = .iso500 }, .{ .gr3 = .replay }, .{ .gr3 = .detail }, .{ .canon5d4 = null }, .{ .canon5d4 = patch } }) |sensor| {
        job.sensor = sensor;
        job.texture = switch (sensor) {
            .a7iv => .a7iv,
            .zr => .zr,
            .r6 => .r6,
            else => null,
        };
        job.ramp = if (sensor == .gr3) @exp2(-0.5) else 1;
        job.import_iso = 100;
        job.rgba = &expected;
        try job.importStrip(alloc, 0, count);
        job.rgba = &actual;
        try job.render();
        try std.testing.expectEqualSlices([4]u16, &expected, &actual);
        if (job.texture != null) {
            @memset(&actual, @splat(0));
            try job.importStrip(alloc, 0, 3 * width);
            try job.importStrip(alloc, 3 * width, count);
            try std.testing.expectEqualSlices([4]u16, &expected, &actual);
            job.texture = null;
            try job.importStrip(alloc, 0, count);
            try std.testing.expect(!std.mem.eql([4]u16, &expected, &actual));
        }
        job.import_iso = 500;
        try job.render();
        try std.testing.expect(!std.mem.eql(u8, std.mem.asBytes(&actual), std.mem.asBytes(&expected)));
    }
}

test "ProPhoto codes round trip across the entire transfer and clamp at both ends" {
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    decodeTable(table);
    for (table, 0..) |value, i| try std.testing.expectEqual(@as(u16, @intCast(i)), proPhoto(value));
    // Verify the float32 intermediate independently of the filtered pass.
    const near = 0.03386486017143596;
    try std.testing.expectEqual(@as(u16, 10001), proPhoto(near));
    try std.testing.expectEqual(@as(u16, 10000), proPhoto(@as(f32, near)));
    try std.testing.expectEqual(@as(u16, 0), proPhoto(-0.001));
    try std.testing.expectEqual(@as(u16, 65535), proPhoto(4));
}

test "Q3 local contrast requires native ISO 100 to 500 Monochrome" {
    for ([_]u16{ 100, 250, 500 }) |iso| {
        try std.testing.expect(q3MonoContrast(.standard, .monochrome, iso));
        try std.testing.expect(!q3MonoContrast(.mono_replay, .monochrome, iso));
        try std.testing.expect(!q3MonoContrast(.standard, .prophoto, iso));
        try std.testing.expect(!q3MonoContrast(.standard, .imported, iso));
    }
    for ([_]u16{ 0, 99, 501, 8000 }) |iso| {
        try std.testing.expect(!q3MonoContrast(.standard, .monochrome, iso));
    }
}

test "SDR rejects missing Look data for monochrome and partial Look data for colour" {
    var pixel = [1][4]u16{.{ 1, 2, 3, 4 }};
    try std.testing.expectEqual(@as(c_int, 8), sg_q3_import_detail("", 0, "", 0, &pixel, 1, 1, null, 0, null, 0));
    for ([_]bool{ false, true }) |mono| {
        try std.testing.expectEqual(@as(c_int, 8), sg_q3_sdr("", 0, "", 0, &pixel, 1, 1, null, 0, null, 0, mono, true, false));
    }
    for ([_]bool{ false, true }) |perturbed| {
        try std.testing.expectEqual(@as(c_int, 8), sg_q3_sdr_replay("", 0, "", 0, &pixel, 1, 1, null, 0, null, 0, perturbed));
        try std.testing.expectEqual(@as(c_int, 8), sg_q3_sdr_replay("", 0, "", 0, &pixel, 1, 1, "x", 1, null, 0, perturbed));
        try std.testing.expectEqual(@as(c_int, 1), sg_q3_sdr("", 0, "", 0, &pixel, 1, 1, null, 0, null, 0, false, false, perturbed));
        try std.testing.expectEqual(@as(c_int, 8), sg_q3_sdr("", 0, "", 0, &pixel, 1, 1, null, 0, null, 0, true, false, perturbed));
        try std.testing.expectEqual(@as(c_int, 8), sg_q3_sdr("", 0, "", 0, &pixel, 1, 1, "x", 1, null, 0, false, false, perturbed));
    }
    try std.testing.expectEqual([4]u16{ 1, 2, 3, 4 }, pixel[0]);
}
