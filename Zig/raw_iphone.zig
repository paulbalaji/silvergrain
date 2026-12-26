//! The linear DNG is already white balanced. Use the embedded reading for
//! the sliders and undo AnalogBalance once when changing the white.
const std = @import("std");
const dng = @import("iphone_dng.zig");
const Pixel = [4]u16;
const Profile = @import("iphone_profile.zig").Profile;
const frame = @import("iphone_frame.zig");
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
    embedded: ?Profile,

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
            .embedded = Profile.init(allocator, bytes, input) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => null,
            },
        };
    }

    pub fn reduced(self: Calibration) !Calibration {
        var copy = self;
        copy.sites = try allocator.dupe(Camera, self.sites);
        errdefer allocator.free(copy.sites);
        if (self.embedded) |profile| copy.embedded = try profile.clone(allocator);
        return copy;
    }

    pub fn deinit(self: Calibration) void {
        allocator.free(self.sites);
        if (self.embedded) |profile| profile.deinit(allocator);
    }

    pub fn import(self: Calibration, camera: []const Camera, output: []Pixel, width: usize, baseline: f64, edits: anytype) c_int {
        const profile = self.embedded orelse return 3;
        const custom: ?[2]f64 = if (edits.custom_white) .{ edits.temperature, edits.tint } else null;
        const m = apple.embeddedMatrix(self.first, self.second, self.analog, custom) catch |err| switch (err) {
            error.InvalidTemperature, error.InvalidNeutral => return 8,
            else => return 4,
        };
        const tone = apple.Tone{ .profile = profile, .m = m, .exposure = @exp2(baseline + edits.exposure_ev) };
        if (width == frame.width and output.len == frame.width * frame.height) {
            for (camera, output) |rgb, *dst| dst[0..3].* = rgb;
            tone.finish(output.ptr) catch return 7;
        } else {
            const preview = Preview{ .camera = camera, .output = output, .width = width, .tone = tone };
            sdr.parallel(&preview, Preview.run) catch return 7;
        }
        return 0;
    }

    pub fn asShot(self: Calibration) ![2]f64 {
        const calibration, const neutral = try apple.embeddedWhite(self.first, self.second, self.analog);
        return wb.asShot(calibration, neutral);
    }

    pub fn captureWhite(self: Calibration, p: @import("dcp.zig").Profile) ![4]f64 {
        const capture = try wb.iphoneNeutral(p, self.model, self.first, self.second, self.analog);
        return [1]f64{capture[0]} ++ try @import("dcp_matrix.zig").cameraWhite(capture[1..4].*);
    }

    pub fn cameraWhite(self: Calibration, p: @import("dcp.zig").Profile, k: f64, tint: f64) ![3]f64 {
        if (p.illuminant1 != 17 or p.illuminant2 != 21 or p.matrix2 == null) return error.UnsupportedProfile;
        var white = try wb.custom(p, k, tint);
        for (&white, self.analog) |*v, gain| v.* *= gain;
        return @import("dcp_matrix.zig").cameraWhite(white);
    }
};

const Preview = struct {
    camera: []const Camera,
    output: []Pixel,
    width: usize,
    tone: apple.Tone,

    fn run(self: *const Preview, index: usize, ok: *bool) void {
        const height = self.camera.len / self.width;
        var y = index;
        while (y < height) : (y += sdr.workers) {
            const sy = (2 * y + 1) * frame.height / (2 * height);
            for (0..self.width) |x| {
                const sx = (2 * x + 1) * frame.width / (2 * self.width);
                const i = y * self.width + x;
                const rgb = self.tone.apply(self.camera[i], sx, sy);
                self.output[i] = scene.proPhotoCodes(rgb) ++ [1]u16{65535};
            }
        }
        ok.* = true;
    }
};
