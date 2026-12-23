// Offline SDR reference, starting with demosaiced camera samples.
const std = @import("std");
const dcp = @import("dcp.zig");
const probe = @import("profile_probe.zig");
const maps = @import("dcp_map.zig");
const curves = @import("dcp_curve.zig");
const RGB = probe.RGB;
const wb = @import("dcp_neutral.zig");
const Stage = enum(u8) { matrix, map, look, tone };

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
    output: [*]RGB,
    info: *[7]f64,
) c_int {
    if (count == 0 or count > std.math.maxInt(usize) / @sizeOf(RGB) or stage_id > @backingInt(Stage.tone)) return 4;
    const stage: Stage = @fromBackingInt(@intCast(stage_id));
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
    const ev = baseline + profile.exposure_offset;
    if (!std.math.isFinite(ev) or @abs(ev) > 32) return 4;
    const ramp = @exp2(@max(0, ev));
    const allocator = std.heap.page_allocator;
    const curve = if (stage == .tone and profile.curve != null)
        curves.Curve.init(allocator, profile.curve.?) catch return 3
    else
        null;
    defer if (curve) |c| c.deinit(allocator);
    const tone = Tone{ .slope = @exp2(@min(0, ev)), .curve = curve };
    info.* = .{
        transform.kelvin,
        transform.share,
        profile.exposure_offset,
        if (profile.map1 != null) 1 else 0,
        if (profile.look != null) 1 else 0,
        if (profile.curve != null) 1 else 0,
        if (use_calibration) 1 else 0,
    };
    // Reuse the existing clip/matrix/map path with the look deferred.
    transform.look = null;
    if (stage == .matrix) transform.map1 = null;
    for (input[0..count], output[0..count]) |src, *dst| {
        var camera: RGB = undefined;
        for (&camera, src) |*v, sample| v.* = @as(f64, @floatFromInt(sample)) / 65535;
        const stages = transform.stages(camera) catch return 4;
        var rgb = stages.mapped;
        if (stage == .look or stage == .tone) {
            for (&rgb) |*v| v.* = @min(1, v.* * ramp);
            if (profile.look) |table| rgb = maps.apply(table, rgb);
        }
        if (stage == .tone and (curve != null or ev < 0)) rgb = curves.applyTone(rgb, tone, Tone.evaluate);
        for (rgb) |v| if (!std.math.isFinite(v)) return 4;
        dst.* = rgb;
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
