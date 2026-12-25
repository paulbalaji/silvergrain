//! HE★ import colour noise after sharpening. The wide, sparse kernel
//! samples a low-pass guide so single noisy sites cannot steer the range weights.
const std = @import("std");
const scene = @import("import_scene.zig");
const sdr = @import("sdr_profile.zig");
const Pixel = [4]u16;
const Lab = @Vector(3, f64);
const Sample = struct { lab: Lab, valid: bool };
const step = 7;
const radius = 2 * step;
const span = 2 * radius + 1;

fn scale(x: Lab, f: f64) Lab {
    return x * @as(Lab, @splat(f));
}

fn sq(x: f64) f64 {
    return x * x;
}

fn read(table: *const [65536]f64, p: Pixel) Lab {
    return scene.toLab(.{ table[p[0]], table[p[1]], table[p[2]] });
}

fn spread(light: f64, sensitivity: f64) f64 {
    // Fit to low-contrast controlled Color patches. Taper at black.
    return sensitivity * (1.4 - 0.011 * light) * @min(1, light / 9);
}

fn chroma(d: Lab) f64 {
    return sq(d[1]) + sq(d[2]);
}

fn filter(rows: [5][]const Sample, x: usize, sensitivity: f64, floor: f64, coupling: f64, pixel: *Pixel, table: *const [65536]f64) void {
    for (pixel[0..3]) |v| if (v == 0 or v == 65535) return;
    const centre = rows[2][x];
    if (!centre.valid) return;
    const p = centre.lab;
    const noise = spread(p[0], sensitivity);
    var texture: f64 = 0;
    const yl = 0.5 / sq(3 + noise);
    const ab = 0.125 / sq(1 + noise);
    var a: f64 = 0;
    var b: f64 = 0;
    var weight: f64 = 0;
    for (rows, 0..) |row, j| {
        const y = @as(f64, @floatFromInt(j)) - 2;
        for (0..5) |i| {
            const dx = @as(f64, @floatFromInt(i)) - 2;
            const q = row[@min(row.len - 1, (x + i * step) -| radius)];
            const d = q.lab - p;
            if ((i == 2 and (j == 1 or j == 3)) or (j == 2 and (i == 1 or i == 3)))
                texture += chroma(d) * 0.25;
            if (!q.valid) continue;
            const w = @exp(-(sq(dx) + sq(y)) / 4.5 - yl * sq(d[0]) - ab * chroma(d));
            a += w * q.lab[1];
            b += w * q.lab[2];
            weight += w;
        }
    }
    const base = read(table, pixel.*);
    // Retain more of the original chroma where the four axial samples
    // disagree by more than the expected noise. The centre always votes.
    const variance = sq(1.2 * noise);
    const amount = floor + (1 - floor) * variance / (texture + variance + 1e-5);
    const yellow = base[2] + amount * (b / weight - base[2]);
    // At high sensitivity, blue-yellow noise also appears in sharpened
    // lightness. Compare b* against the near guide and the wider estimate.
    const light = base[0] + coupling * ((p[2] - base[2]) + (yellow - base[2]));
    const lab = [3]f64{ light, base[1] + amount * (a / weight - base[1]), yellow };
    const rgb = scene.fromLab(lab);
    if (scene.atEndpoint(rgb)) return;
    const out = scene.proPhotoCodes(rgb);
    pixel.* = .{ out[0], out[1], out[2], pixel[3] };
}

pub fn finish(allocator: std.mem.Allocator, frame: []Pixel, width: usize, iso: u16) !void {
    if (width == 0 or width > 65535 or frame.len == 0 or frame.len % width != 0) return error.InvalidDimensions;
    const height = frame.len / width;
    const sensitivity = std.math.pow(f64, @as(f64, @floatFromInt(iso)) / 100, 0.42);
    // At high sensitivity the colour variance increasingly comes from noise.
    const coupling: f64 = if (iso >= 2500) 0.21 else 0;
    const floor = std.math.clamp(@as(f64, @floatFromInt(iso)) / 2000, 0.35, 0.9);
    const table = try allocator.create([65536]f64);
    defer allocator.destroy(table);
    sdr.decodeTable(table);
    const guide = try allocator.alloc(Sample, span * width);
    defer allocator.free(guide);
    // Read each guide row before any of its three source rows is overwritten.
    for (0..height + radius) |r| {
        if (r < height) {
            const row = guide[(r % span) * width ..][0..width];
            for (row, 0..) |*dst, x| {
                const l = x -| 1;
                const h = @min(width - 1, x + 1);
                const t = (r -| 1) * width;
                const u = @min(height - 1, r + 1) * width;
                const p = scale(read(table, frame[t + l]) + read(table, frame[t + h]) + read(table, frame[u + l]) + read(table, frame[u + h]), 0.25);
                // A thin feature can fall between all four guide samples.
                // Exclude it both as a destination and as a neighbour.
                const base = read(table, frame[r * width + x]);
                dst.* = .{ .lab = p, .valid = chroma(base - p) < sq(4 + spread(p[0], sensitivity)) };
            }
        }
        if (r < radius) continue;
        const y = r - radius;
        var rows: [5][]const Sample = undefined;
        for (&rows, 0..) |*row, i| {
            const index = @min(height - 1, (y + i * step) -| radius);
            row.* = guide[(index % span) * width ..][0..width];
        }
        for (frame[y * width ..][0..width], 0..) |*pixel, x| filter(rows, x, sensitivity, floor, coupling, pixel, table);
    }
}

test "HE star colour noise preserves a thin feature and the neutral pixels around it" {
    const grey = Pixel{ 24000, 24000, 24000, 65535 };
    const stripe = scene.proPhotoCodes(scene.fromLab(.{ 40, 16, 0 }));
    var frame: [41]Pixel = @splat(grey);
    frame[20] = .{ stripe[0], stripe[1], stripe[2], 65535 };
    frame[0] = .{ 0, 5555, 12345, 65535 };
    frame[40] = .{ 23456, 65535, 23456, 65535 };
    const original = frame;
    try finish(std.testing.allocator, &frame, frame.len, 640);
    try std.testing.expectEqualSlices(Pixel, &original, &frame);
}

test "HE star guide wraps without reading corrected pixels" {
    const w = 9;
    const h = span * 2 + 3;
    var frame: [w * h]Pixel = undefined;
    var flipped: [w * h]Pixel = undefined;
    for (&frame, 0..) |*px, i| {
        const variation: u16 = @intCast(i * 139 % 1000);
        px.* = .{ 31000 + variation, 30000, 31000 - variation, 65535 };
        flipped[(h - 1 - i / w) * w + i % w] = px.*;
    }
    const before = frame;
    try finish(std.testing.allocator, &frame, w, 2800);
    try finish(std.testing.allocator, &flipped, w, 2800);
    try std.testing.expect(!std.mem.eql(u16, &frame[w * span], &before[w * span]));
    for (frame, 0..) |px, i| {
        const other = flipped[(h - 1 - i / w) * w + i % w];
        try std.testing.expectEqual(@as(u16, 65535), px[3]);
        for (px, other) |a, b| try std.testing.expect(@max(a, b) - @min(a, b) <= 1);
    }
    try std.testing.expectError(error.InvalidDimensions, finish(std.testing.allocator, &frame, 0, 400));
    try std.testing.expectError(error.InvalidDimensions, finish(std.testing.allocator, &frame, w + 1, 400));
}

test "HE star lightness tracks blue-yellow residuals only at high sensitivity" {
    const grey = scene.proPhotoCodes(scene.fromLab(.{ 50, 0, 0 }));
    const w = 33;
    const centre = (w * w - 1) / 2;
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    sdr.decodeTable(table);
    for ([_]f64{ -2, 2 }) |yellow| {
        const dot = scene.proPhotoCodes(scene.fromLab(.{ 50, 0, yellow }));
        for ([_]u16{ 640, 2500, 5600 }) |iso| {
            var frame: [w * w]Pixel = @splat(.{ grey[0], grey[1], grey[2], 65535 });
            frame[centre] = .{ dot[0], dot[1], dot[2], 65535 };
            const before = read(table, frame[centre]);
            try finish(std.testing.allocator, &frame, w, iso);
            const after = read(table, frame[centre]);
            try std.testing.expect(@abs(after[2]) < @abs(before[2]));
            const delta = if (iso == 640) 0 else 0.21 * (after[2] - 2 * before[2]);
            try std.testing.expectApproxEqAbs(before[0] + delta, after[0], 0.005);
        }
    }
}
