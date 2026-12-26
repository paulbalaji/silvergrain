// Offline SDR reference, starting with demosaiced camera samples.
const std = @import("std");
const dcp = @import("dcp.zig");
const probe = @import("profile_probe.zig");
const maps = @import("dcp_map.zig");
const colour_response = @import("colour_tone.zig");
const curves = @import("dcp_curve.zig");
const RGB = probe.RGB;
const enhanced = @import("enhanced_profile.zig");
const headroom = @import("profile_headroom.zig");
const scene = @import("import_scene.zig");
const q3_detail = @import("q3_detail.zig");
const wb = @import("dcp_neutral.zig");
const Stage = enum(u8) { matrix, map, look, tone, colour_tone };
const Highlights = enum(u8) { none, fixed, patch, patch_recover, early, early_recover, early_white, canon_plus_one, iphone, iphone_plus_one };

// Only the offline renderer accepts a standalone iPhone DCP.
comptime {
    @export(&wb.sg_iphone_neutral, .{ .name = "sg_iphone_neutral" });
    @export(&wb.sg_iphone_controlled, .{ .name = "sg_iphone_controlled" });
}

pub const Response = [4097]f64;

// Cubic Hermite fit to paired synthetic identity and default neutral ramps.
// Each knot is (sample index, linear Y, dY/dx). Keep the endpoints fixed
// and share slopes at joins. No camera profile or scene data enters the fit.
pub export fn sg_fitted_response(samples: *Response) void {
    const Knot = struct { usize, f64, f64 };
    const knots = [_]Knot{
        .{ 0, 0, 0.620634 },
        .{ 64, 0.012994, 1.188098 },
        .{ 128, 0.036463, 1.748330 },
        .{ 256, 0.098657, 2.187152 },
        .{ 384, 0.171808, 2.467968 },
        .{ 512, 0.251839, 2.540973 },
        .{ 768, 0.397099, 2.099407 },
        .{ 1024, 0.515214, 1.687614 },
        .{ 1536, 0.687016, 1.112202 },
        .{ 2048, 0.802959, 0.765203 },
        .{ 3072, 0.939368, 0.367751 },
        .{ 4096, 1, 0.137078 },
    };
    for (knots[0 .. knots.len - 1], knots[1..]) |left, right| {
        const first, const a, const da = left;
        const last, const b, const db = right;
        const count: f64 = @floatFromInt(last - first);
        const width = count / (samples.len - 1);
        for (samples[first..last], 0..) |*v, j| {
            const t = @as(f64, @floatFromInt(j)) / count;
            const u = 1 - t;
            v.* = a + t * t * (3 - 2 * t) * (b - a) + t * u * width * (u * da - t * db);
        }
    }
    samples[samples.len - 1] = 1;
}

test "fitted SDR curve preserves endpoints and increases through every join" {
    var samples: Response = undefined;
    sg_fitted_response(&samples);
    try std.testing.expectEqual(0, samples[0]);
    try std.testing.expectEqual(1, samples[4096]);
    for (samples[0..4096], samples[1..]) |a, b| try std.testing.expect(a < b);
    try std.testing.expectApproxEqAbs(0.25183, samples[512], 0.0001);
    try std.testing.expectApproxEqAbs(0.80298, samples[2048], 0.0001);
}

test "doubling dark fitted neutral inputs preserves channel direction" {
    var samples: Response = undefined;
    sg_fitted_response(&samples);
    for ([_]f64{ 64, 128, 256 }) |peak| {
        for (0..65) |i| for (0..65) |j| {
            const r = @as(f64, @floatFromInt(i)) * peak / 64;
            const g = @as(f64, @floatFromInt(j)) * peak / 64;
            const a = colour_response.fittedNeutral(.{ r / 65536, g / 65536, peak / 65536 }, @as(*const Response, &samples), lookup);
            const b = colour_response.fittedNeutral(.{ r / 32768, g / 32768, peak / 32768 }, @as(*const Response, &samples), lookup);
            for (a, b) |low, high| try std.testing.expect(high >= low);
        };
    }
}

pub fn lookup(samples: *const Response, x: f64) f64 {
    const position = x * 4096;
    const i: usize = @intFromFloat(position);
    if (i >= 4096) return samples[4096];
    const fraction = position - @as(f64, @floatFromInt(i));
    return samples[i] + (samples[i + 1] - samples[i]) * fraction;
}

fn validResponse(samples: *const Response) bool {
    var last: f64 = 0;
    for (samples) |v| {
        if (!std.math.isFinite(v) or v < last or v > 1) return false;
        last = v;
    }
    return true;
}

// Only used to isolate a Look from two Lightroom exports. Flat intervals
// cannot be recovered. Choose the last matching sample on a plateau.
fn inverse(samples: *const Response, x: f64) f64 {
    if (x < samples[0]) return 0;
    if (x >= samples[4096]) return 1;
    var lo: usize = 0;
    var hi: usize = 4096;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (x < samples[mid]) hi = mid else lo = mid;
    }
    const t = (x - samples[lo]) / (samples[hi] - samples[lo]);
    return (@as(f64, @floatFromInt(lo)) + t) / 4096;
}

pub fn applyLook(look: enhanced.Look, samples: *const Response, linear: RGB) RGB {
    const mapped = look.map(linear);
    return look.finish(curves.applyTone(mapped, samples, lookup));
}

// The dark response is measured in pre-exposure, white-normalised
// linear codes. Use the camera table composed with the enhanced Look
// for that response. Keep the two stages separate in the highlights.
pub const Phone = struct {
    shoulder: headroom.PhoneShoulder,
    camera_table: ?dcp.Table,
    shadow: ?dcp.Table,
    step: f64,

    pub fn init(transform: probe.Transform, ramp: f64, camera: ?dcp.Table, look: ?enhanced.Look, storage: *maps.PhoneLook) Phone {
        const white = transform.neutral;
        const gain = ramp / @min(white[0], white[1], white[2]);
        const shadow = if (camera) |a| blk: {
            const l = look orelse break :blk a;
            break :blk maps.composePhoneLook(a, l.table, storage);
        } else null;
        return .{
            .shoulder = headroom.PhoneShoulder.init(white, ramp),
            .camera_table = camera,
            .shadow = shadow,
            .step = gain / 65535,
        };
    }

    fn fade(x: f64) f64 {
        const t = std.math.clamp(x, 0, 1);
        return t * t * (3 - 2 * t);
    }

    const Shadow = struct { weight: f64, rgb: RGB };

    fn shadows(self: Phone, raw: RGB, black: f64) ?Shadow {
        const table = self.shadow orelse return null;
        const hi = @max(raw[0], raw[1], raw[2]);
        // Use the lowest channel's black subtraction fraction to fade
        // saturated colours later than neutrals at the same peak.
        const low = @min(raw[0], raw[1], raw[2]);
        const level = 0.75 * hi + 0.25 * low;
        if (low <= 0 or level >= self.shoulder.knee) return null;

        // Fade the fitted treatment out below the observed near-cap
        // floors, and when one linear code exceeds 1/1024 of white.
        const strength = fade(8 * (256 * black - 0.75)) * fade(2 - self.step * 1024);
        const x = @round(hi / self.step) * self.step;
        if (strength == 0 or x == 0) return null;

        // Fit the peak loss and the spread independently on the two
        // exposures. Equal channels must stay equal before the Look.
        const offset = (1.2 / 256.0 - 3 * (1.0 / 256.0 - black)) / (1 + 16 * x + 256 * x * x * x);
        var corrected: RGB = undefined;
        for (&corrected, raw) |*out, v| {
            const q = @round(v / self.step) * self.step;
            out.* = q - offset - (1 - q / x) * (1 + 8 * x) / 1024;
        }

        // Retain the old path for clipped channels. Return to the
        // highlight path across the last stop below compression.
        const lo = @min(corrected[0], corrected[1], corrected[2]);
        if (lo <= 0) return null;
        // Near a channel floor, allow for the black estimate, the
        // saturation of the colour and the precision of the signal.
        const room = @max(black, hi / 8, self.step * 32);
        const weight = strength * fade(2 - 2 * level / self.shoulder.knee) * fade(lo / room);
        return .{ .weight = weight, .rgb = maps.apply(table, corrected) };
    }

    fn linear(self: Phone, raw: RGB, black: f64, look: ?enhanced.Look) !RGB {
        const shadow = self.shadows(raw, black);
        if (shadow) |s| if (s.weight == 1) return s.rgb;
        var sample = adjustBlack(try self.shoulder.fromExposed(raw, self.camera_table), black);
        if (look) |l| sample = l.map(sample);
        if (shadow) |s| {
            for (&sample, s.rgb) |*v, c| v.* += s.weight * (c - v.*);
        }
        return sample;
    }

    fn finish(self: Phone, raw: RGB, black: f64, samples: *const Response, look: ?enhanced.Look) !RGB {
        const sample = try self.linear(raw, black, look);
        const tone = curves.applyTone(sample, samples, lookup);
        return if (look) |l| l.finish(tone) else tone;
    }
    pub fn develop(self: Phone, transform: probe.Transform, camera: RGB, ramp: f64, black: f64, samples: *const Response, look: ?enhanced.Look) !RGB {
        const raw = try headroom.beforeLook(transform, camera, ramp, null, false);
        return self.finish(raw, black, samples, look);
    }
};

pub const SensorGuide = struct {
    weights: RGB,
    transfer: []f64,
    // Optional original sharpen input when replay and detail share a strip.
    replay: ?[][3]u16,
};

fn lockedLook(look: enhanced.Look, response: *const Response, original: RGB, filtered: RGB) RGB {
    if (scene.atEndpoint(original)) return original;
    const result = applyLook(look, response, filtered);
    if (scene.atEndpoint(result)) return original;
    return scene.keepLightness(original, result);
}

// Render the requested whole rows in place. Reuse the scene filter's
// allocation for the plain Look before noise reduction. Caller frees it.
pub fn applyImportLook(allocator: std.mem.Allocator, strip: []RGB, width: usize, first: usize, last: usize, iso: u16, look: enhanced.Look, response: *const Response, guide: ?SensorGuide) ![]RGB {
    const plain = try scene.filter(allocator, strip, width, first, last, iso);
    errdefer allocator.free(plain);
    const g = guide orelse {
        for (strip[first..last], plain) |*dst, *slot| {
            const original = applyLook(look, response, dst.*);
            dst.* = lockedLook(look, response, original, slot.*);
            slot.* = original;
        }
        return plain;
    };

    // Read the plain Look one row ahead, including the scene halo.
    // Clamp at the frame edges only, never at a worker boundary.
    const scratch = try allocator.alloc(q3_detail.Plain, 3 * width);
    defer allocator.free(scratch);
    const bottom = strip.len / width - 1;
    var next = first / width -| 1;
    for (first / width..last / width) |y| {
        const below = @min(y + 1, bottom);
        while (next <= below) : (next += 1) {
            const row = scratch[next % 3 * width ..][0..width];
            for (strip[next * width ..][0..width], row) |src, *p| {
                const rgb = applyLook(look, response, src);
                p.* = .{ .rgb = rgb, .y = scene.luminance(rgb), .light = scene.toLab(rgb)[0] };
            }
        }
        const window = [3][]const q3_detail.Plain{
            scratch[(y -| 1) % 3 * width ..][0..width],
            scratch[y % 3 * width ..][0..width],
            scratch[below % 3 * width ..][0..width],
        };
        for (window[1], 0..) |p, x| {
            const i = y * width + x - first;
            const candidate = plain[i];
            plain[i] = p.rgb;
            const locked = lockedLook(look, response, p.rgb, candidate);
            if (g.replay) |rgb| rgb[i] = scene.proPhotoCodes(locked);
            const t = q3_detail.sensorTransfer(window, x);
            g.transfer[i] = t;
            const dst = &strip[first + i];
            if (t == 0) {
                dst.* = locked;
                continue;
            }
            const adjusted = scene.keepSensorBrightness(dst.*, candidate, g.weights);
            const sensor = scene.sensorFade(p.rgb, applyLook(look, response, adjusted));
            for (dst, locked, sensor) |*v, a, b| v.* = a + (b - a) * t;
        }
    }
    return plain;
}

export fn sg_look_replay(blob: [*]const u8, len: usize, points: [*]const u8, size: usize, samples: *const Response, rgb: [*]RGB, count: usize, gray: ?*const [72]f64) c_int {
    if (gray) |weights| {
        for (weights) |w| if (!(w >= 0 and w <= 1)) return 4;
    }
    if (!validResponse(samples) or count > std.math.maxInt(usize) / @sizeOf(RGB)) return 4;
    const look = enhanced.init(blob[0..len], points[0..size]) catch return 6;
    defer look.deinit();
    for (rgb[0..count]) |*pixel| {
        for (pixel.*) |v| if (!(v >= 0 and v <= 1)) return 4;
        const linear = curves.applyTone(pixel.*, samples, inverse);
        if (gray) |weights| {
            // Project the mapped channels before the camera tone and Look curve.
            const y = maps.grayByHue(maps.apply(look.table, linear), weights);
            pixel.* = look.finish(@as(RGB, @splat(lookup(samples, y))));
        } else {
            pixel.* = applyLook(look, samples, linear);
        }
    }
    return 0;
}

export fn sg_camera_chroma(
    input: [*]const [3]u16,
    input_count: usize,
    output: [*][3]u16,
    output_count: usize,
    width: usize,
    top: usize,
    neutral: *const RGB,
    mode: u8,
) c_int {
    const chroma = @import("camera_chroma.zig");
    const src = input[0..input_count];
    const dst = output[0..output_count];
    switch (mode) {
        0 => chroma.smooth(src, dst, width, top, neutral.*) catch return 4,
        1, 2 => chroma.cross(src, dst, width, top, neutral.*, mode == 2) catch return 4,
        3 => chroma.zrDetail(src, dst, width, top, neutral.*) catch return 4,
        else => return 4,
    }
    return 0;
}

// DNG SDK dng_render.cpp applies positive gain before LookTable and
// negative compensation as part of the hue-preserving tone operation.
// Assume zero shadow lift and an identity curve if ProfileToneCurve is absent.
const Tone = struct {
    slope: f64,
    curve: ?curves.Curve,

    fn evaluate(self: Tone, x: f64) f64 {
        const shoulder = @max(0, (x - 0.25) / 0.75);
        const value = self.slope * x + (1 - self.slope) * shoulder * shoulder;
        return if (self.curve) |curve| curve.eval(value) else value;
    }
};

// The SDR exposure gain follows the interpolated HueSat map and precedes
// the camera LookTable. Negative exposure uses this path for linear gain.
pub fn applyGain(mapped: RGB, ramp: f64, look: ?dcp.Table) RGB {
    var rgb = mapped;
    for (&rgb) |*v| v.* = @min(1, v.* * ramp);
    return if (look) |table| maps.apply(table, rgb) else rgb;
}

// Fade the estimated black point to zero at quarter scale. Blend a common
// offset with one quarter proportional correction to limit shadow saturation.
pub fn adjustBlack(rgb: RGB, black: f64) RGB {
    const peak = @max(rgb[0], rgb[1], rgb[2]);
    if (peak <= 0 or peak >= 0.25) return rgb;
    const fade = 1 - 4 * peak;
    const offset = black * fade * fade;
    var result: RGB = undefined;
    for (&result, rgb) |*out, v| out.* = @max(0, v - offset * (0.75 + 0.25 * v / peak));
    return result;
}

// Apply a cumulative stage to a packed RGB strip. The caller owns the
// buffers. Preserve linear ProPhoto coordinates until display conversion.
export fn sg_profile_render(
    bytes: [*]const u8,
    len: usize,
    model: [*:0]const u8,
    kelvin: f64,
    neutral: *const RGB,
    signature: ?[*:0]const u8,
    diagonal: *const RGB,
    stage_id: u8,
    baseline: f64,
    input: [*]const [3]u16,
    count: usize,
    width: usize,
    output: [*]RGB,
    info: *[8]f64,
    linear_gain: bool,
    response: ?*const Response,
    highlight_mode: u8,
    camera_black: f64,
    base_name: ?[*:0]const u8,
    blob: ?[*]const u8,
    blob_len: usize,
    points: ?[*]const u8,
    size: usize,
    import_iso: u16,
    fitted_neutral: bool,
) c_int {
    if (width == 0 or count == 0 or count % width != 0 or count > std.math.maxInt(usize) / @sizeOf(RGB) or stage_id > @backingInt(Stage.colour_tone)) return 4;
    const colour_tone = stage_id == @backingInt(Stage.colour_tone);
    if (colour_tone and (response == null or import_iso != 0)) return 4;
    const stage: Stage = if (colour_tone) .tone else @fromBackingInt(@intCast(stage_id));
    const profile = dcp.parse(bytes[0..len]) catch return 1;
    // With unity AnalogBalance and a constant diagonal CameraCalibration,
    // remove that diagonal before solving for the reference illuminant.
    // In the ForwardMatrix conversion it cancels against the white-balance
    // diagonal. Sensor clipping still uses the original camera neutral.
    const use_calibration = kelvin == 0 and signature != null and
        std.mem.eql(u8, std.mem.span(signature.?), profile.calibration_signature);
    var temperature = kelvin;
    if (use_calibration) {
        var reference: RGB = undefined;
        for (&reference, neutral.*, diagonal.*) |*v, n, factor| {
            if (!std.math.isFinite(factor) or factor <= 0) return 4;
            v.* = n / factor;
        }
        temperature = wb.infer(profile, reference) catch return 3;
    }
    var transform = probe.Transform.init(profile, std.mem.span(model), temperature, neutral.*) catch |err| {
        return if (err == error.WrongModel) 2 else 3;
    };
    if (highlight_mode > @backingInt(Highlights.iphone_plus_one)) return 7;
    const mode: Highlights = @fromBackingInt(highlight_mode);
    const canon_plus_one = mode == .canon_plus_one;
    const is_phone = mode == .iphone or mode == .iphone_plus_one;
    if (is_phone) {
        if (stage != .tone or colour_tone or import_iso != 0) return 7;
        for (wb.iphone_models) |expected| {
            if (std.mem.eql(u8, std.mem.span(model), expected)) break;
        } else return 7;
    }
    if (canon_plus_one and (stage != .tone or colour_tone or import_iso != 0 or
        !std.mem.eql(u8, std.mem.span(model), "Canon EOS 5D Mark IV"))) return 7;
    const ev = (if (canon_plus_one) baseline + 1 else baseline) + profile.exposure_offset;
    if (!std.math.isFinite(ev) or @abs(ev) > 32) return 4;
    // The measured ramp includes the black treatment of the default chart.
    // An explicit profile curve or a different black policy needs its own control.
    if (response) |samples| {
        if (stage != .tone or profile.curve != null or profile.disable_black) return 5;
        if (!validResponse(samples)) return 4;
    }
    if (!std.math.isFinite(camera_black) or camera_black < 0 or (camera_black > 0 and response == null)) return 4;
    const preserve = mode != .none;
    const white = mode == .early_white;
    const recover = mode == .patch_recover or mode == .early_recover or white or canon_plus_one;
    const early = mode == .early or mode == .early_recover or white or canon_plus_one;
    if (preserve and (response == null or ev < 0 or linear_gain)) return 7;
    const look = if (blob) |bytes_look| blk: {
        // A negative offset can precede the Look as a linear gain.
        // The negative-EV tone shoulder is a separate experiment.
        if (response == null or (ev < 0 and !linear_gain) or points == null or base_name == null) return 6;
        const base = std.mem.span(base_name.?);
        if (!std.mem.eql(u8, profile.name, base) and
            !(std.mem.eql(u8, base, "Adobe Standard") and std.mem.eql(u8, profile.name, "Adobe Standard v2"))) return 6;
        var result = enhanced.init(bytes_look[0..blob_len], points.?[0..size]) catch return 6;
        result.mode = switch (mode) {
            .iphone => .iphone,
            .iphone_plus_one => .iphone_plus_one,
            else => .standard,
        };
        break :blk result;
    } else null;
    defer if (look) |l| l.deinit();
    if (import_iso != 0 and (look == null or import_iso == 65535)) return 9;
    const ramp = @exp2(if (linear_gain) ev else @max(0, ev));
    const black = @min(1.0 / 256.0, ramp * camera_black);
    // The 5D IV patch fit describes sensor headroom at baseline. Apply the
    // extra stop to the scene and black point but leave its lookup unchanged.
    const patch_ramp = if (canon_plus_one) ramp * 0.5 else ramp;
    var phone_storage: maps.PhoneLook = undefined;
    const phone = if (is_phone) Phone.init(transform, ramp, profile.look, look, &phone_storage) else null;
    const patch = if (preserve and mode != .fixed and !is_phone) headroom.PatchShoulder.init(transform.neutral, patch_ramp) catch return 8 else null;
    const allocator = std.heap.page_allocator;
    const curve = if (stage == .tone and profile.curve != null)
        curves.Curve.init(allocator, profile.curve.?) catch return 3
    else
        null;
    defer if (curve) |c| c.deinit(allocator);
    const tone = Tone{ .slope = if (linear_gain) 1 else @exp2(@min(0, ev)), .curve = curve };
    info.* = .{
        transform.kelvin,
        transform.share,
        profile.exposure_offset,
        if (profile.map1 != null) 1 else 0,
        if (profile.look != null) 1 else 0,
        if (profile.curve != null) 1 else 0,
        if (use_calibration) 1 else 0,
        black,
    };
    // Reuse the existing clip/matrix/map path with the look deferred.
    transform.look = null;
    if (stage == .matrix) transform.map1 = null;
    // Keep the fully clipped patch on the same camera path as the strip.
    // The spatial term in recoverAt vanishes for a constant field.
    const sensor_white = if (white) blk: {
        const full = headroom.recoverGreen(.{ 1, 1, 1 }, transform.neutral);
        break :blk headroom.develop(transform, full, ramp, profile.look, patch, early) catch return 4;
    } else null;
    const unity = colour_tone and fitted_neutral and !preserve and
        std.mem.eql(f64, &transform.neutral, &RGB{ 1, 1, 1 });
    const fit_patch = colour_tone and fitted_neutral and mode == .early_recover and
        transform.neutral[1] == 1 and @min(transform.neutral[0], transform.neutral[2]) < 1;
    for (input[0..count], output[0..count], 0..) |src, *dst, i| {
        var camera = headroom.unpack(src);
        if (unity) camera = colour_response.balanceHighlights(camera);
        if (recover) {
            const spatial = headroom.recoverAt(input[0..count], width, i, camera, transform.neutral);
            camera = if (fit_patch) colour_response.patchHighlights(camera, transform.neutral, spatial, ramp) else spatial;
        }
        if (phone) |shoulder| {
            dst.* = shoulder.develop(transform, camera, ramp, black, response.?, look) catch return 4;
            for (dst.*) |v| if (!std.math.isFinite(v)) return 4;
            continue;
        }
        var rgb = if (preserve)
            headroom.develop(transform, camera, ramp, profile.look, patch, early) catch return 4
        else blk: {
            const mapped = (transform.stages(camera) catch return 4).mapped;
            break :blk if (stage == .look or stage == .tone) applyGain(mapped, ramp, profile.look) else mapped;
        };
        if (sensor_white) |cast| rgb = headroom.neutralizeWhite(src, rgb, cast);
        if (black > 0) rgb = adjustBlack(rgb, black);
        if (import_iso != 0) {
            // Neighbours must still be in linear ProPhoto when filtering.
            for (rgb) |v| if (!(v >= 0 and v <= 1)) return 4;
            dst.* = rgb;
            continue;
        }
        if (look) |l| rgb = l.map(rgb);
        if (stage == .tone) {
            if (curve != null or (ev < 0 and !linear_gain)) rgb = curves.applyTone(rgb, tone, Tone.evaluate);
            if (response) |samples| {
                rgb = if (colour_tone and fitted_neutral)
                    colour_response.fittedNeutral(rgb, samples, lookup)
                else if (colour_tone)
                    colour_response.apply(rgb, samples, lookup)
                else
                    curves.applyTone(rgb, samples, lookup);
            }
        }
        if (look) |l| rgb = l.finish(rgb);
        for (rgb) |v| if (!std.math.isFinite(v)) return 4;
        dst.* = rgb;
    }
    if (import_iso != 0) {
        const plain = applyImportLook(allocator, output[0..count], width, 0, count, import_iso, look.?, response.?, null) catch return 9;
        allocator.free(plain);
    }
    return 0;
}

test "negative baseline preserves the white endpoint and the hue of the shoulder" {
    const minus = Tone{ .slope = 0.5, .curve = null };
    try std.testing.expectEqual(0.125, minus.evaluate(0.25));
    try std.testing.expectEqual(1.0, minus.evaluate(1));
    try std.testing.expectEqual(0.4375, minus.evaluate(0.625));
    const rgb = curves.applyTone(.{ 0.625, 1, 0.25 }, minus, Tone.evaluate);
    try std.testing.expectEqual(RGB{ 0.5625, 1, 0.125 }, rgb);
}

test "automatic black fades with peak and leaves highlights intact" {
    const black: f64 = 1.0 / 256.0;
    const colour: RGB = .{ 0.125, 0.0625, 0 };
    try std.testing.expectEqual(colour, adjustBlack(colour, 0));
    try std.testing.expectEqual(RGB{ 0.125 - black / 4, 0.0625 - black * 0.875 / 4, 0 }, adjustBlack(colour, black));
    try std.testing.expectEqual(RGB{ 0, 0, 0 }, adjustBlack(.{ 0, 0, 0 }, black));
    try std.testing.expectEqual(RGB{ 0, 0, 0 }, adjustBlack(.{ 0.001, 0.002, 0.001 }, black));
    const highlight: RGB = .{ 0.25, 0.001, 0.01 };
    try std.testing.expectEqual(highlight, adjustBlack(highlight, black));
}

test "iPhone applies black before the response and the optional enhanced Look" {
    var response: Response = undefined;
    sg_fitted_response(&response);
    const pixel: RGB = .{ 0, 0, 0.125 };
    const black: f64 = 1.0 / 256.0;
    const adjusted = pixel[2] - black / 4;
    const phone = Phone{ .shoulder = headroom.PhoneShoulder.init(@splat(1), 1), .step = 1.0 / 65535.0, .shadow = null, .camera_table = null };
    const neutral = try phone.finish(pixel, black, &response, null);
    try std.testing.expectEqual(lookup(&response, adjusted), neutral[2]);

    // Halve saturated blue before the fitted response, then apply
    // an identity point curve in encoded coordinates.
    const endian = @import("builtin").cpu.arch.endian();
    const entries = [_]f32{ 0, 1, 1, 0, 1, 0.5 };
    const points = [_]f32{ 0, 0, 1, 1 };
    const look = enhanced.Look{
        .table = .{ .hues = 1, .sats = 2, .vals = 1, .srgb = false, .bytes = std.mem.sliceAsBytes(&entries), .endian = endian },
        .curve = try curves.Curve.init(std.testing.allocator, .{ .bytes = std.mem.sliceAsBytes(&points), .endian = endian }),
        .mode = .iphone,
    };
    defer look.curve.deinit(std.testing.allocator);
    const color = try phone.finish(pixel, black, &response, look);
    try std.testing.expectApproxEqAbs(lookup(&response, adjusted / 2), color[2], 1e-12);
}

test "iPhone rounds white-normalised codes before the shadow Look and preserves tied channels" {
    const entries = [_]f32{ 0, 1, 1, 0, 1, 1 };
    const table = dcp.Table{
        .hues = 1,
        .sats = 2,
        .vals = 1,
        .srgb = false,
        .bytes = std.mem.sliceAsBytes(&entries),
        .endian = @import("builtin").cpu.arch.endian(),
    };
    const gain = 4.0;
    const phone = Phone{
        .shoulder = headroom.PhoneShoulder.init(@splat(1), gain),
        .step = gain / 65535.0,
        .shadow = table,
        .camera_table = table,
    };
    const raw: RGB = .{ 590 * phone.step, 650.44 * phone.step, 649.65 * phone.step };
    const black = 1.0 / 256.0;
    const actual = try phone.linear(raw, black, null);
    try std.testing.expect(actual[0] < actual[1]);
    try std.testing.expectEqual(actual[1], actual[2]);
    const peak = 650 * phone.step;
    try std.testing.expectApproxEqAbs(peak - (1.2 / 256.0) / (1 + 16 * peak + 256 * peak * peak * peak), actual[1], 1e-12);
    for ([_]f64{ 0, 1e-12, black * 0.75 }) |floor| {
        try std.testing.expectEqual(@as(?Phone.Shadow, null), phone.shadows(raw, floor));
    }
    try std.testing.expect(phone.shadows(.{ 0, raw[1], raw[2] }, black) == null);
    try std.testing.expect(phone.shadows(@splat(phone.shoulder.knee), black) == null);
    var coarse = phone;
    coarse.step = 8192.0 / 65535.0;
    for ([_]f64{ 0.07, 0.1 }) |x| {
        try std.testing.expectEqual(adjustBlack(@splat(x), black), try coarse.linear(@splat(x), black, null));
    }
}
