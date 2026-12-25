//! Restore colour detail that follows local lightness and smooth residual
//! colour noise independently. Measurements use 4×4 linear ProPhoto averages.
const std = @import("std");
const scene = @import("import_scene.zig");
const sdr = @import("sdr_profile.zig");
const runRows = @import("mono_detail.zig").runRows;
const Pixel = [4]u16;
const Pair = @Vector(2, f64);
const Table = [65536]f64;
const Block = struct { light: f32, colour: [2]f32, removed: [2]f32 };

fn mul(pair: Pair, weight: f64) Pair {
    return pair * @as(Pair, @splat(weight));
}

fn power(pair: Pair) f64 {
    return @reduce(.Add, pair * pair);
}

fn limit(pair: Pair, maximum: f64) Pair {
    const p = power(pair);
    return if (p > maximum * maximum) mul(pair, maximum / @sqrt(p)) else pair;
}

fn trend(rows: [3][]const Block, x: usize) Pair {
    const mid = rows[1][x];
    var light: f64 = 0;
    var ll: f64 = 0;
    var c: Pair = @splat(0);
    var d: Pair = @splat(0);
    var cc: f64 = 0;
    var dd: f64 = 0;
    var lc: Pair = @splat(0);
    var ld: Pair = @splat(0);
    for (rows) |row| {
        for (0..3) |j| {
            const b = row[@min(row.len - 1, (x + j) -| 1)];
            const l: f64 = b.light;
            const colour: Pair = b.colour;
            const removed: Pair = b.removed;
            light += l;
            ll += l * l;
            c += colour;
            d += removed;
            cc += power(colour);
            dd += power(removed);
            lc += mul(colour, l);
            ld += mul(removed, l);
        }
    }
    const k = 1.0 / 9.0;
    light *= k;
    c = mul(c, k);
    d = mul(d, k);
    const variance = @max(0, ll * k - light * light);
    const texture = @max(0, cc * k - power(c));
    const residual = @max(0, dd * k - power(d));
    const cov = mul(lc, k) - mul(c, light);
    const lost_cov = mul(ld, k) - mul(d, light);
    // Predict only the part associated with lightness. The regularizer
    // prevents a flat patch from amplifying a small lightness difference.
    const slope = (@as(f64, mid.light) - light) / (variance + 4);
    const detail = mul(cov, slope);
    const recover = limit(mul(lost_cov, slope * 0.7), 0.4);
    const noise = residual / (residual + 2);
    const correlated = power(cov) / ((variance + 1) * (texture + 0.05));
    const smooth = c + detail - @as(Pair, mid.colour);
    const weight = 0.9 * noise * (1 - correlated) * @min(1, 4 * power(smooth));
    return recover + mul(limit(smooth, 1.5), weight) + mul(limit(detail, 1), 0.35 * (1 - noise));
}

fn pool(frame: []const Pixel, width: usize, table: *const Table, blocks: []Block, original: bool, _: usize, first: usize, last: usize) void {
    const cols = width / 4;
    for (first..last) |y| {
        for (blocks[y * cols ..][0..cols], 0..) |*b, x| {
            var sum: @Vector(3, f64) = @splat(0);
            for (0..4) |j| {
                for (frame[(4 * y + j) * width + 4 * x ..][0..4]) |p| {
                    sum += @as(@Vector(3, f64), .{ table[p[0]], table[p[1]], table[p[2]] });
                }
            }
            const lab = scene.toLab(sum * @as(@Vector(3, f64), @splat(1.0 / 16.0)));
            const ab = [2]f32{ @floatCast(lab[1]), @floatCast(lab[2]) };
            if (original) {
                b.removed = ab;
            } else {
                b.light = @floatCast(lab[0]);
                b.colour = ab;
                for (&b.removed, ab) |*v, z| v.* -= z;
            }
        }
    }
}

fn predict(blocks: []const Block, cols: usize, changes: [][2]f32, _: usize, first: usize, last: usize) void {
    const height = blocks.len / cols;
    for (first..last) |y| {
        var rows: [3][]const Block = undefined;
        for (&rows, 0..) |*row, i| {
            const index = @min(height - 1, (y + i) -| 1);
            row.* = blocks[index * cols ..][0..cols];
        }
        for (changes[y * cols ..][0..cols], 0..) |*v, x| {
            const t = trend(rows, x);
            v.* = .{ @floatCast(t[0]), @floatCast(t[1]) };
        }
    }
}

// Each block centre lies halfway between its two middle pixels.
const Axis = struct {
    a: usize,
    b: usize,
    f: f64,

    fn at(x: usize, n: usize) Axis {
        const i = (x + 2) / 4;
        return .{ .a = i -| 1, .b = @min(i, n - 1), .f = @as(f64, @floatFromInt((x + 2) % 4)) * 0.25 + 0.125 };
    }

    fn sample(self: Axis, row: []const [2]f32) Pair {
        const a: Pair = row[self.a];
        const b: Pair = row[self.b];
        return a + mul(b - a, self.f);
    }
};

fn apply(frame: []Pixel, width: usize, table: *const Table, changes: []const [2]f32, _: usize, first: usize, last: usize) void {
    const cols = width / 4;
    for (first..last) |y| {
        const v = Axis.at(y, changes.len / cols);
        const top = changes[v.a * cols ..][0..cols];
        const bottom = changes[v.b * cols ..][0..cols];
        pixels: for (frame[y * width ..][0..width], 0..) |*p, x| {
            for (p[0..3]) |val| if (val == 0 or val == 65535) continue :pixels;
            const h = Axis.at(x, cols);
            const a = h.sample(top);
            const delta = a + mul(h.sample(bottom) - a, v.f);
            const lab = scene.toLab(.{ table[p[0]], table[p[1]], table[p[2]] });
            const rgb = scene.fromLab(.{ lab[0], lab[1] + delta[0], lab[2] + delta[1] });
            if (!scene.atEndpoint(rgb)) p[0..3].* = scene.proPhotoCodes(rgb);
        }
    }
}

pub const Guide = struct {
    blocks: []Block,
    width: usize,
    table: *Table,

    pub fn capture(allocator: std.mem.Allocator, frame: []const Pixel, width: usize) !Guide {
        if (width == 0 or width % 4 != 0 or frame.len == 0 or frame.len % width != 0 or frame.len / width % 4 != 0) return error.InvalidDimensions;
        const table = try allocator.create(Table);
        errdefer allocator.destroy(table);
        sdr.decodeTable(table);
        const blocks = try allocator.alloc(Block, frame.len / 16);
        runRows(frame.len / width / 4, frame.len >= 256 * 1024, pool, .{ frame, width, table, blocks, true });
        return .{ .blocks = blocks, .width = width, .table = table };
    }

    pub fn deinit(self: Guide, allocator: std.mem.Allocator) void {
        allocator.free(self.blocks);
        allocator.destroy(self.table);
    }

    pub fn restore(self: Guide, allocator: std.mem.Allocator, frame: []Pixel) !void {
        if (frame.len / 16 != self.blocks.len or frame.len % 16 != 0) return error.InvalidDimensions;
        const rows = frame.len / self.width / 4;
        const parallel = frame.len >= 256 * 1024;
        const changes = try allocator.alloc([2]f32, self.blocks.len);
        defer allocator.free(changes);
        runRows(rows, parallel, pool, .{ frame, self.width, self.table, self.blocks, false });
        runRows(rows, parallel, predict, .{ self.blocks, self.width / 4, changes });
        runRows(rows * 4, parallel, apply, .{ frame, self.width, self.table, changes });
    }
};

test "HE star restores colour following lightness but bounds unrelated colour" {
    const base = Block{ .light = 30, .colour = .{ 0, 0 }, .removed = .{ 0, 0 } };
    var strip: [9]Block = @splat(base);
    const rows = [3][]const Block{ strip[0..3], strip[3..6], strip[6..9] };
    try std.testing.expectEqual(@as(Pair, @splat(0)), trend(rows, 1));
    strip[4].removed = .{ 8, -8 };
    try std.testing.expectEqual(@as(Pair, @splat(0)), trend(rows, 1));
    strip[4].light += 12;
    const edge = trend(rows, 1);
    try std.testing.expect(edge[0] > 0 and edge[1] < 0);
    try std.testing.expectApproxEqAbs(0.4, @sqrt(power(edge)), 1e-8);

    // An isoluminant colour feature must not take the full local mean.
    strip[4].light = base.light;
    strip[4].colour = .{ 40, 30 };
    const change = trend(rows, 1);
    try std.testing.expect(change[0] < 0 and change[1] < 0);
    try std.testing.expect(@sqrt(power(change)) <= 1.35);
}

test "HE star block interpolation stays centred and extends at the image limits" {
    const row = [_][2]f32{ .{ 0, 8 }, .{ 8, 0 } };
    for ([_]f64{ 0, 0, 1, 3, 5, 7, 8, 8 }, 0..) |v, x|
        try std.testing.expectEqual(@as(Pair, .{ v, 8 - v }), Axis.at(x, 2).sample(&row));
}

test "HE star edge pass preserves endpoints and lightness" {
    const alloc = std.testing.allocator;
    var frame: [12 * 8]Pixel = @splat(.{ 15000, 15000, 15000, 124 });
    for (&frame, 0..) |*p, i| {
        if (i % 12 >= 6) p.* = .{ 40000, 28000, 24000, 124 };
    }
    frame[0][1] = 0;
    frame[11][0] = 65535;
    try std.testing.expectError(error.InvalidDimensions, Guide.capture(alloc, &frame, 5));
    const guide = try Guide.capture(alloc, &frame, 12);
    defer guide.deinit(alloc);
    for (&frame) |*p| {
        if (p[0] == 40000) p.* = .{ 33000, 33000, 33000, 124 };
    }
    const before = frame;
    try guide.restore(alloc, &frame);
    try std.testing.expectEqual(before[0], frame[0]);
    try std.testing.expectEqual(before[11], frame[11]);
    try std.testing.expect(frame[80][0] > frame[80][2]);
    for (before, frame) |a, b| {
        try std.testing.expectEqual(a[3], b[3]);
        const y0 = scene.luminance(sdr.decodePixel(guide.table, a[0..3].*));
        const y1 = scene.luminance(sdr.decodePixel(guide.table, b[0..3].*));
        try std.testing.expectApproxEqAbs(y0, y1, 0.00002);
    }
}
