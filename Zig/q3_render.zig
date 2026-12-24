// Experimental neutral Q3 renderer. The only colour inputs are the camera's
// DNG matrices and as-shot neutral. Output is upright linear ProPhoto RGB.
const std = @import("std");
const mosaic = @import("q3_mosaic.zig");
const bayer = @import("bayer.zig");
const dng = @import("dng_warp.zig");
const warp = @import("warp_probe.zig");
const wb = @import("dcp_neutral.zig");
const curve = @import("dcp_curve.zig");

const Camera = [3]u16;
const RGB = [3]f32;
const Matrix = [9]f64;
const width = mosaic.sensor_width;
const height = mosaic.sensor_height;

// A half stop of midtone lift with the shoulder fixed at twice sensor white.
fn tone(_: void, x: f64) f64 {
    if (x <= 0) return 0;
    if (x >= 2) return 1;
    const v = x * @sqrt(2.0);
    const a = v * @sqrt(v);
    const b = 0.5 - 0.25 * x;
    return a / (a + b * b);
}

fn develop(src: RGB, matrix: *const Matrix) RGB {
    var rgb: [3]f64 = undefined;
    for (&rgb, 0..) |*c, i| {
        const row = matrix[3 * i ..][0..3];
        c.* = @max(0, (row[0] * src[0] + row[1] * src[1] + row[2] * src[2]) / 65535);
    }
    const mapped = curve.applyTone(rgb, {}, tone);
    // A conservative chroma reduction around ProPhoto luminance.
    const y = 0.28804 * mapped[0] + 0.71187 * mapped[1] + 0.00009 * mapped[2];
    var out: RGB = undefined;
    for (&out, mapped) |*c, v| c.* = @floatCast(0.875 * v + 0.125 * y);
    return out;
}

pub fn cameraFrame(allocator: std.mem.Allocator, data: []const u8, rotated: bool, neutral: [3]f64) ![]Camera {
    return decodeFrame(allocator, data, rotated, neutral, bayer.demosaic);
}

pub fn relativeFrame(allocator: std.mem.Allocator, data: []const u8, rotated: bool, neutral: [3]f64) ![]Camera {
    return decodeFrame(allocator, data, rotated, neutral, bayer.q3);
}

// Compute all replacements from the original sites before applying any.
// The closest same-colour sites lie diagonally for green and two steps
// along each axis for red and blue. Skip missing or marked neighbours.
fn repairDefects(allocator: std.mem.Allocator, raw: []u16, stride: usize) !void {
    const Patch = struct { index: usize, value: u16 };
    var patches: std.ArrayList(Patch) = .empty;
    defer patches.deinit(allocator);
    const rows = raw.len / stride;
    for (raw, 0..) |sample, i| {
        if (sample != 0) continue;
        const x = i % stride;
        const y = i / stride;
        const green = (x ^ y) & 1 != 0;
        const offsets: [4][2]isize = if (green)
            .{ .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 }, .{ 1, 1 } }
        else
            .{ .{ -2, 0 }, .{ 2, 0 }, .{ 0, -2 }, .{ 0, 2 } };
        var sum: u32 = 0;
        var count: u32 = 0;
        for (offsets) |offset| {
            const col = @as(isize, @intCast(x)) + offset[0];
            const row = @as(isize, @intCast(y)) + offset[1];
            if (col < 0 or col >= stride or row < 0 or row >= rows) continue;
            const value = raw[@as(usize, @intCast(row)) * stride + @as(usize, @intCast(col))];
            if (value == 0) continue;
            sum += value;
            count += 1;
        }
        if (count == 0) return error.InvalidSample;
        try patches.append(allocator, .{ .index = i, .value = @intCast((sum + count / 2) / count) });
    }
    for (patches.items) |patch| raw[patch.index] = patch.value;
}

fn decodeFrame(allocator: std.mem.Allocator, data: []const u8, rotated: bool, neutral: [3]f64, comptime reconstruct: anytype) ![]Camera {
    const frame = try allocator.alloc(Camera, width * height);
    errdefer allocator.free(frame);
    {
        const raw = try mosaic.decode(allocator, data);
        defer allocator.free(raw);
        if (std.mem.indexOfScalar(u16, raw, 0) != null) {
            // Require the Q3 FixBadPixelsConstant opcode (zero, RGGB).
            _ = try dng.q3Calibration(data);
            try repairDefects(allocator, raw, width);
        }
        try reconstruct(raw, width, height, frame, neutral);
    }
    if (!rotated) return frame;

    // Orientation 8. Rotate after interpolation to retain the Bayer phase.
    const upright = try allocator.alloc(Camera, frame.len);
    for (0..height) |y| for (0..width) |x| {
        upright[(width - 1 - x) * height + y] = frame[y * width + x];
    };
    allocator.free(frame);
    return upright;
}

pub fn warpRows(frame: []const Camera, output: [*]RGB, w: usize, h: usize, geometry: [17]f64, y: usize, rows: usize, bicubic: bool) !void {
    const rotated = h > w;
    // The 4 px left crop becomes a 12 px top margin after rotation.
    const top: usize = if (rotated) width - 4 - h else 4;
    const k = [3][4]f64{ geometry[5..9].*, geometry[9..13].*, geometry[13..17].* };
    if (warp.sg_warp_camera(frame.ptr, if (rotated) height else width, if (rotated) width else height, output, 4, top + y, w, rows, geometry[2] + 4, geometry[3] + @as(f64, @floatFromInt(top)), geometry[4], &k, bicubic, rotated) != 0) return error.InvalidWarp;
}

// The caller supplies a disjoint, tightly packed RGB float output. Width
// and height must match the upright crop. Discard output on failure.
pub export fn sg_q3_render(bytes: [*]const u8, len: usize, output: [*]RGB, w: usize, h: usize) c_int {
    var geometry: [17]f64 = undefined;
    if (!dng.sg_q3_geometry(bytes, len, &geometry)) return 1;
    if (w != @as(usize, @intFromFloat(geometry[0])) or h != @as(usize, @intFromFloat(geometry[1]))) return 2;
    const data = bytes[0..len];
    const calibration = dng.q3Calibration(data) catch return 3;
    const matrix = wb.cameraToProPhoto(calibration.profile, calibration.neutral) catch return 4;
    const rotated = h > w;
    const allocator = std.heap.page_allocator;
    const frame = cameraFrame(allocator, data, rotated, calibration.neutral) catch return 5;
    defer allocator.free(frame);

    warpRows(frame, output, w, h, geometry, 0, h, false) catch return 6;
    for (output[0 .. w * h]) |*pixel| pixel.* = develop(pixel.*, &matrix);
    return 0;
}

test "neutral tone is monotone with black and highlight endpoints" {
    const identity: Matrix = .{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    var last: f32 = 0;
    for (0..1025) |i| {
        const v: f32 = @floatFromInt(i * 128);
        const rgb = develop(@splat(v), &identity);
        try std.testing.expect(rgb[0] >= last and rgb[0] <= 1);
        try std.testing.expectEqual(@as(RGB, @splat(rgb[0])), rgb);
        if (i == 0) try std.testing.expectEqual(0, rgb[0]);
        last = rgb[0];
    }
    try std.testing.expectEqual(1, last);
}

// Export the same sensor-order camera RGB as the profile probe, before
// orientation, cropping or lens correction. Never copy a profile or preview.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const relative = args.len == 4 and std.mem.eql(u8, args[3], "--relative");
    if (args.len != 3 and !relative) return error.ExpectedDngAndNewOutputDirectory;
    const io = init.io;
    const dir = std.Io.Dir.cwd();
    const data = try dir.readFileAlloc(io, args[1], arena, .limited(256 << 20));
    var geometry: [17]f64 = undefined;
    if (!dng.sg_q3_geometry(data.ptr, data.len, &geometry)) return error.UnsupportedDng;
    const calibration = try dng.q3Calibration(data);
    const pixels = if (relative)
        try relativeFrame(std.heap.page_allocator, data, false, calibration.neutral)
    else
        try cameraFrame(std.heap.page_allocator, data, false, calibration.neutral);
    defer std.heap.page_allocator.free(pixels);
    if (@import("builtin").target.cpu.arch.endian() == .big) {
        for (pixels) |*pixel| for (pixel) |*c| {
            c.* = @byteSwap(c.*);
        };
    }
    const meta = try std.json.Stringify.valueAlloc(arena, .{
        .model = "LEICA Q3",
        .orientation = @as(u8, if (geometry[1] > geometry[0]) 8 else 1),
        .width = width,
        .height = height,
        .rawWidth = width,
        .rawHeight = height,
        .left = 0,
        .top = 0,
        .crop = [4]usize{ 4, 4, 9520, 6336 },
        .black = @as([4]u16, @splat(512)),
        .white = 16383,
        .neutral = calibration.neutral,
        .decoder = if (relative) @as([]const u8, "silvergrain-q3-relative") else "silvergrain-q3",
    }, .{});
    try writeFrame(io, dir, args[2], std.mem.sliceAsBytes(pixels), meta);
}

fn writeFrame(io: std.Io, dir: std.Io.Dir, path: []const u8, rgb: []const u8, meta: []const u8) !void {
    try dir.createDir(io, path, .fromMode(0o700));
    errdefer dir.deleteDir(io, path) catch {};
    const out = try dir.openDir(io, path, .{});
    defer out.close(io);
    try writeNew(io, out, "camera.bin", rgb);
    errdefer out.deleteFile(io, "camera.bin") catch {};
    try writeNew(io, out, "meta.json", meta);
}

fn writeNew(io: std.Io, dir: std.Io.Dir, name: []const u8, bytes: []const u8) !void {
    const file = try dir.createFile(io, name, .{ .exclusive = true });
    errdefer dir.deleteFile(io, name) catch {};
    defer file.close(io);
    try file.writeStreamingAll(io, bytes);
}

test "camera export never replaces an existing frame" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writeFrame(t.io, tmp.dir, "frame", "original", "{}");
    try t.expectError(error.PathAlreadyExists, writeFrame(t.io, tmp.dir, "frame", "new", "other"));
    var buf: [32]u8 = undefined;
    try t.expectEqualStrings("original", try tmp.dir.readFile(t.io, "frame/camera.bin", &buf));
    try t.expectEqualStrings("{}", try tmp.dir.readFile(t.io, "frame/meta.json", &buf));
}

test "Q3 zero markers use original same-colour sites before demosaic" {
    var raw = [_]u16{
        0,   100, 0,   300, 10,
        200, 12,  0,   0,   300,
        20,  400, 30,  600, 50,
        500, 24,  700, 49,  600,
    };
    try repairDefects(std.testing.allocator, &raw, 5);
    try std.testing.expectEqualSlices(u16, &.{
        20,  100, 20,  300, 10,
        200, 12,  350, 31,  300,
        20,  400, 30,  600, 50,
        500, 24,  700, 49,  600,
    }, &raw);
}

test "Q3 refuses a zero marker with no usable same-colour neighbour" {
    var raw = [_]u16{ 0, 1, 2, 3 };
    try std.testing.expectError(error.InvalidSample, repairDefects(std.testing.allocator, &raw, 2));
}
