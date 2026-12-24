// Offline 5D Mark IV probe. Reconstruct only the primary sensor image.
const std = @import("std");
const cr2 = @import("cr2_ifd.zig");
const jpeg = @import("cr2_jpeg.zig");
const frame = @import("cr2_frame.zig");
const output = @import("camera_export.zig");

fn unslice(scan: []const u16, sensor: []u16, half: usize) void {
    // The two equal-width strips are stored left then right. The lossless
    // predictor resets by JPEG row, not by sensor row. Decode it first.
    const mid = scan.len / 2;
    for (0..mid / half) |y| {
        const x = y * half;
        @memcpy(sensor[2 * x ..][0..half], scan[x..][0..half]);
        @memcpy(sensor[2 * x + half ..][0..half], scan[mid + x ..][0..half]);
    }
}

pub fn decode(allocator: std.mem.Allocator, input: cr2.Input) ![]u16 {
    const size = cr2.sensor_width * cr2.sensor_height;
    const scan = try allocator.alloc(u16, size);
    defer allocator.free(scan);
    try jpeg.decode(input.payload, scan);
    const sensor = try allocator.alloc(u16, size);
    unslice(scan, sensor, cr2.slice_width);
    return sensor;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const relative = args.len == 4 and std.mem.eql(u8, args[3], "--relative");
    const detail = args.len == 4 and std.mem.eql(u8, args[3], "--mono-detail");
    const mono = detail or args.len == 4 and std.mem.eql(u8, args[3], "--mono-noise");
    if (args.len != 3 and !relative and !mono) return error.ExpectedCr2AndNewOutputDirectory;
    const io = init.io;
    const dir = std.Io.Dir.cwd();
    const allocator = std.heap.page_allocator;
    const bytes = try dir.readFileAlloc(io, args[1], allocator, .limited(256 << 20));
    defer allocator.free(bytes);
    const input = try cr2.parse(bytes);
    const sensor = try decode(allocator, input);
    defer allocator.free(sensor);
    const pixels = try allocator.alloc([3]u16, cr2.active_width * cr2.active_height);
    defer allocator.free(pixels);
    const rows = sensor[cr2.top * cr2.sensor_width ..];
    const black = if (mono)
        try frame.developMono(detail, allocator, rows, cr2.sensor_width, cr2.left, pixels, input.neutral)
    else
        try frame.develop(rows, cr2.sensor_width, cr2.left, pixels, input.neutral, relative);
    const meta = try std.json.Stringify.valueAlloc(arena, .{
        .model = "Canon EOS 5D Mark IV",
        .orientation = input.orientation,
        .width = cr2.active_width,
        .height = cr2.active_height,
        .rawWidth = cr2.sensor_width,
        .rawHeight = cr2.sensor_height,
        .left = cr2.left,
        .top = cr2.top,
        .crop = [4]usize{ cr2.crop_x, cr2.crop_y, cr2.width, cr2.height },
        .black = black,
        .white = cr2.white,
        .neutral = input.neutral,
        .iso = input.iso,
        .rawCount = @as(u8, if (input.dual) 2 else 1),
        .shotSelect = 0,
        .decoder = "silvergrain-cr2",
        .demosaic = @as([]const u8, if (detail) "5d4-mono-detail" else if (mono) "5d4-mono-noise" else if (relative) "5d4-relative" else "5d4-directional"),
    }, .{});
    try output.write(io, dir, args[2], pixels, meta);
}

test "Canon joins full-height slices after prediction, including the last row" {
    const scan = [_]u16{ 1, 2, 5, 6, 9, 10, 3, 4, 7, 8, 11, 12 };
    var sensor: [scan.len]u16 = undefined;
    unslice(&scan, &sensor, 2);
    try std.testing.expectEqualSlices(u16, &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 }, &sensor);
}

test {
    _ = cr2;
    _ = jpeg;
    _ = frame;
    _ = output;
}
