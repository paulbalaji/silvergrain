//! Shared output of the offline RAW probes. Only create a new directory.
const std = @import("std");

pub fn write(io: std.Io, dir: std.Io.Dir, path: []const u8, pixels: [][3]u16, meta: []const u8) !void {
    if (@import("builtin").target.cpu.arch.endian() == .big) {
        for (pixels) |*pixel| for (pixel) |*c| {
            c.* = @byteSwap(c.*);
        };
    }
    try writeFrame(io, dir, path, std.mem.sliceAsBytes(pixels), meta);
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
