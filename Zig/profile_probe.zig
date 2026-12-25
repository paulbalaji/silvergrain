// Standalone diagnostic for unbalanced, demosaiced camera RGB. This deliberately
// stops before exposure, tone reproduction and any separate XMP creative look.
const std = @import("std");
const dcp = @import("dcp.zig");
const matrix = @import("dcp_matrix.zig");
const maps = @import("dcp_map.zig");
const wb = @import("dcp_neutral.zig");
pub const RGB = [3]f64;

// Each forward matrix must take camera white to PCS D50 before interpolation.
// The white point here matches the XYZ/ProPhoto conversion in dcp_matrix.zig.
fn normalized(m: [9]f64) ![9]f64 {
    var result = m;
    for ([_]f64{ 0.9642956764295676, 1, 0.8251046025104602 }, 0..) |white, row| {
        const i = row * 3;
        const sum = m[i] + m[i + 1] + m[i + 2];
        if (sum <= 0 or !std.math.isFinite(sum)) return error.InvalidMatrix;
        for (result[i..][0..3]) |*c| c.* *= white / sum;
    }
    return result;
}

pub const Transform = struct {
    kelvin: f64,
    forward: [9]f64,
    share: f64,
    neutral: RGB,
    map1: ?dcp.Table,
    map2: ?dcp.Table,
    look: ?dcp.Table,

    /// Zero infers the illuminant from the camera neutral. An explicit
    /// temperature selects calibration weights without changing white balance.
    pub fn init(p: dcp.Profile, model: []const u8, kelvin: f64, neutral: RGB) !Transform {
        if (model.len == 0 or !std.ascii.eqlIgnoreCase(p.model, model)) return error.WrongModel;
        if (!std.math.isFinite(kelvin) or kelvin < 0) return error.InvalidTemperature;
        const a = p.forward1 orelse return error.MissingForward;
        const dual = p.matrix2 != null;
        if (dual != (p.forward2 != null) or ((dual and p.map1 != null) != (p.map2 != null))) return error.IncompletePair;
        const resolved = if (kelvin == 0) try wb.infer(p, neutral) else kelvin;
        const first = try normalized(a);
        const second = try normalized(p.forward2 orelse a);
        const share = try wb.weight(p, resolved);
        return .{
            .kelvin = resolved,
            .forward = try matrix.interpolateForward(first, second, share),
            .share = share,
            .neutral = try matrix.cameraWhite(neutral),
            .map1 = p.map1,
            .map2 = p.map2,
            .look = p.look,
        };
    }

    pub const Stages = struct { linear: RGB, mapped: RGB, looked: RGB };
    pub fn stages(self: *const Transform, camera: RGB) !Stages {
        // Clip each sensor channel at its neutral before the matrix mixes channels.
        var clipped = camera;
        for (&clipped, self.neutral) |*c, n| c.* = @min(c.*, n);
        var linear = try matrix.applyForward(self.forward, self.neutral, clipped);
        for (&linear) |*c| c.* = std.math.clamp(c.*, 0, 1);
        const mapped = if (self.map1) |a| maps.applyDual(a, self.map2 orelse a, self.share, linear) else linear;
        const looked = if (self.look) |t| maps.apply(t, mapped) else mapped;
        return .{ .linear = linear, .mapped = mapped, .looked = looked };
    }
};

fn changed(a: RGB, b: RGB) bool {
    for (a, b) |x, y| if (@abs(x - y) > 1e-7) return true;
    return false;
}

// Both RGBX inputs have already passed the same measured-site check. Blending
// in camera space preserves their common samples and leaves the fourth slot alone.
export fn sg_blend_dht(dht: [*][4]u16, secondary: [*]const [4]u16, pixels: usize, green: bool) void {
    for (dht[0..pixels], secondary[0..pixels]) |*dst, src| {
        inline for (0..3) |c| {
            const w: u32 = if (green and c == 1) 3 else 1;
            dst[c] = @intCast(((8 - w) * dst[c] + w * src[c] + 4) / 8);
        }
    }
}

test "one eighth secondary weight rounds RGB without overflow or touching the fourth slot" {
    var dht = [_][4]u16{ .{ 0, 65535, 42, 123 }, .{ 65535, 0, 0, 456 } };
    const secondary = [_][4]u16{ .{ 65535, 65535, 42, 0 }, .{ 0, 3, 4, 0 } };
    sg_blend_dht(&dht, &secondary, dht.len, false);
    try std.testing.expectEqual([4]u16{ 8192, 65535, 42, 123 }, dht[0]);
    try std.testing.expectEqual([4]u16{ 57343, 0, 1, 456 }, dht[1]);
}

test "heavier secondary green changes only missing green and rounds in both directions" {
    var dht = [_][4]u16{ .{ 42, 0, 0, 1 }, .{ 65535, 65535, 3, 2 }, .{ 0, 313, 0, 3 } };
    const secondary = [_][4]u16{ .{ 42, 65535, 65535, 0 }, .{ 0, 0, 3, 0 }, .{ 4, 313, 3, 0 } };
    sg_blend_dht(&dht, &secondary, dht.len, true);
    try std.testing.expectEqual([4]u16{ 42, 24576, 8192, 1 }, dht[0]);
    try std.testing.expectEqual([4]u16{ 57343, 40959, 3, 2 }, dht[1]);
    try std.testing.expectEqual([4]u16{ 1, 313, 0, 3 }, dht[2]);
}

export fn sg_dcp_probe(bytes: [*]const u8, len: usize, model: [*:0]const u8, kelvin: f64, neutral: *const RGB, rgb: [*]const u16, pixels: usize, stats: *[4]f64) c_int {
    if (pixels == 0 or pixels > std.math.maxInt(usize) / 8) return 4;
    const profile = dcp.parse(bytes[0..len]) catch return 1;
    const transform = Transform.init(profile, std.mem.span(model), kelvin, neutral.*) catch |err| return switch (err) {
        error.WrongModel => 2,
        error.InvalidTemperature => 4,
        else => 3,
    };
    const stride = 1 + (pixels - 1) / 65536;
    stats.* = @splat(0);
    var i: usize = 0;
    while (i < pixels) : (i += stride) {
        var camera: RGB = undefined;
        for (&camera, 0..) |*c, j| c.* = @as(f64, @floatFromInt(rgb[i * 4 + j])) / 65535;
        const sample = transform.stages(camera) catch return 4;
        stats[0] += 1;
        if (changed(sample.linear, sample.mapped)) stats[1] += 1;
        if (changed(sample.mapped, sample.looked)) stats[2] += 1;
        for (sample.linear, sample.looked) |a, b| stats[3] += @abs(a - b);
    }
    stats[3] /= stats[0] * 3;
    return 0;
}

test "probe matches exact camera identity and requires complete forward matrices" {
    const identity = [9]f64{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    const white: RGB = @splat(1);
    var p = dcp.Profile{ .model = "Example 2", .forward1 = identity, .matrix1 = identity };
    try std.testing.expectError(error.WrongModel, Transform.init(p, "Example", 5000, white));
    const t = try Transform.init(p, "EXAMPLE 2", 5000, white);
    const sample = try t.stages(.{ 0.3, 0.4, 0.1 });
    try std.testing.expectEqual(sample.linear, sample.looked);
    const mixed = [9]f64{ 1, 1, 0, 0, 2, 1, 0, 0, 4 };
    p.forward1 = mixed;
    const coloured = try Transform.init(p, p.model, 5000, .{ 0.4, 1, 0.25 });
    const full = try coloured.stages(white);
    for (full.linear) |v| try std.testing.expectApproxEqAbs(@as(f64, 1), v, 1e-10);
    const limited = try coloured.stages(.{ 0.4, 0.25, 0.25 });
    const highlight = try coloured.stages(.{ 1, 0.25, 1 });
    try std.testing.expectEqual(limited, highlight);
    p.matrix2 = identity;
    try std.testing.expectError(error.IncompletePair, Transform.init(p, p.model, 5000, white));
    p.forward2 = identity;
    p.illuminant1 = 17;
    p.illuminant2 = 21;
    const warm = try Transform.init(p, p.model, 2500, white);
    try std.testing.expectEqual(1.0, warm.share);
    const cool = try Transform.init(p, p.model, 7000, white);
    try std.testing.expectEqual(0.0, cool.share);
}

test "frame matrix matches per-sample conversion with unequal row sums and bounded white" {
    const first = [9]f64{ 2, 1, 0, 0, 1, 0, 0, 0, 4 };
    const second = [9]f64{ 0, 1, 1, 0, 4, 1, 1, 0, 0 };
    const p = dcp.Profile{
        .model = "Dual",
        .matrix1 = first,
        .matrix2 = second,
        .forward1 = first,
        .forward2 = second,
        .illuminant1 = 17,
        .illuminant2 = 21,
    };
    const neutral = RGB{ 0.0002, 2, 1 };
    const t = try Transform.init(p, p.model, 4700, neutral);
    const a = try normalized(first);
    const b = try normalized(second);
    const share = try matrix.weight(2856, 6504, 4700);
    const clipped = RGB{ 0.001, 0.25, 0.5 };
    var expected = try matrix.convert(a, b, share, neutral, clipped);
    for (&expected) |*c| c.* = std.math.clamp(c.*, 0, 1);
    try std.testing.expectEqual(expected, (try t.stages(.{ 0.5, 0.25, 1 })).linear);
    const signed = RGB{ -0.0005, 1.25, 0.75 };
    try std.testing.expectEqual(try matrix.convert(a, b, share, neutral, signed), try matrix.applyForward(t.forward, t.neutral, signed));
}

test "zero Kelvin infers D65 from neutral while explicit Kelvin only controls the blend" {
    const identity = [9]f64{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    var p = dcp.Profile{ .model = "XYZ", .matrix1 = identity, .forward1 = identity };
    const d65 = RGB{ 0.3127, 0.3290, 0.3583 };
    const single = try Transform.init(p, p.model, 0, d65);
    try std.testing.expectApproxEqAbs(@as(f64, 6504), single.kelvin, 5);
    try std.testing.expectEqual(1.0, single.share);
    p.matrix2 = identity;
    p.forward2 = .{ 0, 0, 1, 0, 1, 0, 1, 0, 0 };
    p.illuminant1 = 17;
    p.illuminant2 = 21;
    const auto = try Transform.init(p, p.model, 0, d65);
    const warm = try Transform.init(p, p.model, 2856, d65);
    try std.testing.expectApproxEqAbs(@as(f64, 6504), auto.kelvin, 5);
    try std.testing.expect(auto.share < 0.001);
    try std.testing.expectEqual(2856.0, warm.kelvin);
    try std.testing.expectEqual(1.0, warm.share);
    try std.testing.expectEqual(auto.neutral, warm.neutral);
    const red = RGB{ 0.5, 0, 0 };
    try std.testing.expect((try auto.stages(red)).linear[2] > 0.5);
    try std.testing.expectEqual(@as(f64, 0), (try warm.stages(red)).linear[2]);
    try std.testing.expectError(error.InvalidTemperature, Transform.init(p, p.model, -1, d65));
}

const bayer = @import("bayer.zig");

// The caller verifies the native layout and every scaled photosite.
// Keep LibRaw's exact measured values (truncated, not rounded) and fourth slot.
export fn sg_zr_directional(raw: [*]const u16, dst: [*][4]u16, neutral: *const [3]f64) bool {
    return fillDirectional(.{bayer.zr}, raw[0 .. 6064 * 4040], 6064, dst, neutral.*);
}

// The two estimates err in different directions on fine textures.
// Average in camera codes before orientation, warp, shading or tone.
export fn sg_zr_relative(raw: [*]const u16, dst: [*][4]u16, neutral: *const [3]f64) bool {
    return fillDirectional(.{ bayer.zr, bayer.zrRelative }, raw[0 .. 6064 * 4040], 6064, dst, neutral.*);
}

// The standalone LibRaw comparator admits only the original 64/16314 layout.
fn gr3Probe(raw: []const u16, width: usize, height: usize, out: [][3]u16, neutral: RGB) !void {
    return bayer.gr3(raw, width, height, out, neutral, 64, 16314);
}

// The Ricoh active area starts inside a padded row. Bound over-white codes
// for interpolation only, leaving the original mosaic and measured RGB intact.
export fn sg_gr3_directional(raw: [*]const u16, dst: [*][4]u16, neutral: *const [3]f64) bool {
    const width = 6020;
    const height = 4024;
    const stride = 6112;
    const allocator = std.heap.page_allocator;
    const active = allocator.alloc(u16, width * height) catch return false;
    defer allocator.free(active);
    for (0..height) |y| {
        const row = raw[(y + 28) * stride + 58 ..][0..width];
        for (active[y * width ..][0..width], row) |*out, sample| {
            if (sample == 0 or sample > 16383) return false;
            out.* = @min(sample, 16314);
        }
    }
    return fillDirectional(.{gr3Probe}, active, width, dst, neutral.*);
}

export fn sg_a7iv_directional(raw: [*]const u16, dst: [*][4]u16, neutral: *const [3]f64) bool {
    return arw2Directional(raw[0 .. 7040 * 4688], 7040, 7028, dst, neutral.*);
}

// ARW2 decoding can exceed sensor white. Clip only the active interpolation
// copy. The 512-black RGGB filter rejects zero markers in this copy.
fn arw2Directional(raw: []const u16, stride: usize, width: usize, dst: [*][4]u16, neutral: RGB) bool {
    const height = raw.len / stride;
    const allocator = std.heap.page_allocator;
    const active = allocator.alloc(u16, width * height) catch return false;
    defer allocator.free(active);
    for (0..height) |y| {
        const row = raw[y * stride ..][0..width];
        for (active[y * width ..][0..width], row) |*out, sample| out.* = @min(sample, 16383);
    }
    return fillDirectional(.{bayer.demosaic}, active, width, dst, neutral);
}

test "ARW2 skips padding, clips over-white codes only for interpolation and rejects active zeros" {
    var raw = [_]u16{ 16628, 1000, 0, 2000, 65535, 0 };
    const original = raw;
    const neutral = RGB{ 0.5, 1, 0.6 };
    var dst: [4][4]u16 = @splat(.{ 1, 2, 3, 4 });
    var control = dst;
    try std.testing.expect(arw2Directional(&raw, 3, 2, &dst, neutral));
    try std.testing.expect(fillDirectional(.{bayer.demosaic}, &.{ 16383, 1000, 2000, 16383 }, 2, &control, neutral));
    try std.testing.expectEqual(original, raw);
    try std.testing.expectEqual(control, dst);
    for (dst, [_]usize{ 0, 1, 1, 2 }) |pixel, c| {
        try std.testing.expectEqual(c + 1, pixel[c]);
        try std.testing.expectEqual(4, pixel[3]);
    }
    raw[3] = 0;
    try std.testing.expect(!arw2Directional(&raw, 3, 2, &dst, neutral));
    try std.testing.expectEqual(control, dst);
}

fn fillDirectional(comptime methods: anytype, raw: []const u16, width: usize, dst: [*][4]u16, neutral: [3]f64) bool {
    const count = raw.len;
    const allocator = std.heap.page_allocator;
    const rgb = allocator.alloc([3]u16, count) catch return false;
    defer allocator.free(rgb);
    // Reuse the same RGB buffer for a second estimate. LibRaw owns
    // the measured channel and fourth slot throughout both passes.
    comptime std.debug.assert(methods.len == 1 or methods.len == 2);
    inline for (methods, 0..) |interpolate, pass| {
        interpolate(raw, width, count / width, rgb, neutral) catch return false;
        for (rgb, dst[0..count], 0..) |pixel, *out, i| {
            const measured = (i & 1) + ((i / width) & 1);
            inline for (0..3) |c| {
                if (measured != c) {
                    out[c] = if (pass == 0) pixel[c] else @intCast((@as(u32, out[c]) + pixel[c] + 1) / 2);
                }
            }
        }
    }
    return true;
}

test "ZR averages only missing sites, rounds half up and preserves LibRaw slots" {
    var raw: [12 * 8]u16 = undefined;
    for (&raw, 0..) |*sample, i| sample.* = @intCast(1008 + (937 * i) % 15376);
    const neutral = RGB{ 0.55, 1, 0.72 };
    var a: [raw.len][3]u16 = undefined;
    var b: [raw.len][3]u16 = undefined;
    try bayer.zr(&raw, 12, 8, &a, neutral);
    try bayer.zrRelative(&raw, 12, 8, &b, neutral);
    var dst: [raw.len][4]u16 = @splat(.{ 1, 2, 3, 4 });
    try std.testing.expect(fillDirectional(.{ bayer.zr, bayer.zrRelative }, &raw, 12, &dst, neutral));
    var different = false;
    for (dst, 0..) |out, i| {
        const measured = (i & 1) + ((i / 12) & 1);
        for (0..4) |c| {
            if (c == measured or c == 3) {
                try std.testing.expectEqual(@as(u16, @intCast(c + 1)), out[c]);
            } else {
                const sum = @as(u32, a[i][c]) + b[i][c];
                try std.testing.expectEqual((sum + 1) / 2, @as(u32, out[c]));
                if (a[i][c] != b[i][c]) different = true;
            }
        }
    }
    try std.testing.expect(different);
}
