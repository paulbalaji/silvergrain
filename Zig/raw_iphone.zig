//! The linear DNG supports two independent profile paths. Only Apple's
//! embedded profile needs the gain map. Both Adobe whites need the DCP.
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
    fn whiteMatrix(self: Calibration, kelvin: f64, tint: f64) !Matrix {
        if (kelvin == 0) return .{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
        const base = try apple.embeddedMatrix(self.first, self.second, self.analog, 0, 0);
        const target = try apple.embeddedMatrix(self.first, self.second, self.analog, kelvin, tint);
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
        if (edits.temperature == 0 and edits.exposure_ev == 0) {
            @memcpy(output, self.embedded);
            return 0;
        }
        const m = self.whiteMatrix(edits.temperature, edits.tint) catch return 8;
        const table = allocator.create([65536]f64) catch return 5;
        defer allocator.destroy(table);
        sdr.decodeTable(table);
        const job = Edit{ .src = self.embedded, .dst = output, .table = table, .m = m, .gain = @exp2(edits.exposure_ev) };
        sdr.parallel(&job, Edit.run) catch return 7;
        return 0;
    }

    pub fn transform(self: Calibration, p: @import("dcp.zig").Profile, edits: anytype) !@import("profile_probe.zig").Transform {
        var white = if (edits.monochrome)
            try wb.iphoneNeutral(p, self.model, self.first, self.second, self.analog)
        else
            try wb.iphoneRoundedNeutral(p, self.model, self.first, self.second, self.analog);
        if (edits.temperature != 0) {
            white[0] = edits.temperature;
            const custom = try wb.custom(p, edits.temperature, edits.tint);
            for (white[1..], custom, self.analog) |*v, channel, gain| v.* = channel * gain;
        }
        return @import("profile_probe.zig").Transform.init(p, self.model, white[0], white[1..4].*);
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
            // A common shoulder preserves hue, fixes black and white and
            // approaches the requested scene gain in the shadows.
            const scale = self.gain / (1 + (self.gain - 1) * @max(rgb[0], rgb[1], rgb[2]));
            for (&rgb) |*v| v.* *= scale;
            const code = scene.proPhotoCodes(rgb);
            out.* = .{ code[0], code[1], code[2], 65535 };
        }
        ok.* = true;
    }
};
