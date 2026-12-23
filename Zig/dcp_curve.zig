//! Optional ProfileToneCurve after the DCP LookTable. See DNG 1.7.1 p. 51,
//! dng_spline_solver and RefBaselineRGBTone in the Adobe DNG SDK.
const std = @import("std");
const dcp = @import("dcp.zig");

const Knot = struct { x: f64, y: f64, second: f64 = 0 };
const RGB = [3]f64;

pub const Curve = struct {
    knots: []Knot,

    /// Build an independent natural cubic spline. The profile bytes may then be released.
    pub fn init(allocator: std.mem.Allocator, raw: dcp.Curve) !Curve {
        try raw.validate();
        const n = raw.count();
        const knots = try allocator.alloc(Knot, n);
        errdefer allocator.free(knots);
        for (knots, 0..) |*knot, i| {
            const x, const y = raw.at(i);
            knot.* = .{ .x = x, .y = y };
        }
        if (n == 2) return .{ .knots = knots };

        // Solve for the interior second derivatives by tridiagonal elimination.
        // Both endpoints have zero curvature. Interval widths can differ.
        const upper = try allocator.alloc(f64, n - 1);
        defer allocator.free(upper);
        upper[0] = 0;
        for (1..n - 1) |i| {
            const a, const b, const c = knots[i - 1 ..][0..3].*;
            const left = b.x - a.x;
            const right = c.x - b.x;
            const delta = (c.y - b.y) / right - (b.y - a.y) / left;
            const pivot = 2 * (left + right) - left * upper[i - 1];
            upper[i] = right / pivot;
            knots[i].second = (6 * delta - left * a.second) / pivot;
        }
        var i = n - 1;
        while (i > 1) {
            i -= 1;
            knots[i].second -= upper[i] * knots[i + 1].second;
        }
        return .{ .knots = knots };
    }

    pub fn deinit(self: Curve, allocator: std.mem.Allocator) void {
        allocator.free(self.knots);
    }

    /// Hold endpoints, including profiles that reach white before x=1.
    /// Preserve any spline overshoot until the output-space conversion.
    pub fn eval(self: Curve, x: f64) f64 {
        var lo: usize = 0;
        var hi = self.knots.len - 1;
        if (x <= self.knots[lo].x) return self.knots[lo].y;
        if (x >= self.knots[hi].x) return self.knots[hi].y;
        while (hi - lo > 1) {
            const mid = lo + (hi - lo) / 2;
            if (x < self.knots[mid].x) hi = mid else lo = mid;
        }
        const a = self.knots[lo];
        const b = self.knots[hi];
        const width = b.x - a.x;
        const t = (x - a.x) / width;
        const s = 1 - t;
        const curvature = (s * s * s - s) * a.second + (t * t * t - t) * b.second;
        return s * a.y + t * b.y + curvature * width * width / 6;
    }

    pub fn apply(self: Curve, rgb: RGB) RGB {
        return applyTone(rgb, self, Curve.eval);
    }
};

/// Apply a composed tone function once to each extreme. Preserve the
/// middle channel's relative position, including ties in any RGB order.
pub fn applyTone(rgb: RGB, context: anytype, comptime evaluate: fn (@TypeOf(context), f64) f64) RGB {
    const lo = @min(rgb[0], rgb[1], rgb[2]);
    const hi = @max(rgb[0], rgb[1], rgb[2]);
    const dark = evaluate(context, lo);
    if (lo == hi) return @splat(dark);
    const light = evaluate(context, hi);
    var result: RGB = undefined;
    for (&result, rgb) |*out, x| {
        out.* = if (x == hi) light else dark + (light - dark) * ((x - lo) / (hi - lo));
    }
    return result;
}

fn fixture(points: []const [2]f32) !Curve {
    return Curve.init(std.testing.allocator, .{
        .bytes = std.mem.sliceAsBytes(points),
        .endian = @import("builtin").cpu.arch.endian(),
    });
}

test "two-point identity and early white endpoint hold" {
    const identity = try fixture(&.{ .{ 0, 0 }, .{ 1, 1 } });
    defer identity.deinit(std.testing.allocator);
    try std.testing.expectEqual(0.75, identity.eval(0.75));
    const early = try fixture(&.{ .{ 0, 0 }, .{ 0.5, 1 } });
    defer early.deinit(std.testing.allocator);
    try std.testing.expectEqual(0.0, early.eval(-1));
    try std.testing.expectEqual(0.5, early.eval(0.25));
    try std.testing.expectEqual(1.0, early.eval(0.75));
    try std.testing.expectError(error.InvalidCurve, fixture(&.{ .{ 0, 0 }, .{ 0, 1 } }));
}

test "nonuniform natural spline matches an independent piecewise polynomial solve" {
    const curve = try fixture(&.{ .{ 0, 0 }, .{ 0.125, 0.375 }, .{ 0.5, 0.625 }, .{ 0.875, 1 } });
    defer curve.deinit(std.testing.allocator);
    // From solving the 12 polynomial coefficients with C1/C2 continuity and natural boundaries.
    try std.testing.expectApproxEqAbs(@as(f64, 0.203125), curve.eval(0.0625), 1e-13);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5601851851851851), curve.eval(0.25), 1e-13);
    try std.testing.expectApproxEqAbs(@as(f64, 0.8379629629629628), curve.eval(0.75), 1e-13);
    try std.testing.expectEqual(0.625, curve.eval(0.5));
    try std.testing.expectEqual(1.0, curve.eval(1));
}

test "RGB tone retains hue in six sectors, ties and neutral pixels" {
    const curve = try fixture(&.{ .{ 0, 0 }, .{ 0.5, 0.75 }, .{ 1, 1 } });
    defer curve.deinit(std.testing.allocator);
    const input = RGB{ 0.25, 0.375, 0.75 };
    const expected = RGB{ 0.421875, 0.546875, 0.921875 };
    for (0..3) |i| {
        for (0..3) |j| {
            if (i == j) continue;
            const k = 3 - i - j;
            try std.testing.expectEqual(RGB{ expected[i], expected[j], expected[k] }, curve.apply(.{ input[i], input[j], input[k] }));
        }
    }
    try std.testing.expectEqual(RGB{ 0.75, 0.75, 0.75 }, curve.apply(@splat(0.5)));
    try std.testing.expectEqual(RGB{ 0.75, 0, 0.75 }, curve.apply(.{ 0.5, 0, 0.5 }));
    try std.testing.expectEqual(RGB{ 1, 0.75, 0.75 }, curve.apply(.{ 1, 0.5, 0.5 }));
}

test "spline overshoot survives and composed tone interpolates the middle channel only once" {
    const curve = try fixture(&.{ .{ 0, 0 }, .{ 0.5, 1 }, .{ 1, 1 } });
    defer curve.deinit(std.testing.allocator);
    try std.testing.expectEqual(1.09375, curve.eval(0.75));
    const composed = struct {
        fn eval(c: Curve, x: f64) f64 {
            return c.eval(x * x);
        }
    };
    // Inputs [0, 0.25, 0.5] map via the extrema to [0, 0.5*f(0.25), f(0.25)].
    const rgb = applyTone(.{ 0, 0.25, 0.5 }, curve, composed.eval);
    try std.testing.expectEqual(RGB{ 0, 0.296875, 0.59375 }, rgb);
}
