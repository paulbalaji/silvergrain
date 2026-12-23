// Standalone diagnostic for unbalanced, demosaiced camera RGB. This deliberately
// stops before exposure, tone reproduction and any separate XMP creative look.
const std = @import("std");
const dcp = @import("dcp.zig");
const matrix = @import("dcp_matrix.zig");
const maps = @import("dcp_map.zig");
const RGB = [3]f64;

fn temperature(code: ?u16) !f64 {
    return switch (code orelse return error.MissingLight) {
        17 => 2856, // Standard A
        20 => 5503, // D55
        21 => 6504, // D65
        22 => 7504, // D75
        23 => 5003, // D50
        else => error.UnsupportedLight,
    };
}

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

const Transform = struct {
    first: [9]f64,
    second: [9]f64,
    share: f64,
    neutral: RGB,
    map1: ?dcp.Table,
    map2: ?dcp.Table,
    look: ?dcp.Table,

    fn init(p: dcp.Profile, model: []const u8, kelvin: f64, neutral: RGB) !Transform {
        if (model.len == 0 or !std.ascii.eqlIgnoreCase(p.model, model)) return error.WrongModel;
        if (!std.math.isFinite(kelvin) or kelvin <= 0) return error.InvalidTemperature;
        const a = p.forward1 orelse return error.MissingForward;
        const dual = p.matrix2 != null;
        if (dual != (p.forward2 != null) or ((dual and p.map1 != null) != (p.map2 != null))) return error.IncompletePair;
        return .{
            .first = try normalized(a),
            .second = try normalized(p.forward2 orelse a),
            .share = if (dual) try matrix.weight(try temperature(p.illuminant1), try temperature(p.illuminant2), kelvin) else 1,
            .neutral = neutral,
            .map1 = p.map1,
            .map2 = p.map2,
            .look = p.look,
        };
    }

    const Stages = struct { linear: RGB, mapped: RGB, looked: RGB };
    fn stages(self: *const Transform, camera: RGB) !Stages {
        // Clip each sensor channel at its neutral before the matrix mixes channels.
        const peak = @max(self.neutral[0], self.neutral[1], self.neutral[2]);
        var clipped = camera;
        for (&clipped, self.neutral) |*c, n| c.* = @min(c.*, n / peak);
        var linear = try matrix.convert(self.first, self.second, self.share, self.neutral, clipped);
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
