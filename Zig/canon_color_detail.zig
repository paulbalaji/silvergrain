//! Offline high-ISO 5D Mark IV Adobe Color probe, after the RGB16 Look.
const std = @import("std");
const window = @import("canon_color_window.zig");
const phase = @import("canon_color_phase.zig");
const scene = @import("import_scene.zig");
const quantize = @import("warp_probe.zig").quantize;
const Pixel = [3]u16;
const Lab = [3]f64;
const Table = [65536]f64;
const strip = 64;

const Frame = struct {
    src: []const Pixel,
    dst: []Pixel,
    width: usize,
    height: usize,
    rotated: bool,
    table: *const Table,

    // The CFA phase and the sampling grid are both in sensor coordinates.
    fn index(f: Frame, x: usize, y: usize) usize {
        return if (f.rotated) (f.width - 1 - x) * f.height + y else y * f.width + x;
    }

    fn read(f: Frame, x: usize, y: usize) Lab {
        const p = f.src[f.index(x, y)];
        return scene.toLab(.{ f.table[p[0]], f.table[p[1]], f.table[p[2]] });
    }

    fn blackLevel(f: Frame, allocator: std.mem.Allocator) !f64 {
        // Odd spacing samples all four phases. Limit the shift on flat fields.
        const nx = (f.width + 8) / 17;
        const ny = (f.height + 8) / 17;
        if (nx * ny < 2) return 0;
        const samples = try allocator.alloc(f64, nx * ny);
        defer allocator.free(samples);
        for (0..ny) |y| {
            for (0..nx) |x| samples[y * nx + x] = f.read(8 + 17 * x, 8 + 17 * y)[0];
        }
        std.mem.sortUnstable(f64, samples, {}, std.sort.asc(f64));
        const lower = percentile(samples, 0.005);
        return @min(3, lower, 4 * (percentile(samples, 0.01) - lower));
    }

    fn run(f: Frame, allocator: std.mem.Allocator) !void {
        const black = try f.blackLevel(allocator);
        // Six reflected pixels leave a two-pixel halo after the 9x9 surround.
        // Read both derivatives from that same unmodified correction.
        const stride = f.width + 12;
        const pitch = f.width + 4;
        const src = try allocator.alloc(Lab, stride * (strip + 12));
        defer allocator.free(src);
        const stats = try allocator.alloc(window.Stats, pitch * (strip + 4));
        defer allocator.free(stats);
        const corrected = try allocator.alloc(Lab, stats.len);
        defer allocator.free(corrected);
        var first: usize = 0;
        while (first < f.height) : (first += strip) {
            const count = @min(strip, f.height - first);
            for (0..count + 12) |y| {
                const sy = reflect(first + y, f.height);
                for (0..stride) |x| src[y * stride + x] = f.read(reflect(x, f.width), sy);
            }
            const band = stats[0 .. pitch * (count + 4)];
            try window.measure(allocator, src[0 .. stride * (count + 12)], stride, band);
            for (0..count + 4) |y| {
                for (0..pitch) |x| {
                    const i = y * pitch + x;
                    const j = (y + 4) * stride + x + 4;
                    const delta = phase.predict(src, stride, j, y & 1, x & 1, band[i].mean);
                    for (0..3) |c| corrected[i][c] = src[j][c] + band[i].amount * delta[c] / (1 + sq(delta[c] / 16));
                }
            }
            for (0..count) |y| {
                for (0..f.width) |x| {
                    const i = (y + 2) * pitch + x + 2;
                    const dst = f.index(x, first + y);
                    const result = adjust(corrected, i, pitch, band[i], black);
                    f.dst[dst] = encode(result, f.src[dst]);
                }
            }
        }
    }
};

fn reflect(i: usize, n: usize) usize {
    if (i < 6) return 6 - i;
    const x = i - 6;
    return if (x < n) x else 2 * (n - 1) - x;
}

fn percentile(sorted: []const f64, fraction: f64) f64 {
    const position = @as(f64, @floatFromInt(sorted.len - 1)) * fraction;
    const i: usize = @intFromFloat(position);
    const t = position - @as(f64, @floatFromInt(i));
    const a = sorted[i];
    const b = sorted[i + 1];
    return if (t < 0.5) a + (b - a) * t else b - (b - a) * (1 - t);
}

fn sq(x: f64) f64 {
    return x * x;
}

fn unit(x: f64) f64 {
    return std.math.clamp(x, 0, 1);
}

fn flux(a: Lab, b: Lab) [2]f64 {
    const u = b[1] - a[1];
    const v = b[2] - a[2];
    const limit = 1 + (sq(u) + sq(v)) / sq(0.27);
    return .{ u / limit, v / limit };
}

fn adjust(src: []const Lab, i: usize, pitch: usize, stats: window.Stats, black: f64) Lab {
    var lab = src[i];
    const amount = stats.amount;
    inline for (.{ pitch, 1 }) |step| {
        const prev = flux(src[i - step], src[i]);
        const next = flux(src[i], src[i + step]);
        for (0..2) |c| lab[c + 1] -= amount * 0.625 * (next[c] - prev[c]);
    }
    const l = lab[0];
    const s = stats.mean[0];
    const mid = 0.375 * @exp(-sq((l - 64) / 14));
    const toe = 0.5 * black * (l / 16) * @exp(-sq((l - 16) / 16)) +
        0.06 * black * (s / 10) * @exp(-sq((s - 8) / 9));
    const shoulder = 0.025 * sq(unit((s - 90) / 8));
    lab[0] += amount * (mid - toe - shoulder);
    const gain = 0.04 * (1 + black / 3);
    const ramp = unit((s - 3) / 10) * unit((64 - s) / 40);
    for (1..3) |c| lab[c] += amount * ramp * (stats.mean[c] * gain);
    return lab;
}

fn encode(lab: Lab, original: Pixel) Pixel {
    var rgb: Pixel = undefined;
    for (scene.fromLab(lab), original, &rgb) |v, old, *code| {
        if (old == 0 or old == 65535) return original;
        code.* = quantize(std.math.pow(f64, unit(v), 256.0 / 461.0) * 65535);
        if (code.* == 0 or code.* == 65535) return original;
    }
    return rgb;
}

// Disjoint, contiguous ProPhoto RGB16 buffers in upright order.
pub export fn sg_canon_color_detail(input: [*]const Pixel, output: [*]Pixel, width: usize, height: usize, orientation: u16) c_int {
    if ((orientation != 1 and orientation != 8) or width < 7 or height < 7 or width > 6720 or height > 6720) return 1;
    const allocator = std.heap.page_allocator;
    const table = allocator.create(Table) catch return 2;
    defer allocator.destroy(table);
    for (table, 0..) |*v, i| v.* = std.math.pow(f64, @as(f64, @floatFromInt(i)) / 65535, 461.0 / 256.0);
    const rotated = orientation == 8;
    const f: Frame = .{
        .src = input[0 .. width * height],
        .dst = output[0 .. width * height],
        .width = if (rotated) height else width,
        .height = if (rotated) width else height,
        .rotated = rotated,
        .table = table,
    };
    f.run(allocator) catch return 2;
    return 0;
}

test "5D IV Color protects the whole pixel at either endpoint" {
    const a = Pixel{ 23000, 34000, 45000 };
    try std.testing.expectEqual(a, encode(.{ 50, -200, 0 }, a));
    try std.testing.expectEqual(a, encode(.{ 50, 0, -200 }, a));
    const b = Pixel{ 1, 65535, 3 };
    try std.testing.expectEqual(b, encode(.{ 50, 0, 0 }, b));
}
