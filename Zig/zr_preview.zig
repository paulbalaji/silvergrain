//! Offline Nikon ZR Adobe Color import preview at ISO 100. Keep the
//! full camera reconstruction and lens correction, then reduce before
//! highlight recovery, the profile and the Look.
const std = @import("std");
const zr = @import("zr_correct.zig");
const crop = @import("zr_frame.zig").crop;
const profile = @import("profile_render.zig");
const sdr = @import("sdr_profile.zig");

const Camera = [3]u16;
const Pixel = [4]u16;
const width = 2048;
const height = 1366;
const area = crop[2] * crop[3];

// Each output interval covers just under three source pixels. Measure
// overlaps in units of 1/target so the two axes need only one division.
const Axis = struct {
    first: usize,
    weights: [4]u32,

    fn init(i: usize, comptime source: usize, comptime target: usize) Axis {
        const low = i * source % target;
        var weights: [4]u32 = undefined;
        for (&weights, 0..) |*weight, k| {
            weight.* = @intCast(@min(low + source, (k + 1) * target) -| @max(low, k * target));
        }
        return .{ .first = i * source / target, .weights = weights };
    }
};

fn average(sum: u64) u16 {
    const whole = sum / area;
    const twice = 2 * (sum % area);
    return @intCast(whole + @intFromBool(twice > area or (twice == area and whole & 1 == 1)));
}

fn sample(src: []const Camera, stride: usize, col: Axis, row: Axis) Camera {
    // The weighted sum can reach 6048 × 4032 × 65535. Round to even
    // only after accumulating the complete two-dimensional footprint.
    var sum: [3]u64 = @splat(0);
    for (row.weights, 0..) |wy, y| {
        if (wy == 0) continue;
        for (col.weights, 0..) |wx, x| {
            if (wx == 0) continue;
            const pixel = src[(row.first + y) * stride + col.first + x];
            const weight: u64 = wx * wy;
            inline for (0..3) |c| sum[c] += weight * pixel[c];
        }
    }
    return .{ average(sum[0]), average(sum[1]), average(sum[2]) };
}

fn reduce(src: []const Camera, dst: []Camera) void {
    var columns: [width]Axis = undefined;
    for (&columns, 0..) |*col, x| col.* = Axis.init(x, crop[2], width);
    for (0..height) |y| {
        const row = Axis.init(y, crop[3], height);
        for (columns, dst[y * width ..][0..width]) |col, *pixel| {
            pixel.* = sample(src, crop[2], col, row);
        }
    }
}

export fn sg_zr_preview(bytes: [*]const u8, len: usize, dcp: [*]const u8, dcp_len: usize, rgba: [*]Pixel, w: usize, h: usize, table: [*]const u8, table_len: usize, points: [*]const u8, points_len: usize) c_int {
    if (w != width or h != height) return 2;
    if (table_len == 0 or points_len == 0) return 8;
    const input = zr.parse(bytes[0..len]) catch return 1;
    const iso = @import("dng_warp.zig").importIso(input.root) catch return 9;
    if (iso != 100) return 9;
    const p = @import("dcp.zig").parse(dcp[0..dcp_len]) catch return 4;
    const ev = 0.25 + p.exposure_offset;
    if (!sdr.supportsLook(p.name) or p.curve != null or p.disable_black or !(ev >= 0 and ev <= 32)) return 4;
    const transform = @import("profile_probe.zig").Transform.init(p, "Nikon ZR", 0, input.neutral) catch return 4;
    const ramp = @exp2(ev);
    const patch = @import("profile_headroom.zig").PatchShoulder.init(transform.neutral, ramp) catch return 4;
    const look = @import("enhanced_profile.zig").init(table[0..table_len], points[0..points_len]) catch return 8;
    defer look.deinit();

    const allocator = std.heap.page_allocator;
    const camera = allocator.alloc(Camera, w * h) catch return 5;
    defer allocator.free(camera);
    {
        const full = zr.cameraFrame(allocator, input, .local) catch |err| return if (err == error.OutOfMemory) 5 else 1;
        defer allocator.free(full);
        reduce(full, camera);
    }
    const black = sdr.estimateBlack(allocator, camera, w, transform.neutral) catch return 6;
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    // Keep the import black adjustment and ordinary Look. Native-scale
    // sharpening and texture filters do not apply to the pooled samples.
    const job = sdr.Render{
        .response = &response,
        .camera = camera,
        .rgba = rgba[0 .. w * h],
        .width = w,
        .ramp = ramp,
        .sensor = .{ .zr = patch },
        .look = look,
        .transform = transform,
        .treatment = .prophoto,
        .black = @min(1.0 / 256.0, black * 0.5 * ramp),
    };
    job.render() catch return 7;
    return 0;
}

test "ZR area preview preserves constant RGB and ends at the last crop pixel" {
    const flat = Camera{ 0, 17293, 65535 };
    var patch: [16]Camera = @splat(flat);
    const col = Axis.init(1, crop[2], width);
    const row = Axis.init(1, crop[3], height);
    try std.testing.expectEqual(flat, sample(&patch, 4, .{ .first = 0, .weights = col.weights }, .{ .first = 0, .weights = row.weights }));

    var last_x = Axis.init(width - 1, crop[2], width);
    var last_y = Axis.init(height - 1, crop[3], height);
    try std.testing.expectEqual(crop[2] - 3, last_x.first);
    try std.testing.expectEqual(crop[3] - 3, last_y.first);
    last_x.first = 0;
    last_y.first = 0;
    patch = @splat(@splat(0));
    patch[8] = flat;
    const end = sample(patch[0..9], 3, last_x, last_y);
    try std.testing.expectEqual(average(@as(u64, width * height) * 65535), end[2]);
    patch[8] = @splat(0);
    patch[0] = flat;
    try std.testing.expectEqual(end, sample(patch[0..9], 3, Axis.init(0, crop[2], width), Axis.init(0, crop[3], height)));
}

test "ZR preview rounds exact halves to the even camera code" {
    try std.testing.expectEqual(0, average(area / 2));
    try std.testing.expectEqual(2, average(area + area / 2));
    try std.testing.expectEqual(2, average(2 * area + area / 2));
    try std.testing.expectEqual(65534, average(65534 * area + area / 2));
    try std.testing.expectEqual(65535, average(65534 * area + area / 2 + 1));
}

test "ZR preview rejects swapped dimensions, missing Look and invalid NEF before writing" {
    var out = [_]Pixel{@splat(1234)};
    try std.testing.expectEqual(2, sg_zr_preview("", 0, "", 0, &out, height, width, "", 0, "", 0));
    try std.testing.expectEqual(8, sg_zr_preview("", 0, "", 0, &out, width, height, "", 0, "", 0));
    try std.testing.expectEqual(1, sg_zr_preview("", 0, "", 0, &out, width, height, "x", 1, "x", 1));
    try std.testing.expectEqual(@as(Pixel, @splat(1234)), out[0]);
}
