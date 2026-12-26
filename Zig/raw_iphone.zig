//! The linear DNG is already white balanced. Use the embedded reading for
//! the sliders and undo AnalogBalance once when changing the white.
const std = @import("std");
const dng = @import("iphone_dng.zig");
const Pixel = [4]u16;
const Matrix = [9]f64;
const scene = @import("import_scene.zig");
const apple = @import("iphone_import.zig");
const sdr = @import("sdr_profile.zig");
const wb = @import("dcp_neutral.zig");
const Camera = [3]u16;
const allocator = std.heap.page_allocator;

pub const Calibration = struct {
    model: []const u8, // static module name from iphone_dng
    first: [9]f64,
    second: [9]f64,
    analog: [3]f64,
    sites: []const Camera,
    embedded: []Pixel,

    pub fn init(bytes: []const u8, input: *const dng.Input, camera: []const Camera) !Calibration {
        const sites = try sdr.blackSites(allocator, camera, @import("iphone_frame.zig").width);
        errdefer allocator.free(sites);
        return .{
            .model = input.model,
            .first = input.first,
            .second = input.second,
            .analog = input.analog,
            .sites = sites,
            // An unsupported gain map does not invalidate Adobe Standard.
            .embedded = apple.prepared(bytes, input, camera) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => &.{},
            },
        };
    }

    pub fn reduced(self: Calibration, count: usize) !Calibration {
        var copy = self;
        copy.sites = try allocator.dupe(Camera, self.sites);
        errdefer allocator.free(copy.sites);
        if (self.embedded.len != 0) copy.embedded = try allocator.alloc(Pixel, count);
        return copy;
    }

    pub fn deinit(self: Calibration) void {
        allocator.free(self.sites);
        allocator.free(self.embedded);
    }

    // The embedded renderer supplies only an SDR reset. Apply the relative
    // white transform and exposure to its linear ProPhoto result.
    fn whiteMatrix(self: Calibration, edits: anytype) !Matrix {
        if (!edits.custom_white) return .{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
        const base = try apple.embeddedMatrix(self.first, self.second, self.analog, null);
        const target = try apple.embeddedMatrix(self.first, self.second, self.analog, .{ edits.temperature, edits.tint });
        var m: Matrix = undefined;
        for (0..3) |col| {
            var unit: [3]f64 = @splat(0);
            unit[col] = 1;
            const camera = try wb.solveLinear(base, unit);
            for (0..3) |row| {
                const r = target[3 * row ..][0..3];
                m[3 * row + col] = r[0] * camera[0] + r[1] * camera[1] + r[2] * camera[2];
            }
        }
        return m;
    }

    pub fn import(self: Calibration, output: []Pixel, edits: anytype) c_int {
        if (self.embedded.len == 0) return 3;
        const m = self.whiteMatrix(edits) catch |err| switch (err) {
            error.InvalidTemperature, error.InvalidNeutral => return 8,
            else => return 4,
        };
        const job = Edit{ .src = self.embedded, .dst = output, .table = &sdr.tables().decode, .m = m, .gain = @exp2(edits.exposure_ev) };
        sdr.parallel(&job, Edit.run) catch return 7;
        return 0;
    }

    pub fn asShot(self: Calibration, embedded: bool) ![2]f64 {
        const calibration, const neutral = try apple.embeddedWhite(self.first, self.second, self.analog);
        const k, const tint = try wb.asShot(calibration, neutral);
        // The controlled Adobe profiles use 50 K and whole tint units.
        return if (embedded) .{ k, tint } else .{ 50 * @round(k / 50), @round(tint) };
    }

    pub fn cameraWhite(self: Calibration, p: @import("dcp.zig").Profile, k: f64, tint: f64) ![3]f64 {
        if (p.illuminant1 != 17 or p.illuminant2 != 21 or p.matrix2 == null) return error.UnsupportedProfile;
        var white = try wb.custom(p, k, tint);
        for (&white, self.analog) |*v, gain| v.* *= gain;
        return @import("dcp_matrix.zig").cameraWhite(white);
    }
};

const Edit = struct {
    src: []const Pixel,
    dst: []Pixel,
    table: *const [65536]f64,
    m: Matrix,
    gain: f64,

    fn run(self: *const Edit, index: usize, ok: *bool) void {
        const start = index * self.src.len / sdr.workers;
        const end = (index + 1) * self.src.len / sdr.workers;
        for (self.src[start..end], self.dst[start..end]) |pixel, *out| {
            var rgb: [3]f64 = undefined;
            for (&rgb, 0..) |*v, i| {
                const r = self.m[3 * i ..][0..3];
                v.* = std.math.clamp(r[0] * self.table[pixel[0]] + r[1] * self.table[pixel[1]] + r[2] * self.table[pixel[2]], 0, 1);
            }
            // The embedded pixels already include an SDR shoulder. Invert
            // x/(1+x), apply scene gain and reapply the same curve. Cancelling
            // the denominator keeps clipped white finite.
            const scale = self.gain / (1 + (self.gain - 1) * @max(rgb[0], rgb[1], rgb[2]));
            for (&rgb) |*v| v.* *= scale;
            const code = scene.proPhotoCodes(rgb);
            out.* = .{ code[0], code[1], code[2], 65535 };
        }
        ok.* = true;
    }
};
