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
    width: usize,
    height: usize,
    rotated: bool,
    perturbed: bool,
    table: *const Table,

    // The CFA phase and the sampling grid are both in sensor coordinates.
    fn index(f: Frame, x: usize, y: usize) usize {
        return if (f.rotated) (f.width - 1 - x) * f.height + y else y * f.width + x;
    }

    fn read(f: Frame, input: anytype, x: usize, y: usize) Lab {
        const p = input[f.index(x, y)];
        return scene.toLab(.{ f.table[p[0]], f.table[p[1]], f.table[p[2]] });
    }

    fn blackLevel(f: Frame, allocator: std.mem.Allocator, input: anytype) !f64 {
        // Odd spacing samples all four phases. Limit the shift on flat fields.
        const nx = (f.width + 8) / 17;
        const ny = (f.height + 8) / 17;
        if (nx * ny < 2) return 0;
        const samples = try allocator.alloc(f64, nx * ny);
        defer allocator.free(samples);
        for (0..ny) |y| {
            for (0..nx) |x| samples[y * nx + x] = f.read(input, 8 + 17 * x, 8 + 17 * y)[0];
        }
        std.mem.sortUnstable(f64, samples, {}, std.sort.asc(f64));
        const lower = percentile(samples, 0.005);
        return @min(3, lower, 4 * (percentile(samples, 0.01) - lower));
    }

    fn run(f: Frame, allocator: std.mem.Allocator, input: anytype, output: anytype) !void {
        const black = try f.blackLevel(allocator, input);
        const in_place = input.ptr == output.ptr;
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
                const row = src[y * stride ..][0..stride];
                if (in_place and sy < first) {
                    // The previous strip still holds the original six Lab rows.
                    // A short final strip can reflect back into them at both ends.
                    const previous = strip + 6 - (first - sy);
                    @memcpy(row, src[previous * stride ..][0..stride]);
                } else {
                    for (row, 0..) |*p, x| p.* = f.read(input, reflect(x, f.width), sy);
                }
            }
            const band = stats[0 .. pitch * (count + 4)];
            try window.measure(allocator, src[0 .. stride * (count + 12)], stride, band, f.perturbed);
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
                    const result = adjust(corrected, i, pitch, band[i], black, f.perturbed);
                    const original = input[dst][0..3].*;
                    output[dst][0..3].* = encode(result, original);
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

fn flux(a: Lab, b: Lab, perturbed: bool) [2]f64 {
    const u = b[1] - a[1];
    const v = b[2] - a[2];
    // With the wider +1 EV filter, taper the chroma correction more
    // steeply on opposite sides of the measured weak-step threshold.
    const ratio = (sq(u) + sq(v)) / sq(0.27);
    const limit = 1 + (if (perturbed) sq(ratio) else ratio);
    return .{ u / limit, v / limit };
}

fn adjust(src: []const Lab, i: usize, pitch: usize, stats: window.Stats, black: f64, perturbed: bool) Lab {
    var lab = src[i];
    const amount = stats.amount;
    inline for (.{ pitch, 1 }) |step| {
        const prev = flux(src[i - step], src[i], perturbed);
        const next = flux(src[i], src[i + step], perturbed);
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

fn process(allocator: std.mem.Allocator, input: anytype, output: anytype, width: usize, height: usize, orientation: u16, perturbed: bool) !void {
    if (orientation != 1 and orientation != 8) return error.InvalidOrientation;
    if (width < 7 or height < 7 or width > 6720 or height > 6720) return error.InvalidDimensions;
    const table = try allocator.create(Table);
    defer allocator.destroy(table);
    for (table, 0..) |*v, i| v.* = std.math.pow(f64, @as(f64, @floatFromInt(i)) / 65535, 461.0 / 256.0);
    const rotated = orientation == 8;
    const f: Frame = .{
        .width = if (rotated) height else width,
        .height = if (rotated) width else height,
        .rotated = rotated,
        .perturbed = perturbed,
        .table = table,
    };
    try f.run(allocator, input[0 .. width * height], output[0 .. width * height]);
}

/// Apply the same correction to upright ProPhoto RGBA16, leaving alpha intact.
pub fn finish(allocator: std.mem.Allocator, pixels: [][4]u16, width: usize, orientation: u16, perturbed: bool) !void {
    if (width == 0 or pixels.len % width != 0) return error.InvalidDimensions;
    try process(allocator, pixels.ptr, pixels.ptr, width, pixels.len / width, orientation, perturbed);
}

// Disjoint, contiguous ProPhoto RGB16 buffers in upright order.
pub export fn sg_canon_color_detail(input: [*]const Pixel, output: [*]Pixel, width: usize, height: usize, orientation: u16) c_int {
    process(std.heap.page_allocator, input, output, width, height, orientation, false) catch |err| return if (err == error.OutOfMemory) 2 else 1;
    return 0;
}

test "5D IV Color protects the whole pixel at either endpoint" {
    const a = Pixel{ 23000, 34000, 45000 };
    try std.testing.expectEqual(a, encode(.{ 50, -200, 0 }, a));
    try std.testing.expectEqual(a, encode(.{ 50, 0, -200 }, a));
    const b = Pixel{ 1, 65535, 3 };
    try std.testing.expectEqual(b, encode(.{ 50, 0, 0 }, b));
}

test "5D IV Color in-place RGBA matches disjoint RGB across strips and a one-row tail" {
    const w = 17;
    const h = 2 * strip + 1;
    var input: [w * h]Pixel = undefined;
    for (&input, 0..) |*p, i| {
        for (p, 0..) |*v, c| v.* = @intCast(14000 + i * (i + 37 * c + 1) % 5500);
    }
    input[63 * w + 5][1] = 0;
    input[64 * w + 6][2] = 65535;
    var expected: [input.len]Pixel = undefined;
    var pixels: [input.len][4]u16 = undefined;
    for ([_]u16{ 1, 8 }) |orientation| {
        const width: usize = if (orientation == 8) h else w;
        for (&pixels, input, 0..) |*p, rgb, i| p.* = .{ rgb[0], rgb[1], rgb[2], @intCast(i) };
        try std.testing.expectEqual(@as(c_int, 0), sg_canon_color_detail(&input, &expected, width, input.len / width, orientation));
        try std.testing.expect(!std.mem.eql(Pixel, &input, &expected));
        try finish(std.testing.allocator, &pixels, width, orientation, false);
        for (pixels, expected, 0..) |p, rgb, i| {
            try std.testing.expectEqual(rgb, p[0..3].*);
            try std.testing.expectEqual(@as(u16, @intCast(i)), p[3]);
        }
    }
}

test "5D IV Color at one stop restores weaker chroma steps and limits stronger ones" {
    const origin: Lab = .{ 40, 0, 0 };
    const small: Lab = .{ 40, 0.135, 0 };
    const large: Lab = .{ 40, 0, 0.54 };
    try std.testing.expect(flux(origin, small, true)[0] > flux(origin, small, false)[0]);
    try std.testing.expect(flux(origin, large, true)[1] < flux(origin, large, false)[1]);
    try std.testing.expectEqual([2]f64{ 0, 0 }, flux(origin, .{ 60, 0, 0 }, true));
}
