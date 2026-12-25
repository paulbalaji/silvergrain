//! Controlled SDR Monochrome for lossless Nikon ZR and Sony α7 IV.
const std = @import("std");
const detail = @import("mono_detail.zig");
const scene = @import("import_scene.zig");
const sdr = @import("sdr_profile.zig");
const Pixel = [4]u16;

pub const Mode = enum {
    zr,
    a7iv,
    a7iv_plus,
    a7iv_lossless,
    a7iv_lossless_plus,

    fn shadowFloor(self: Mode) f32 {
        return switch (self) {
            .zr => unreachable,
            .a7iv => 16,
            .a7iv_plus => 8,
            .a7iv_lossless => 18,
            .a7iv_lossless_plus => 24,
        };
    }
};

const Source = struct {
    mode: Mode,
    pixels: []const Pixel,
    width: usize,
    table: []const f32,

    fn light(self: Source, x: usize, y: usize) f32 {
        return self.table[self.pixels[y * self.width + x][0]];
    }

    // Reduce isolated peaks without softening the broader contrast signal.
    // Use the original RGB16 plane for every neighbour, including at the edges.
    fn estimate(self: Source, x: usize, y: usize, signal: f32) f32 {
        const cols = detail.reflectedTaps(x, self.width);
        const rows = detail.reflectedTaps(y, self.pixels.len / self.width);
        const c = self.light(x, y);
        if (c == 0 or c == 100) return c;
        var near: f32 = 0;
        var diagonal: f32 = 0;
        var far: f32 = 0;
        var energy: f32 = 0;
        inline for (.{ 1, 3 }, .{ 0, 4 }) |i, j| {
            const a = c - self.light(cols[i], y);
            const b = c - self.light(x, rows[i]);
            near += a + b;
            energy += a * a + b * b;
            diagonal += (c - self.light(cols[i], rows[1])) + (c - self.light(cols[i], rows[3]));
            far += (c - self.light(cols[j], y)) + (c - self.light(x, rows[j]));
        }
        const mean_square = energy / 4;
        const fine = (0.14 * near - 0.06 * far + 0.10 * (near + diagonal) / (1 + mean_square)) / 4;
        // On compressed ARW, boosting the broad signal in shadows can obscure
        // faint transitions. Delay it until the fine correction has faded in.
        const gain = switch (self.mode) {
            .zr => @min(1, c / 18, @max(0, (88 - c) / 24)) * (0.105 - 0.00047 * c),
            .a7iv, .a7iv_plus => blk: {
                // Keep dark-side gain low at both exposures. A stronger lift
                // at zero flattens the change in brightness through +1 EV.
                const plus = self.mode == .a7iv_plus;
                const ramp = if (plus) (c - 16) / 28 else (c - 28) / 20;
                const strength: f32 = if (signal <= 0) 0.005 else if (plus) 0.04 else 0.015;
                break :blk std.math.clamp(@min(ramp, (88 - c) / 24), 0, 1) * strength;
            },
            .a7iv_lossless, .a7iv_lossless_plus => blk: {
                // The zoom samples need less smoothing than compressed ARW.
                // At +1 EV leave the dark side of the broad signal alone.
                const plus = self.mode == .a7iv_lossless_plus;
                const ramp = (c - self.mode.shadowFloor()) / 16;
                const strength: f32 = if (plus)
                    (if (signal > 0) 0.01 else 0)
                else
                    (if (signal > 0) 0.005 else 0.01);
                break :blk std.math.clamp(@min(ramp, (88 - c) / 24), 0, 1) * strength;
            },
        };
        const scale: f32 = switch (self.mode) {
            .a7iv_lossless => 0.30,
            .a7iv_lossless_plus => 0.40,
            else => 1,
        };
        const value = c + gain * signal - scale * fine / (1 + mean_square / 64);
        return if (value > 0 and value < 100) value else c;
    }
};

fn luminance(l: f32) f32 {
    const f = (l + 16) / 116;
    return if (l > 8) f * f * f else l * (27.0 / 24389.0);
}

// Restore small differences in textured areas, especially shadows. Both isolated weak
// edges in smooth areas and neighbours across a strong edge get little gain.
fn restore(light: []const f32, i: usize, width: usize) f32 {
    const c = light[i];
    if (c == 0 or c == 100) return c;
    const y = luminance(c);
    const x = i % width;
    var activity: f32 = 0;
    var change: f32 = 0;
    const adjacent = [_]usize{
        if (x == 0) i else i - 1,
        if (x + 1 == width) i else i + 1,
        if (i < width) i else i - width,
        if (i + width >= light.len) i else i + width,
    };
    for (adjacent) |j| {
        const dy = (y - luminance(light[j])) / 0.0004;
        const weight = 1 / (1 + dy * dy);
        activity += dy * dy;
        change += (c - light[j]) * weight * weight;
    }
    const strength = 0.08 + 0.17 * std.math.clamp((25 - c) / 11, 0, 1);
    return c + strength * activity / (activity + 12) * change;
}

fn smooth(t: f32) f32 {
    const x = std.math.clamp(t, 0, 1);
    return x * x * (3 - 2 * x);
}

pub fn finish(allocator: std.mem.Allocator, pixels: []Pixel, width: usize, mode: Mode) !void {
    const table = try allocator.alloc(f32, 65536);
    defer allocator.free(table);
    for (table, 0..) |*out, i| {
        const v = std.math.pow(f64, @as(f64, @floatFromInt(i)) / 65535, 461.0 / 256.0);
        out.* = @floatCast(scene.toLab(@splat(v))[0]);
    }
    const light = try allocator.alloc(f32, pixels.len);
    defer allocator.free(light);
    for (pixels, light) |p, *v| v.* = table[p[0]];
    try detail.contrast(light, width);
    const src = Source{ .mode = mode, .pixels = pixels, .table = table, .width = width };
    for (0..light.len / width) |y| {
        for (light[y * width ..][0..width], 0..) |*v, x| v.* = src.estimate(x, y, v.*);
    }
    for (pixels, 0..) |*p, i| {
        if (p[0] == 0 or p[0] == 65535) continue;
        var value = restore(light, i, width);
        if (mode != .zr) {
            // Keep the original codes in deep shadows and bright flat fields.
            const original = table[p[0]];
            const floor = mode.shadowFloor();
            if (original <= floor or original >= 92) continue;
            const blend = smooth((92 - original) / 12) * smooth((original - floor) / 12);
            value = original + blend * (value - original);
            if (value == original or value <= 0 or value >= 100) continue;
        }
        const code = sdr.proPhoto(scene.fromLab(.{ value, 0, 0 })[0]);
        if (code != 0 and code != 65535) p.* = .{ code, code, code, p[3] };
    }
}

test "ZR Monochrome keeps a constant field at the original code" {
    var frame: [65 * 69]Pixel = @splat(.{ 32123, 32123, 32123, 222 });
    const before = frame;
    try finish(std.testing.allocator, &frame, 65, .zr);
    try std.testing.expectEqualSlices(Pixel, &before, &frame);
}

test "ZR Monochrome preserves endpoints, equal channels and alpha across textured borders" {
    var frame: [64 * 65]Pixel = undefined;
    for (&frame, 0..) |*p, i| {
        const code: u16 = switch (i % 31) {
            0 => 0,
            1 => 65535,
            else => @intCast(3500 + (i * 119) % 53000),
        };
        p.* = .{ code, code, code, @intCast(i) };
    }
    const before = frame;
    try finish(std.testing.allocator, &frame, 64, .zr);
    var changed: usize = 0;
    for (frame, before) |p, q| {
        try std.testing.expectEqual(q[3], p[3]);
        try std.testing.expect(p[0] == p[1] and p[1] == p[2]);
        try std.testing.expectEqual(q[0] == 0, p[0] == 0);
        try std.testing.expectEqual(q[0] == 65535, p[0] == 65535);
        if (p[0] != q[0]) changed += 1;
    }
    try std.testing.expect(changed > frame.len / 2);
}

test "ZR shadow detail ignores the opposite side of a row break" {
    var light: [9]f32 = @splat(12);
    light[2] = 12.1;
    try std.testing.expectEqual(@as(f32, 12), restore(&light, 3, 3));
    light[4] = 11.9;
    try std.testing.expect(restore(&light, 3, 3) < 12.001);
    light[6] = 16;
    try std.testing.expect(restore(&light, 3, 3) > 12.01);
}

test "ZR contrast tapers before the highlight plateau and preserves shadow detail" {
    const frame: [25]Pixel = @splat(.{ 0, 0, 0, 0 });
    var table = [_]f32{76};
    const src = Source{ .mode = .zr, .pixels = &frame, .width = 5, .table = &table };
    try std.testing.expectApproxEqAbs(@as(f32, 76.3464), src.estimate(0, 4, 10), 0.00001);
    table[0] = 88;
    try std.testing.expectEqual(@as(f32, 88), src.estimate(4, 0, 10));
    table[0] = 9;
    try std.testing.expectApproxEqAbs(@as(f32, 8.49615), src.estimate(2, 2, -10), 0.00001);
}

test "compressed Sony delays broad contrast and uses less gain on the dark side" {
    const frame: [25]Pixel = @splat(.{ 0, 0, 0, 0 });
    var table = [_]f32{28};
    const src = Source{ .mode = .a7iv, .pixels = &frame, .width = 5, .table = &table };
    try std.testing.expectEqual(@as(f32, 28), src.estimate(0, 0, 10));
    var plus = src;
    plus.mode = .a7iv_plus;
    table[0] = 44;
    try std.testing.expectApproxEqAbs(@as(f32, 44.4), plus.estimate(0, 0, 10), 0.00001);
    try std.testing.expectApproxEqAbs(@as(f32, 43.95), plus.estimate(0, 0, -10), 0.00001);
    table[0] = 48;
    try std.testing.expectApproxEqAbs(@as(f32, 48.15), src.estimate(2, 2, 10), 0.00001);
    try std.testing.expectApproxEqAbs(@as(f32, 47.95), src.estimate(2, 2, -10), 0.00001);
    table[0] = 88;
    try std.testing.expectEqual(@as(f32, 88), src.estimate(4, 4, -10));
}

test "lossless Sony preserves the dark side at +1 EV and delays the shadow ramp" {
    const frame: [25]Pixel = @splat(.{ 0, 0, 0, 0 });
    var table = [_]f32{24};
    const src = Source{ .mode = .a7iv_lossless, .pixels = &frame, .width = 5, .table = &table };
    var plus = src;
    plus.mode = .a7iv_lossless_plus;
    try std.testing.expectEqual(@as(f32, 24), plus.estimate(0, 4, 10));
    try std.testing.expect(src.estimate(0, 4, 10) > 24);
    table[0] = 48;
    try std.testing.expectApproxEqAbs(@as(f32, 48.05), src.estimate(2, 2, 10), 0.00001);
    try std.testing.expectApproxEqAbs(@as(f32, 47.9), src.estimate(2, 2, -10), 0.00001);
    try std.testing.expectApproxEqAbs(@as(f32, 48.1), plus.estimate(2, 2, 10), 0.00001);
    try std.testing.expectEqual(@as(f32, 48), plus.estimate(2, 2, -10));
}

test "Sony keeps shadow and highlight codes around textured midtones" {
    var frame: [65 * 67]Pixel = undefined;
    const codes = [_]u16{ 0, 4000, 5200, 29000, 31500, 44000, 62000, 65535 };
    for (&frame, 0..) |*p, i| {
        const code = codes[i % codes.len];
        p.* = .{ code, code, code, @intCast(i) };
    }
    const before = frame;
    for ([_]Mode{ .a7iv, .a7iv_plus, .a7iv_lossless, .a7iv_lossless_plus }) |mode| {
        frame = before;
        try finish(std.testing.allocator, &frame, 65, mode);
        var changed: usize = 0;
        for (before, frame) |a, b| {
            if (a[0] <= 4000 or (mode != .a7iv_plus and a[0] == 5200) or a[0] >= 62000) try std.testing.expectEqual(a, b);
            try std.testing.expectEqual(a[3], b[3]);
            try std.testing.expect(b[0] == b[1] and b[1] == b[2]);
            if (a[0] != b[0]) changed += 1;
        }
        try std.testing.expect(changed > 0);
    }
}
