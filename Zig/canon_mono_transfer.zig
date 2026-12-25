//! Exchange high-ISO Monochrome detail in linear ProPhoto luminance.
const std = @import("std");
const sdr = @import("sdr_profile.zig");
const Pixel = [4]u16;
const Table = [65536]f64;
const Sums = @Vector(2, f64);
const low = 16384;
const span = 4096;
const radius = 12;
const side = 2 * radius + 1;
const margin = 3;
const halo = radius + margin;

// Repeat the edge pixel. Unlike reflection in the Bayer pass, this keeps
// both directions of a transfer equally represented at the crop boundary.
fn symmetric(p: usize, padding: usize, size: usize) usize {
    if (p < padding) return padding - 1 - p;
    const i = p - padding;
    return if (i < size) i else 2 * size - 1 - i;
}

fn weight(code: u16) f64 {
    const g: f64 = @floatFromInt(code);
    return std.math.clamp(@min((g - low) / span, (65535 - g) / 2048), 0, 1);
}

fn moments(pixel: Pixel, table: *const Table) Sums {
    const w = weight(pixel[0]);
    return .{ w, w * (table[pixel[1]] - table[pixel[0]]) };
}

const Cell = struct {
    value: f64,
    w: f64,

    fn flux(self: Cell, other: Cell) f64 {
        const d = self.value - other.value;
        const t = d / 0.002;
        return self.w * other.w * d / (1 + t * t);
    }
};

// One row of differences from the 25x25 surround, with three extra
// samples on each side for the overlapping cells in the second pass.
fn exchange(out: []Cell, row: []const Pixel, columns: []const Sums, table: *const Table) void {
    var total: Sums = @splat(0);
    for (0..side - 1) |x| total += columns[symmetric(x, halo, row.len)];
    for (out, 0..) |*dst, x| {
        total += columns[symmetric(x + side - 1, halo, row.len)];
        const p = row[symmetric(x, margin, row.len)];
        const g = table[p[0]];
        const d = table[p[1]] - g;
        const w = weight(p[0]);
        const avg = total / @as(Sums, @splat(side * side));
        dst.* = .{ .value = g + w * (d * avg[0] - avg[1]), .w = w };
        total -= columns[symmetric(x, halo, row.len)];
    }
}

const Rows = [6][]const Cell;

fn block(rows: Rows, y: usize, x: usize) Cell {
    const a = rows[y][x];
    const b = rows[y + 1][x];
    const c = rows[y][x + 1];
    const d = rows[y + 1][x + 1];
    return .{
        .value = ((a.value + b.value) + (c.value + d.value)) * 0.25,
        .w = @min(a.w, b.w, c.w, d.w),
    };
}

// Compare each overlapping 2x2 cell to its four neighbours two pixels
// away. Return its change to all four sites equally. The minimum weight
// excludes a cell if any of its sites must stay fixed.
fn boost(rows: Rows, previous: []f64, output: ?[]Pixel) void {
    var left: f64 = 0;
    for (previous, 0..) |*above, x| {
        const p = block(rows, 2, x + 2);
        const change = (p.flux(block(rows, 0, x + 2)) + p.flux(block(rows, 4, x + 2)) +
            p.flux(block(rows, 2, x)) + p.flux(block(rows, 2, x + 4))) * 0.25;
        const pair = above.* + change;
        above.* = change;
        if (output) |dest| {
            if (x > 0) {
                const site = rows[2][x + 2];
                const old = dest[x - 1][0];
                // Average the four changes and apply one quarter of that mean.
                const code = if (site.w == 0) old else sdr.proPhoto(site.value + (left + pair) / 16);
                dest[x - 1][2] = if (code == 0 or code == 65535) old else code;
            }
        }
        left = pair;
    }
}

/// Red holds the guarded result and green the finer reconstruction.
/// Stage output in blue until the last input row has left the rolling sum.
pub fn apply(allocator: std.mem.Allocator, pixels: [][4]u16, width: usize) !void {
    if (width < 32 or pixels.len % width != 0 or pixels.len / width < 32) return error.InvalidDimensions;
    const height = pixels.len / width;
    const table = try allocator.create(Table);
    defer allocator.destroy(table);
    sdr.decodeTable(table);
    const columns = try allocator.alloc(Sums, width);
    defer allocator.free(columns);
    const stride = width + 2 * margin;
    const ring = try allocator.alloc(Cell, 6 * stride);
    defer allocator.free(ring);
    const previous = try allocator.alloc(f64, width + 1);
    defer allocator.free(previous);
    @memset(previous, 0);
    @memset(columns, @splat(0));

    for (0..side - 1) |j| {
        const start = symmetric(j, halo, height) * width;
        for (columns, pixels[start..][0..width]) |*sum, p| sum.* += moments(p, table);
    }
    for (0..height + 2 * margin) |j| {
        const below = symmetric(j + side - 1, halo, height) * width;
        const above = symmetric(j, halo, height) * width;
        for (columns, pixels[below..][0..width]) |*sum, p| sum.* += moments(p, table);
        const start = symmetric(j, margin, height) * width;
        exchange(ring[j % 6 * stride ..][0..stride], pixels[start..][0..width], columns, table);
        for (columns, pixels[above..][0..width]) |*sum, p| sum.* -= moments(p, table);

        if (j < 5) continue;
        var rows: Rows = undefined;
        for (&rows, 0..) |*row, k| row.* = ring[(j - 5 + k) % 6 * stride ..][0..stride];
        // The first cell row straddles the upper edge. The next one
        // completes the four surrounding cells for the first output row.
        boost(rows, previous, if (j == 5) null else pixels[(j - 6) * width ..][0..width]);
    }
    for (pixels) |*p| p.* = .{ p[2], p[2], p[2], p[3] };
}

test "Monochrome transfer matches linear Y on an odd crop including the symmetric halo" {
    const width = 35;
    var pixels: [width * 33]Pixel = undefined;
    for (&pixels, 0..) |*p, i| {
        const x = i % width;
        const y = i / width;
        const g = 12000 + (1409 * x + 829 * y + 19 * x * y) % 51000;
        p.* = .{ @intCast(g), @intCast(g + (521 * x + 703 * y) % 2201 - 1100), 0, @intCast(i) };
    }
    pixels[2][0] = 0;
    pixels[3][0] = 65535;
    pixels[35] = .{ 64000, 65535, 0, 35 };
    pixels[540][1] = 1;
    pixels[576] = .{ 62464, 65535, 0, 576 };
    pixels[842] = .{ 20224, 20736, 0, 842 };
    try apply(std.testing.allocator, &pixels, width);
    // Independently computed by the NumPy exchange and overlapping cell means.
    const indices = [_]usize{ 2, 3, 4, 5, 6, 7, 34, 35, 540, 576, 842, 851, 1120, 1154 };
    const expected = [_]u16{ 0, 65535, 17886, 18642, 20277, 22136, 59113, 64976, 13497, 65242, 20712, 51995, 37904, 55618 };
    for (indices, expected) |i, value| try std.testing.expectEqual(value, pixels[i][0]);
    for (pixels, 0..) |p, i| try std.testing.expectEqual(Pixel{ p[0], p[0], p[0], @intCast(i) }, p);
}

test "Monochrome transfer rejects invalid extents and retains the guard at new clips" {
    var pixels: [32 * 32]Pixel = undefined;
    try std.testing.expectError(error.InvalidDimensions, apply(std.testing.allocator, &pixels, 0));
    try std.testing.expectError(error.InvalidDimensions, apply(std.testing.allocator, pixels[1..], 32));
    try std.testing.expectError(error.InvalidDimensions, apply(std.testing.allocator, pixels[32..], 32));
    for ([_]u16{ 40000, 20000 }, [_]u16{ 0, 65535 }) |fine, peak| {
        @memset(&pixels, .{ 30000, fine, 77, 1234 });
        pixels[16 * 32 + 16][1] = peak;
        try apply(std.testing.allocator, &pixels, 32);
        try std.testing.expectEqual(Pixel{ 30000, 30000, 30000, 1234 }, pixels[16 * 32 + 16]);
    }
}
