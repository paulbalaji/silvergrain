// Rotate the measured orientation-6 linear RGB crop as each tile is decoded.
const std = @import("std");
const dng = @import("iphone_dng.zig");
const jpeg = @import("iphone_jpeg.zig");
const Camera = [3]u16;
const tile_side = 1008;
pub const width = 6 * tile_side;
pub const height = 8 * tile_side;

fn place(dst: []Camera, stride: usize, tile: []const Camera, side: usize, lut: *const [1024]u16) void {
    // Contiguous writes in the upright image. Read each sensor column
    // backwards and expand the 10-bit samples only after prediction.
    for (0..side) |x| {
        const row = dst[x * stride ..][0..side];
        for (row, 0..) |*out, y| {
            const pixel = tile[(side - 1 - y) * side + x];
            out.* = .{ lut[pixel[0]], lut[pixel[1]], lut[pixel[2]] };
        }
    }
}

pub fn cameraFrame(allocator: std.mem.Allocator, input: *const dng.Input) ![]Camera {
    const dst = try allocator.alloc(Camera, width * height);
    errdefer allocator.free(dst);
    const tile = try allocator.alloc(Camera, tile_side * tile_side);
    defer allocator.free(tile);
    for (input.tiles, 0..) |payload, index| {
        try jpeg.decode(payload, tile);
        const col = width - tile_side * (1 + index / 8);
        const row = tile_side * (index % 8);
        place(dst[row * width + col ..], width, tile, tile_side, &input.lut);
    }
    return dst;
}

test "iPhone orientation 6 turns each tile clockwise without touching neighbours" {
    var table: [1024]u16 = undefined;
    for (&table, 0..) |*v, i| v.* = @intCast(i * 64);
    const raw = [_]Camera{ .{ 1, 0, 8 }, .{ 2, 3, 4 }, .{ 10, 11, 12 }, .{ 0, 123, 1023 } };
    var dst: [8]Camera = @splat(@splat(17));
    place(dst[1..], 4, &raw, 2, &table);
    try std.testing.expectEqualSlices(Camera, &.{
        @splat(17), .{ 640, 704, 768 },  .{ 64, 0, 512 },    @splat(17),
        @splat(17), .{ 0, 7872, 65472 }, .{ 128, 192, 256 }, @splat(17),
    }, &dst);
}
