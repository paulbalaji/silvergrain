//! Sony RAW LCP shading. The XML reader supplies rows sorted by focal
//! length and then APEX aperture, at a single calibrated focus distance.
const std = @import("std");
const Coefficients = [3]f64;
pub const Row = [5]f64;

// All seven ILCE-7M4 conversions reported the same square pixel pitch
// in pixels/cm. Original ARWs omit this tag.
const sensor_mm = 7008.0 * 10 * 32768 / 64449339.0;

const Bracket = struct {
    const Sample = struct { x: f64, values: Coefficients };
    target: f64,
    near: ?Coefficients = null,
    lower: ?Sample = null,
    upper: ?Sample = null,

    fn add(self: *Bracket, x: f64, values: Coefficients) !void {
        if (@abs(x - self.target) <= 1e-6) {
            if (self.near != null) return error.Ambiguous;
            self.near = values;
        } else if (x < self.target) {
            self.lower = .{ .x = x, .values = values };
        } else if (self.upper == null) {
            self.upper = .{ .x = x, .values = values };
        }
    }

    fn result(self: Bracket) !Coefficients {
        if (self.near) |v| return v;
        const a = self.lower orelse return error.Uncalibrated;
        const b = self.upper orelse return error.Uncalibrated;
        const t = (self.target - a.x) / (b.x - a.x);
        var v: Coefficients = undefined;
        for (&v, a.values, b.values) |*out, x, y| out.* = x + t * (y - x);
        return v;
    }
};

pub fn inRange(focal: f64, aperture: f64, zoom: bool) bool {
    const min_aperture: f64 = if (zoom) 4 else 2.5;
    if (!(aperture >= min_aperture and aperture <= 22)) return false;
    return if (zoom) focal >= 24 and focal <= 105 else focal == 50;
}

pub fn interpolate(focal: f64, aperture: f64, zoom: bool, rows: []const Row) ![4]f64 {
    if (!inRange(focal, aperture, zoom)) return error.Uncalibrated;
    const av = 2 * @log2(aperture);
    var lengths = Bracket{ .target = focal };
    var i: usize = 0;
    while (i < rows.len) {
        const length = rows[i][0];
        if (!(length > 0) or (i > 0 and length <= rows[i - 1][0])) return error.InvalidLength;
        var stops = Bracket{ .target = av };
        const start = i;
        while (i < rows.len and rows[i][0] == length) : (i += 1) {
            const row = rows[i];
            for (row) |x| if (!std.math.isFinite(x)) return error.InvalidRow;
            if (i != start and row[1] <= rows[i - 1][1]) return error.Ambiguous;
            try stops.add(row[1], row[2..5].*);
        }
        if (!zoom and (length != focal or stops.near == null)) return error.Uncalibrated;
        try lengths.add(length, try stops.result());
    }
    const a, const b, const c = try lengths.result();
    // The illumination cubic must remain positive and nonincreasing
    // through the corner. Test both ends and any interior derivative peak.
    const end = (18 * 18 + 12 * 12) / (focal * focal);
    const edge = 1 + end * (a + end * (b + end * c));
    if (!(edge >= 0.125 and edge < 1) or a > 0 or a + end * (2 * b + 3 * c * end) > 0)
        return error.InvalidIllumination;
    if (c < 0) {
        const u = -b / (3 * c);
        if (u > 0 and u < end and a + u * (2 * b + 3 * c * u) > 0) return error.InvalidIllumination;
    }
    return .{ focal / sensor_mm, a, b, c };
}

test "interpolate in APEX then millimetres, with no extrapolation or ambiguous calibration" {
    const rows = [_]Row{
        .{ 24, 4, -0.2, 0, 0 }, .{ 24, 6, -0.4, 0, 0 },
        .{ 60, 4, -0.4, 0, 0 }, .{ 60, 6, -0.8, 0, 0 },
    };
    const v = try interpolate(42, @sqrt(32.0), true, &rows);
    try std.testing.expectApproxEqAbs(0.45, -v[1], 1e-13);
    try std.testing.expectEqual(-0.2, (try interpolate(24, 4, true, &rows))[1]);
    try std.testing.expectError(error.Uncalibrated, interpolate(70, 4, true, &rows));
    try std.testing.expectError(error.Uncalibrated, interpolate(24, 16, true, &rows));
    try std.testing.expectError(error.Ambiguous, interpolate(24, 4, true, &.{ rows[0], rows[0] }));
}

test "prime requires exact calibration and nonincreasing illumination" {
    const rows = [_]Row{ .{ 50, 4, -0.5, 0, 0 }, .{ 50, 6, -0.25, 0, 0 } };
    const out = try interpolate(50, 4, false, &rows);
    try std.testing.expectEqual(-0.5, out[1]);
    try std.testing.expectError(error.Uncalibrated, interpolate(50, 5.6, false, &rows));
    try std.testing.expectError(error.InvalidIllumination, interpolate(50, 4, false, &.{.{ 50, 4, -0.12, 1.5, -5 }}));
    try std.testing.expectError(error.InvalidIllumination, interpolate(50, 4, false, &.{.{ 50, 4, -6, 0, 0 }}));
}
