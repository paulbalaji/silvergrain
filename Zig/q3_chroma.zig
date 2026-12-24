//! High-ISO Leica Q3 import. Fit each camera channel to white-balanced
//! brightness after the lens warp and before the profile transform.
const std = @import("std");
const Pixel = [3]u16;
const Vec = @Vector(3, f64);

fn splat(x: f64) Vec {
    return @splat(x);
}

fn codes(p: Pixel) Vec {
    return @floatFromInt(@as(@Vector(3, u16), p));
}

const Moments = struct {
    sum: Vec = @splat(0),
    product: Vec = @splat(0),

    fn init(p: Pixel, wt: Vec) Moments {
        const v = codes(p);
        return .{ .sum = v, .product = v * splat(@reduce(.Add, v * wt)) };
    }

    fn add(self: *Moments, o: Moments) void {
        self.sum += o.sum;
        self.product += o.product;
    }

    fn sub(self: *Moments, o: Moments) void {
        self.sum -= o.sum;
        self.product -= o.product;
    }

    fn predict(self: Moments, count: usize, wt: Vec, neutral: Vec, pixel: Pixel, strength: f64, support: f64) Pixel {
        const p = codes(pixel);
        const k = strength * @min(1, (65535 - @reduce(.Max, p)) / 4096);
        const n = splat(@floatFromInt(count));
        const mean = self.sum / n;
        const level = @reduce(.Add, mean * wt);
        const cov = self.product / n - mean * splat(level);
        const variance = @max(0, @reduce(.Add, cov * wt));
        const floor = 128 + 0.25 * level;
        const reg = floor * floor;
        // Regularise towards the local colour ratio. The neutral offset
        // keeps its brightness at least 32 even in a fully black window.
        const prior = mean + neutral * splat(32);
        const slope = (cov + prior * splat(reg / @reduce(.Add, prior * wt))) / splat(variance + reg);
        const fit = mean + slope * splat(@reduce(.Add, p * wt) - level);
        const delta = fit - p;
        const power = colourPower(delta, neutral);
        const v = p + delta * splat(k * @min(1, support / (power + 1)));
        return @as(@Vector(3, u16), @intFromFloat(@round(@min(splat(65535), @max(splat(0), v)))));
    }
};

// Use a smaller change if one direction is nearly flat in camera colour.
// This keeps thin axial and diagonal stripes even at equal brightness.
fn distance(a: Pixel, b: Pixel, neutral: Vec) f64 {
    return colourPower(codes(a) - codes(b), neutral);
}

fn colourPower(d: Vec, neutral: Vec) f64 {
    const c = d - neutral * splat(d[1]);
    return @reduce(.Add, c * c);
}

const radius = 16;

/// The Q3 transform normalises green to one. The 2:5:1 weights preserve
/// brightness through the fit up to rounding and clipping.
pub fn filter(allocator: std.mem.Allocator, pixels: []Pixel, w: usize, neutral: [3]f64, strength: f64) !void {
    std.debug.assert(w != 0 and pixels.len % w == 0 and neutral[1] == 1);
    if (strength == 0) return;
    const h = pixels.len / w;
    const wt: Vec = .{ 0.25 / neutral[0], 0.625 / neutral[1], 0.125 / neutral[2] };
    const cols = try allocator.alloc(Moments, w);
    defer allocator.free(cols);
    @memset(cols, .{});
    // Keep original rows until they leave the running column sums.
    // Read direction samples from those rows or from untouched input.
    const rows = try allocator.alloc(Pixel, (radius + 1) * w);
    defer allocator.free(rows);
    for (0..@min(radius, h)) |y| for (cols, pixels[y * w ..][0..w]) |*c, p| c.add(.init(p, wt));
    for (0..h) |y| {
        const saved = rows[(y % (radius + 1)) * w ..][0..w];
        if (y > radius) for (cols, saved) |*c, p| c.sub(.init(p, wt));
        if (y + radius < h) for (cols, pixels[(y + radius) * w ..][0..w]) |*c, p| c.add(.init(p, wt));
        const line = pixels[y * w ..][0..w];
        @memcpy(saved, line);
        var m = Moments{};
        for (cols[0..@min(radius, w)]) |v| m.add(v);
        const ny = @min(h, y + radius + 1) - (y -| radius);
        const above = rows[((y -| 2) % (radius + 1)) * w ..][0..w];
        const below = if (y + 1 == h) saved else pixels[@min(h - 1, y + 2) * w ..][0..w];
        for (line, 0..) |*p, x| {
            if (x > radius) m.sub(cols[x - radius - 1]);
            if (x + radius < w) m.add(cols[x + radius]);
            const nx = @min(w, x + radius + 1) - (x -| radius);
            const left = x -| 2;
            const right = @min(w - 1, x + 2);
            const horizontal = distance(saved[left], p.*, neutral) + distance(saved[right], p.*, neutral);
            const vertical = distance(above[x], p.*, neutral) + distance(below[x], p.*, neutral);
            const descending = distance(above[left], p.*, neutral) + distance(below[right], p.*, neutral);
            const ascending = distance(above[right], p.*, neutral) + distance(below[left], p.*, neutral);
            p.* = m.predict(nx * ny, wt, neutral, p.*, strength, @min(horizontal, vertical, descending, ascending));
        }
    }
}

test "Q3 rolling guide matches immutable windows including padded directions" {
    const t = std.testing;
    const neutral = [3]f64{ 0.5, 1, 0.5 };
    const weights = Vec{ 0.5, 0.625, 0.25 };
    inline for (.{ .{ 37, 39 }, .{ 5, 3 }, .{ 1, 1 } }) |dims| {
        const w: usize = dims[0];
        const h: usize = dims[1];
        var input: [w * h]Pixel = undefined;
        var prng = std.Random.DefaultPrng.init(423);
        for (&input) |*pixel| {
            for (pixel) |*v| v.* = prng.random().intRangeAtMost(u16, 0, 6000);
        }
        input[w * h / 2][0] = 65535;
        var result = input;
        try filter(t.allocator, &result, w, neutral, 1);
        try t.expectEqual(input[w * h / 2], result[w * h / 2]);
        var changed: usize = 0;
        for (input, result, 0..) |p, got, i| {
            if (!std.meta.eql(p, got)) changed += 1;
            if (@reduce(.Min, codes(got)) > 0 and @reduce(.Max, codes(got)) < 65535) {
                const error_y = @reduce(.Add, (codes(got) - codes(p)) * weights);
                try t.expect(@abs(error_y) <= 0.5 * @reduce(.Add, weights));
            }
            const x = i % w;
            const y = i / w;
            var m = Moments{};
            var n: usize = 0;
            for (y -| radius..@min(y + radius + 1, h)) |r| {
                for (x -| radius..@min(x + radius + 1, w)) |c| {
                    m.add(.init(input[r * w + c], weights));
                    n += 1;
                }
            }
            const dx = distance(input[y * w + (x -| 2)], p, neutral) + distance(input[y * w + @min(x + 2, w - 1)], p, neutral);
            const dy = distance(input[(y -| 2) * w + x], p, neutral) + distance(input[@min(y + 2, h - 1) * w + x], p, neutral);
            const northwest = input[(y -| 2) * w + (x -| 2)];
            const northeast = input[(y -| 2) * w + @min(w - 1, x + 2)];
            const southwest = input[@min(h - 1, y + 2) * w + (x -| 2)];
            const southeast = input[@min(h - 1, y + 2) * w + @min(w - 1, x + 2)];
            const d1 = distance(northwest, p, neutral) + distance(southeast, p, neutral);
            const d2 = distance(northeast, p, neutral) + distance(southwest, p, neutral);
            try t.expectEqual(m.predict(n, weights, neutral, p, 1, @min(dx, dy, d1, d2)), got);
        }
        if (w > 1) try t.expect(changed > 0);
    }
}

test "Q3 camera colour preserves narrow equal-brightness stripes and a neutral step" {
    const t = std.testing;
    const w = 41;
    const h = 43;
    var image: [w * h]Pixel = undefined;
    for (0..5) |pattern| {
        for (&image, 0..) |*p, i| {
            const x = i % w;
            const y = i / w;
            const stripe = switch (pattern) {
                0 => x,
                3 => x + y,
                4 => x + h - y,
                else => y,
            };
            // Both colours have brightness 2048 at 2:5:1 after white balance.
            p.* = if (pattern == 2 and x >= 20) .{ 2048, 4096, 2048 } else if (pattern != 2 and stripe >= 18 and stripe < 22) .{ 1280, 2048, 512 } else .{ 1024, 2048, 1024 };
        }
        const original = image;
        try filter(t.allocator, &image, w, .{ 0.5, 1, 0.5 }, 1);
        for (image, 0..) |pixel, i| {
            const x = i % w;
            const y = i / w;
            if (pattern < 3 or (x >= 2 and y >= 2 and x + 2 < w and y + 2 < h))
                try t.expectEqual(original[i], pixel);
        }
    }
}

test "Q3 camera colour reduces speckles at fixed brightness" {
    const t = std.testing;
    const w = 47;
    var image: [w * 39]Pixel = undefined;
    var prng = std.Random.DefaultPrng.init(710);
    for (&image) |*p| {
        const offset = prng.random().intRangeAtMost(u16, 0, 512);
        p.* = .{ 768 + offset, 2048, 1536 - 2 * offset };
    }
    const original = image;
    try filter(t.allocator, &image, w, .{ 0.5, 1, 0.5 }, 0);
    try t.expectEqualSlices(Pixel, &original, &image);
    try filter(t.allocator, &image, w, .{ 0.5, 1, 0.5 }, 1);
    var before: u64 = 0;
    var after: u64 = 0;
    for (original, image) |src, p| {
        before += @abs(@as(i32, src[0]) - 1024);
        after += @abs(@as(i32, p[0]) - 1024);
        try t.expect(@abs(@as(i32, p[0]) * 2 + @as(i32, p[2]) - 3072) <= 1);
        try t.expectEqual(2048, p[1]);
    }
    try t.expect(after < before / 2);
}
