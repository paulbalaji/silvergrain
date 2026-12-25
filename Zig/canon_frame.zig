//! Upright camera RGB for EOS 5D Mark IV SDR comparisons.
const std = @import("std");
const cr2 = @import("cr2_ifd.zig");
const render = @import("cr2_render.zig");
const frame = @import("cr2_frame.zig");
const chroma = @import("camera_chroma.zig");
const detail = @import("canon_sensor_detail.zig");
const shadow = @import("canon_shadow.zig");
const Camera = [3]u16;

// cr2.parse accepts only the original orientation and a quarter turn left.
pub fn dimensions(orientation: u16) [2]usize {
    return if (orientation == 8) .{ cr2.height, cr2.width } else .{ cr2.width, cr2.height };
}

fn crop(active: []const Camera, stride: usize, out: []Camera, width: usize, height: usize, orientation: u16) void {
    for (0..height) |y| {
        const start = (cr2.crop_y + y) * stride + cr2.crop_x;
        const row = active[start..][0..width];
        if (orientation == 8) {
            for (row, 0..) |pixel, x| out[(width - 1 - x) * height + y] = pixel;
        } else {
            @memcpy(out[y * width ..][0..width], row);
        }
    }
}

const Reconstruction = enum { directional, imported, mono_detail, color_detail };

/// Optional second camera estimate for upright ISO 100 imports and controls.
/// The caller owns the active-area allocation when present.
pub const Shadows = struct {
    mono: bool,
    highlights: bool = false,
    weight: f64 = 0,
    storage: ?[]Camera = null,
};

fn uprightFrame(allocator: std.mem.Allocator, input: cr2.Input, mode: Reconstruction, mosaic: ?*detail.Sensor, shadows: ?*Shadows) ![]Camera {
    const active = try allocator.alloc(Camera, cr2.active_width * cr2.active_height);
    var retain = false;
    defer if (!retain) allocator.free(active);
    {
        const sensor = try render.decode(allocator, input);
        defer allocator.free(sensor);
        // Keep the masked columns for optical black and the active margins
        // for reconstruction. The final crop is active-relative.
        const rows = sensor[cr2.top * cr2.sensor_width ..];
        const black = if (mode == .mono_detail)
            try frame.developMono(true, allocator, rows, cr2.sensor_width, cr2.left, active, input.neutral)
        else
            try frame.develop(rows, cr2.sensor_width, cr2.left, active, input.neutral, false);
        // developMono compacts the primary samples into active rows.
        // Copy the final crop in sensor order before freeing the decode.
        if (mosaic) |dst| {
            const start = cr2.crop_y * cr2.active_width + cr2.crop_x;
            dst.black = black;
            detail.capture(dst.raw, rows[start..], cr2.active_width, cr2.width, cr2.height);
        }
        // The directional decoder already checked the four optical black levels.
        if (mode == .color_detail and std.mem.min(u16, &black) < 2047) return error.ExpectedHighPedestal;
        if (shadows) |pair| {
            const upright = try allocator.alloc(Camera, cr2.width * cr2.height);
            errdefer allocator.free(upright);
            crop(active, cr2.active_width, upright, cr2.width, cr2.height, input.orientation);
            pair.weight = shadow.strength(upright, cr2.width, input.neutral);
            if (pair.weight > 0) {
                try frame.interpolate(rows[0..active.len], cr2.active_width, cr2.active_height, active, input.neutral, black, true);
                // Compact the upright crop forward. Each source lies after its
                // destination, so the active buffer can hold the second frame.
                for (0..cr2.height) |y| {
                    const first = (cr2.crop_y + y) * cr2.active_width + cr2.crop_x;
                    for (0..cr2.width) |x| {
                        const i = y * cr2.width + x;
                        active[i] = shadow.combine(upright[i], active[first + x], input.neutral, pair.mono, pair.weight);
                    }
                }
            }
            // A bright import without resolved shadows reuses the directional
            // crop. Retain the active buffer as scratch for its second filter.
            pair.highlights = mode == .imported and pair.weight < 1 and
                @import("canon_mono.zig").needsShoulder(upright, cr2.width, input.neutral);
            if (pair.weight > 0 or pair.highlights) {
                pair.storage = active;
                retain = true;
            }
            return upright;
        }
    }
    const upright = try allocator.alloc(Camera, cr2.width * cr2.height);
    crop(active, cr2.active_width, upright, cr2.width, cr2.height, input.orientation);
    return upright;
}

/// Match the high-pedestal --mono-detail probe before the profile and Look.
pub fn monoFrame(allocator: std.mem.Allocator, input: cr2.Input, mosaic: ?*detail.Sensor) ![]Camera {
    return uprightFrame(allocator, input, .mono_detail, mosaic, null);
}

pub fn cameraFrame(allocator: std.mem.Allocator, input: cr2.Input, imported: bool, color_detail: bool, shadows: ?*Shadows) ![][3]u16 {
    const mode: Reconstruction = if (color_detail) .color_detail else if (imported) .imported else .directional;
    const upright = try uprightFrame(allocator, input, mode, null, shadows);
    if (!imported) return upright;
    // Paired imports need the unfiltered crop for the scene floor.
    // Their caller cross-filters the two estimates separately.
    if (shadows) |pair| {
        if (pair.storage != null) return upright;
    }
    defer allocator.free(upright);

    // The camera filter replicates the edges of the upright crop. The
    // parsed As Shot neutral already has a maximum of one at green.
    const filtered = try allocator.alloc(Camera, upright.len);
    errdefer allocator.free(filtered);
    try chroma.cross(upright, filtered, dimensions(input.orientation)[0], 0, input.neutral, true);
    return filtered;
}

fn checkCrop(orientation: u16, expected: [6]u16) !void {
    var active: [16 * 14]Camera = undefined;
    for (&active, 0..) |*pixel, i| pixel.* = .{ @intCast(i), 1, 2 };
    var out: [6]Camera = undefined;
    crop(&active, 16, &out, 3, 2, orientation);
    for (out, expected) |pixel, value|
        try std.testing.expectEqual(Camera{ value, 1, 2 }, pixel);
}

test "5D Mark IV crop starts at sensor (148, 54) and excludes the active margins" {
    try std.testing.expectEqual([2]usize{ 6720, 4480 }, dimensions(1));
    try std.testing.expectEqual(148, cr2.left + cr2.crop_x);
    try std.testing.expectEqual(54, cr2.top + cr2.crop_y);
    try checkCrop(1, .{ 204, 205, 206, 220, 221, 222 });
}

test "5D Mark IV orientation 8 turns the cropped image counterclockwise" {
    try std.testing.expectEqual([2]usize{ 4480, 6720 }, dimensions(8));
    try checkCrop(8, .{ 206, 222, 205, 221, 204, 220 });
}
