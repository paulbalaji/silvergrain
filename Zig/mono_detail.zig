//! Offline lightness detail experiment for paired Monochrome controls.
//! The two finest bands keep a fixed pixel footprint. Coarser bands use
//! a local Laplacian pyramid with a cutoff relative to the short side.
const std = @import("std");
const Allocator = std.mem.Allocator;

fn remap(x: f32) f32 {
    return x * @exp(-x * x / (2 * 32 * 32));
}

const Plane = struct {
    data: []f32,
    w: usize,

    fn height(self: Plane) usize {
        return self.data.len / self.w;
    }

    fn blank(self: Plane, allocator: Allocator) !Plane {
        const data = try allocator.alloc(f32, self.data.len);
        @memset(data, 0);
        return .{ .w = self.w, .data = data };
    }

    // Reflect at the last sample. Reduction always sees at least five
    // samples on either axis, even at the coarsest level.
    fn taps(i: usize, n: usize) [5]usize {
        return .{
            if (i < 2) 2 - i else i - 2,
            if (i == 0) 1 else i - 1,
            i,
            if (i + 1 >= n) n - 2 else i + 1,
            if (i + 2 >= n) 2 * (n - 2) - i else i + 2,
        };
    }

    fn binomial(a: f32, b: f32, c: f32, d: f32, e: f32) f32 {
        return ((a + e) + 4 * (b + d) + 6 * c) / 16;
    }

    fn horizontal(self: Plane, y: usize, cols: [5]usize) f32 {
        const p = self.data[y * self.w ..][0..self.w];
        return binomial(p[cols[0]], p[cols[1]], p[cols[2]], p[cols[3]], p[cols[4]]);
    }

    fn reduce(self: Plane, allocator: Allocator) !Plane {
        const w = (self.w + 1) / 2;
        const h = (self.height() + 1) / 2;
        const pixels = try allocator.alloc(f32, w * h);
        runRows(h, pixels.len >= 128 * 1024, reduceRows, .{ self, pixels, w });
        return .{ .data = pixels, .w = w };
    }

    fn reduceRows(self: Plane, pixels: []f32, w: usize, _: usize, first: usize, last: usize) void {
        // Each window advances two input rows. Keep the three overlapping
        // horizontal results for one tile at a time, including reflected edges.
        var saved: [512][3]f32 = undefined;
        const start = taps(first * 2, self.height());
        var left: usize = 0;
        while (left < w) : (left += saved.len) {
            const tile = saved[0..@min(saved.len, w - left)];
            for (tile, left..) |*p, x| {
                const cols = taps(x * 2, self.w);
                p.* = .{ self.horizontal(start[0], cols), self.horizontal(start[1], cols), self.horizontal(start[2], cols) };
            }
            for (first..last) |y| {
                const rows = taps(y * 2, self.height());
                for (tile, left..) |*p, x| {
                    const cols = taps(x * 2, self.w);
                    const d = self.horizontal(rows[3], cols);
                    const e = self.horizontal(rows[4], cols);
                    pixels[y * w + x] = binomial(p[0], p[1], p[2], d, e);
                    p.* = .{ p[2], d, e };
                }
            }
        }
    }

    fn row(self: Plane, x: usize, y: usize) f32 {
        const p = self.data[y * self.w ..][0..self.w];
        const j = x / 2;
        const right = if (j + 1 == self.w) j - 1 else j + 1;
        if (x % 2 == 1) return (p[j] + p[right]) / 2;
        const left = if (j == 0) 1 else j - 1;
        return (p[left] + 6 * p[j] + p[right]) / 8;
    }

    fn expand(self: Plane, x: usize, y: usize) f32 {
        const j = y / 2;
        const below = if (j + 1 == self.height()) j - 1 else j + 1;
        if (y % 2 == 1) return (self.row(x, j) + self.row(x, below)) / 2;
        const above = if (j == 0) 1 else j - 1;
        return (self.row(x, above) + 6 * self.row(x, j) + self.row(x, below)) / 8;
    }
};

pub const reflectedTaps = Plane.taps;

fn remapRows(src: Plane, dest: []f32, pivot: f32, _: usize, first: usize, last: usize) void {
    const begin = first * src.w;
    const end = last * src.w;
    for (dest[begin..end], src.data[begin..end]) |*out, v| out.* = remap(v - pivot);
}

fn accumulateRows(plane: Plane, low: Plane, detail: Plane, next: Plane, pivot: f32, _: usize, first: usize, last: usize) void {
    for (first..last) |y| {
        const begin = y * plane.w;
        const end = begin + plane.w;
        for (plane.data[begin..end], low.data[begin..end], detail.data[begin..end], 0..) |value, l, *dst, x| {
            const weight = 1 - @abs(l - pivot) / 10;
            if (weight > 0) dst.* += weight * (value - next.expand(x, y));
        }
    }
}

fn coarse(allocator: Allocator, src: Plane, depth: f32) !Plane {
    const n: usize = @intFromFloat(@ceil(depth));
    const low = try allocator.alloc(Plane, n + 1);
    const detail = try allocator.alloc(Plane, n + 1);
    low[0] = src;
    detail[0] = try src.blank(allocator);
    for (1..n + 1) |i| {
        low[i] = try low[i - 1].reduce(allocator);
        detail[i] = try low[i].blank(allocator);
    }

    // Each sample interpolates two adjacent remappings, centred on the
    // local low-pass lightness. Reuse scratch space between remappings.
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    for (0..11) |k| {
        _ = arena.reset(.retain_capacity);
        const pivot: f32 = @floatFromInt(k * 10);
        var plane = Plane{ .w = src.w, .data = try arena.allocator().alloc(f32, src.data.len) };
        runRows(src.height(), src.data.len >= 256 * 1024, remapRows, .{ src, plane.data, pivot });
        for (0..n) |i| {
            const next = try plane.reduce(arena.allocator());
            runRows(plane.height(), plane.data.len >= 256 * 1024, accumulateRows, .{ plane, low[i], detail[i], next, pivot });
            plane = next;
        }
    }

    var i = n;
    while (i > 0) {
        i -= 1;
        const band = detail[i];
        const amount = if (i + 1 == n) 1 + depth - @as(f32, @floatFromInt(n)) else 1;
        for (band.data, 0..) |*v, j| v.* = v.* * amount + detail[i + 1].expand(j % band.w, j / band.w);
    }
    return detail[0];
}

// A smooth shoulder reduces the gain in bright regions. Limit the
// positive side of broad bands to avoid lifting bright plateaus.
fn adjust(light: f32, signal: f32) f32 {
    const t = light / 50;
    const fourth = t * t * t * t;
    const weight = 0.054 * light * (100 - light) / 2500 * (1 - (light - 50) / 180);
    return light + weight / (1 + fourth * fourth) * signal;
}

// Suppress isolated pixel differences in a replay while retaining contrast
// one scale up. Keep the three rows needed at each blur, so scratch space
// depends on width alone. Each stage reads reflected image coordinates.
const Replay = struct {
    smooth: Plane,
    middle: Plane,
    flux: Plane,
    energy: Plane,

    fn init(allocator: Allocator, width: usize) !Replay {
        const rows = Plane{ .w = width, .data = try allocator.alloc(f32, 3 * width) };
        return .{
            .smooth = rows,
            .middle = try rows.blank(allocator),
            .flux = try rows.blank(allocator),
            .energy = try rows.blank(allocator),
        };
    }

    // Prime the two rows above a worker boundary. The first activity
    // row needs all three blurred neighbours before it can be evaluated.
    fn start(self: Replay, src: Plane, first: usize) void {
        for (first -| 2..first) |i| {
            for (0..src.w) |x| self.smooth.data[i % 3 * src.w + x] = blur(src, x, i, src.height());
        }
        self.prepare(src, first);
        self.prepare(src, first + 1);
    }

    fn bounded(v: f32) f32 {
        return v / (1 + v * v);
    }

    fn blur(plane: Plane, x: usize, y: usize, height: usize) f32 {
        const cols = Plane.taps(x, plane.w);
        const rows = Plane.taps(y, height);
        var a: [3]f32 = undefined;
        for (rows[1..4], &a) |r, *value| {
            const p = plane.data[(r % plane.height()) * plane.w ..][0..plane.w];
            value.* = (p[cols[1]] + 2 * p[x] + p[cols[3]]) / 4;
        }
        return (a[0] + 2 * a[1] + a[2]) / 4;
    }

    // Blur two rows ahead and measure activity one row ahead. This
    // finishes every read of the original row before we overwrite it.
    fn prepare(self: Replay, src: Plane, i: usize) void {
        const h = src.height();
        const w = src.w;
        if (i < h) {
            for (0..w) |x| self.smooth.data[i % 3 * w + x] = blur(src, x, i, h);
        }
        if (i == 0 or i > h) return;
        const y = i - 1;
        const rows = Plane.taps(y, h);
        const row = src.data[y * w ..][0..w];
        for (row, 0..) |v, x| {
            const cols = Plane.taps(x, w);
            const j = y % 3 * w + x;
            const high = v - self.smooth.data[j];
            const mid = self.smooth.data[j] - blur(self.smooth, x, y, h);
            self.middle.data[j] = bounded(mid);
            self.energy.data[j] = high * high + 4 * mid * mid;
            self.flux.data[j] = (bounded(row[cols[1]] - v) + bounded(row[cols[3]] - v) +
                bounded(src.data[rows[1] * w + x] - v) + bounded(src.data[rows[3] * w + x] - v)) / 4;
        }
    }

    fn correction(self: Replay, x: usize, y: usize, height: usize) f32 {
        const j = y % 3 * self.energy.w + x;
        const flat = 0.25 / (0.25 + blur(self.energy, x, y, height));
        return (1.5 + 1.25 * flat) * self.flux.data[j] + 8 * (1 - flat) * self.middle.data[j];
    }
};

/// Apply the fixed SDR study in-place on a contiguous L* plane. Use a
/// full frame, since the broad bands depend on the entire image.
pub export fn sg_mono_detail(input: ?[*]f32, len: usize, width: usize, height: usize) c_int {
    return apply(input, len, width, height, .standard);
}

pub export fn sg_mono_replay_detail(input: ?[*]f32, len: usize, width: usize, height: usize) c_int {
    return apply(input, len, width, height, .replay);
}

// Apply the built-in lightness weighting in the same pass as the pyramid.
pub fn standard(light: []f32, width: usize) !void {
    if (width == 0 or apply(light.ptr, light.len, width, light.len / width, .standard) != 0)
        return error.MonoDetailFailed;
}

// Return the signed local contrast signal before the lightness weighting.
// The ZR renderer combines it with detail estimated from the original codes.
pub fn contrast(light: []f32, width: usize) !void {
    if (width == 0 or apply(light.ptr, light.len, width, light.len / width, .contrast) != 0)
        return error.MonoDetailFailed;
}

// The 5D IV amplifies weak texture at full strength. Skip the finest
// band and use two thirds of the broad signal at both exposures.
pub fn canon5d4(light: []f32, width: usize) !void {
    if (width == 0 or apply(light.ptr, light.len, width, light.len / width, .canon5d4) != 0)
        return error.MonoDetailFailed;
}

const Mode = enum { standard, replay, contrast, canon5d4 };

fn apply(input: ?[*]f32, len: usize, width: usize, height: usize, comptime mode: Mode) c_int {
    return process(input, len, width, height, mode, {});
}

// Keep the input immutable when the caller can store the result separately.
// The usual in-place replay must read ahead before it writes each row.
pub fn replayInto(light: []f32, width: usize, output: anytype) !void {
    if (width == 0 or process(light.ptr, light.len, width, light.len / width, .replay, output) != 0)
        return error.MonoDetailFailed;
}

fn process(input: ?[*]f32, len: usize, width: usize, height: usize, comptime mode: Mode, output: anytype) c_int {
    const replay = mode == .replay;
    const data = input orelse return 1;
    const count = std.math.mul(usize, width, height) catch return 1;
    if (count != len or count > std.math.maxInt(usize) / @sizeOf(f32) or @min(width, height) < 32) return 1;
    const src = Plane{ .data = data[0..count], .w = width };
    for (src.data) |v| if (!(v >= 0 and v <= 100)) return 1;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const half = src.reduce(alloc) catch return 2;
    const quarter = half.reduce(alloc) catch return 2;
    const low = coarse(alloc, quarter, @log2(@as(f32, @floatFromInt(@min(width, height))) / 32)) catch return 2;
    // Replay reads ahead in the original rows. The other modes only
    // read neighbours in the immutable, reduced planes.
    const parallel = (!replay or @TypeOf(output) != void) and count >= 256 * 1024 and height >= max_workers * strip_height;
    const rows: usize = @min(half.height(), strip_height / 2 + 2);
    const size = 2 * rows * half.w;
    const buffers = alloc.alloc(f32, if (parallel) size * max_workers else size) catch return 2;
    const frame = Frame{ .src = src, .half = half, .quarter = quarter, .low = low };
    const Guide = if (replay) Replay else void;
    var guides: [max_workers]Guide = undefined;
    if (replay) {
        for (guides[0..if (parallel) max_workers else 1]) |*g| g.* = Replay.init(alloc, width) catch return 2;
    }
    const Worker = struct {
        fn run(f: Frame, scratch: []f32, stride: usize, contexts: *[max_workers]Guide, destination: @TypeOf(output), index: usize, first: usize, last: usize) void {
            const guide = if (replay) contexts[index] else {};
            if (replay) guide.start(f.src, first);
            f.render(scratch[index * stride ..][0..stride], first, last, mode, guide, destination);
        }
    };
    runRows(height, parallel, Worker.run, .{ frame, buffers, size, &guides, output });
    return 0;
}

const strip_height = 64;
pub const max_workers = 8;

/// Pass the worker index and an exclusive range of rows after args.
/// Even starts preserve the phase of the half-resolution bands.
pub fn runRows(height: usize, parallel: bool, comptime run: anytype, args: anytype) void {
    const span = height / max_workers / 2 * 2;
    var threads: [max_workers - 1]std.Thread = undefined;
    var started: usize = 0;
    if (!@import("builtin").single_threaded and parallel and span != 0) {
        for (&threads, 0..) |*thread, i| {
            thread.* = std.Thread.spawn(.{}, run, args ++ .{ i, i * span, (i + 1) * span }) catch break;
            started += 1;
        }
    }
    // The caller covers any strips that did not start and the final rows.
    @call(.auto, run, args ++ .{ started, started * span, height });
    for (threads[0..started]) |thread| thread.join();
}

const Frame = struct {
    src: Plane,
    half: Plane,
    quarter: Plane,
    low: Plane,

    fn render(self: Frame, scratch: []f32, first: usize, last: usize, comptime mode: Mode, guide: anytype, output: anytype) void {
        const src = self.src;
        const w = self.half.w;
        var top = first;
        while (top < last) : (top += strip_height) {
            const end = @min(top + strip_height, last);
            // An expansion sees at most one extra half-resolution row
            // on either side. Reflect only at the original image edges.
            const start = top / 2 -| 1;
            const stop = @min((end - 1) / 2 + 2, self.half.height());
            const size = (stop - start) * w;
            const mid = Plane{ .data = scratch[0..size], .w = w };
            const broad = Plane{ .data = scratch[size..][0..size], .w = w };
            for (start..stop) |y| {
                for (0..w) |x| {
                    const j = (y - start) * w + x;
                    mid.data[j] = remap(self.half.data[y * w + x] - self.quarter.expand(x, y));
                    broad.data[j] = self.low.expand(x, y);
                }
            }
            for (top..end) |y| {
                if (mode == .replay) guide.prepare(src, y + 2);
                const local = y - 2 * start;
                for (src.data[y * src.w ..][0..src.w], 0..) |*v, x| {
                    const high = if (mode == .canon5d4) 0 else remap(v.* - self.half.expand(x, y));
                    const fine = high + mid.expand(x, local);
                    const correction = if (mode == .replay) guide.correction(x, y, src.height()) else 0;
                    const weight: f32 = if (mode == .canon5d4) 2.0 / 3.0 else 1;
                    const wide = weight * broad.expand(x, local);
                    const signal = fine + correction + wide - 0.2 * @abs(wide);
                    const result = if (mode == .contrast) signal else adjust(v.*, signal);
                    if (@TypeOf(output) == void) {
                        v.* = result;
                    } else {
                        output.put(y * src.w + x, result);
                    }
                }
            }
        }
    }
};

test "5D IV local contrast separates the finest two bands" {
    const width = 65;
    var light: [width * 67]f32 = undefined;
    // Alternating columns disappear in the first reduction.
    for (&light, 0..) |*v, i| v.* = if (i % width % 2 == 0) 35 else 45;
    const original = light;
    try canon5d4(&light, width);
    try std.testing.expectEqualSlices(f32, &original, &light);
    try standard(&light, width);
    try std.testing.expect(light[0] < 35 and light[1] > 45);

    // The four-column wave disappears only at quarter resolution.
    const wave = [_]f32{ 32, 40, 48, 40 };
    for (&light, 0..) |*v, i| v.* = wave[i % width % 4];
    const before = light;
    try canon5d4(&light, width);
    try std.testing.expect(light[0] < before[0] and light[2] > before[2]);
}

test "invalid mono planes leave all input samples untouched" {
    var data: [32 * 33]f32 = @splat(40);
    try std.testing.expectEqual(1, sg_mono_detail(null, data.len, 32, 33));
    try std.testing.expectEqual(1, sg_mono_detail(&data, data.len, 0, 33));
    try std.testing.expectEqual(1, sg_mono_detail(&data, data.len, 11, 96));
    try std.testing.expectEqual(1, sg_mono_detail(&data, data.len, std.math.maxInt(usize), 33));
    try std.testing.expectEqual(1, sg_mono_detail(&data, data.len - 1, 32, 33));
    for ([_]f32{ -1, 101, std.math.nan(f32) }) |bad| {
        data[data.len - 1] = bad;
        const before = data;
        try std.testing.expectEqual(1, sg_mono_detail(&data, data.len, 32, 33));
        try std.testing.expectEqualSlices(u8, std.mem.asBytes(&before), std.mem.asBytes(&data));
    }
}

test "a constant plane stays flat through fractional pyramid levels" {
    for ([_]f32{ 0, 40, 100 }) |v| {
        var data: [67 * 83]f32 = @splat(v);
        try std.testing.expectEqual(0, sg_mono_detail(&data, data.len, 67, 83));
        for (data) |out| try std.testing.expectEqual(v, out);
    }
}

test "replay into a separate plane matches in-place processing across worker boundaries" {
    const width = 515;
    const height = 519;
    const allocator = std.testing.allocator;
    const input = try allocator.alloc(f32, width * height);
    defer allocator.free(input);
    for (input, 0..) |*v, i| v.* = @floatFromInt((i * 17 + i / width * 11) % 101);
    const expected = try allocator.dupe(f32, input);
    defer allocator.free(expected);
    const actual = try allocator.alloc(f32, input.len);
    defer allocator.free(actual);
    const Output = struct {
        data: []f32,
        pub fn put(self: @This(), i: usize, light: f32) void {
            self.data[i] = light;
        }
    };
    try replayInto(input, width, Output{ .data = actual });
    try std.testing.expectEqualSlices(f32, expected, input);
    try std.testing.expectEqual(0, sg_mono_replay_detail(expected.ptr, expected.len, width, height));
    try std.testing.expectEqualSlices(f32, expected, actual);
}

test "pyramid reduction matches a fresh five-row filter across reflected edges, strips and tiles" {
    const allocator = std.testing.allocator;
    for ([_][2]usize{ .{ 5, 6 }, .{ 6, 5 }, .{ 1027, 517 }, .{ 1028, 518 } }) |size| {
        const w, const h = size;
        const data = try allocator.alloc(f32, w * h);
        defer allocator.free(data);
        for (data, 0..) |*p, i| {
            const code: i32 = @intCast((i * 7919) % 4093);
            p.* = @as(f32, @floatFromInt(code - 2046)) / 37;
        }
        const src = Plane{ .w = w, .data = data };
        const reduced = try src.reduce(allocator);
        defer allocator.free(reduced.data);
        try std.testing.expectEqual((w + 1) / 2, reduced.w);
        try std.testing.expectEqual((h + 1) / 2, reduced.height());
        for (0..reduced.height()) |y| {
            const rows = Plane.taps(2 * y, h);
            for (0..reduced.w) |x| {
                const cols = Plane.taps(2 * x, w);
                var a: [5]f32 = undefined;
                for (rows, &a) |r, *v| v.* = src.horizontal(r, cols);
                const expected = ((a[0] + a[4]) + 4 * (a[1] + a[3]) + 6 * a[2]) / 16;
                try std.testing.expectEqual(expected, reduced.data[y * reduced.w + x]);
            }
        }
    }
}
