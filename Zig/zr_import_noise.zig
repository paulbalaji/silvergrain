//! HE★ import colour noise after sharpening. The wide, sparse kernel
//! samples a low-pass guide so single noisy sites cannot steer the range weights.
const std = @import("std");
const scene = @import("import_scene.zig");
const sdr = @import("sdr_profile.zig");
const detail = @import("mono_detail.zig");
const Pixel = [4]u16;
const Lab = @Vector(3, f64);
const Sample = struct { lab: [3]f64, valid: bool };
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
    const p: Lab = centre.lab;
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
            const d = @as(Lab, q.lab) - p;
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

// The 14-pixel guide radius includes an extra diagonal sample on each
// side. Delay writing those columns until adjacent strips have joined.
const halo = radius + 1;
const Region = struct { first: usize = 0, last: usize = 0 };

pub fn finish(allocator: std.mem.Allocator, frame: []Pixel, width: usize, iso: u16) !void {
    if (width == 0 or width > 65535 or frame.len == 0 or frame.len % width != 0) return error.InvalidDimensions;
    const parallel = !@import("builtin").single_threaded and width >= 2 * halo * detail.max_workers;
    process(allocator, frame, width, iso, parallel) catch |err| {
        if (!parallel) return err;
        // All allocations precede filtering, so a single strip can retry.
        return process(allocator, frame, width, iso, false);
    };
}

fn process(allocator: std.mem.Allocator, frame: []Pixel, width: usize, iso: u16, parallel: bool) !void {
    const table = try allocator.create([65536]f64);
    defer allocator.destroy(table);
    sdr.decodeTable(table);
    const height = frame.len / width;
    const extra: usize = if (parallel) 2 * halo * detail.max_workers else 0;
    const guides = try allocator.alloc(Sample, span * (width + extra));
    defer allocator.free(guides);
    const decoded = try allocator.alloc([3]f64, 3 * (width + extra + 2));
    defer allocator.free(decoded);
    const saved = try allocator.alloc(Pixel, height * extra);
    defer allocator.free(saved);
    var job = Job{
        .frame = frame,
        .width = width,
        .table = table,
        .guides = guides,
        .decoded = decoded,
        .saved = saved,
        .sensitivity = std.math.pow(f64, @as(f64, @floatFromInt(iso)) / 100, 0.42),
        .floor = std.math.clamp(@as(f64, @floatFromInt(iso)) / 2000, 0.35, 0.9),
        .coupling = if (iso >= 2500) 0.21 else 0,
    };
    // Partition columns to keep the combined width of the guide rings
    // close to one scanline, even on a full-size parallel render.
    detail.runRows(width, parallel, Job.run, .{&job});
    if (parallel) for (job.regions, 0..) |region, worker| {
        if (region.last == 0) break;
        for (0..height) |y| {
            const row = frame[y * width ..][0..width];
            const border = saved[(worker * height + y) * 2 * halo ..][0 .. 2 * halo];
            @memcpy(row[region.first..][0..halo], border[0..halo]);
            @memcpy(row[region.last - halo .. region.last], border[halo..]);
        }
    };
}

const Job = struct {
    frame: []Pixel,
    width: usize,
    table: *const [65536]f64,
    guides: []Sample,
    decoded: [][3]f64,
    saved: []Pixel,
    sensitivity: f64,
    floor: f64,
    coupling: f64,
    regions: [detail.max_workers]Region = @splat(.{}),

    fn decode(self: *const Job, row: [][3]f64, y: usize, left: usize) void {
        const line = self.frame[y * self.width ..][0..self.width];
        for (row, left..) |*p, x| p.* = read(self.table, line[@min(line.len - 1, x -| 1)]);
    }

    fn run(self: *Job, worker: usize, first: usize, last: usize) void {
        self.regions[worker] = .{ .first = first, .last = last };
        const height = self.frame.len / self.width;
        const left = first -| radius;
        const cols = @min(last + radius, self.width) - left;
        const stride = cols + 2;
        const offset = first + worker * 2 * halo;
        const guide = self.guides[offset * span ..][0 .. cols * span];
        const rgb = self.decoded[offset * 3 ..][0 .. stride * 3];
        self.decode(rgb[0..stride], 0, left);
        @memcpy(rgb[stride..][0..stride], rgb[0..stride]);
        for (0..height + radius) |r| {
            if (r < height) {
                const t = rgb[(r % 3) * stride ..][0..stride];
                const mid = rgb[((r + 1) % 3) * stride ..][0..stride];
                const b = rgb[((r + 2) % 3) * stride ..][0..stride];
                self.decode(b, @min(r + 1, height - 1), left);
                const row = guide[(r % span) * cols ..][0..cols];
                for (row, 0..) |*dst, x| {
                    const p = scale(@as(Lab, t[x]) + t[x + 2] + b[x] + b[x + 2], 0.25);
                    // Reject thin features missed by the diagonal samples.
                    dst.* = .{ .lab = p, .valid = chroma(@as(Lab, mid[x + 1]) - p) < sq(4 + spread(p[0], self.sensitivity)) };
                }
            }
            if (r < radius) continue;
            const y = r - radius;
            var rows: [5][]const Sample = undefined;
            for (&rows, 0..) |*row, i| {
                const index = @min(height - 1, (y + i * step) -| radius);
                row.* = guide[(index % span) * cols ..][0..cols];
            }
            const line = self.frame[y * self.width ..][first..last];
            for (line, first..) |*pixel, x| {
                var result = pixel.*;
                filter(rows, x - left, self.sensitivity, self.floor, self.coupling, &result, self.table);
                if (self.saved.len != 0 and (x < first + halo or x >= last - halo)) {
                    const i = if (x < first + halo) x - first else x + 2 * halo - last;
                    self.saved[(worker * height + y) * 2 * halo + i] = result;
                } else pixel.* = result;
            }
        }
    }
};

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

test "HE star parallel strips match the serial ring across uneven seams" {
    const w = 2 * span * detail.max_workers + 5;
    const h = 35;
    var serial: [w * h]Pixel = undefined;
    for (&serial, 0..) |*px, i| {
        const variation: u16 = @intCast(i * 139 % 1000);
        px.* = .{ 31000 + variation, 30000, 31000 - variation, @intCast(i) };
        if (i % 101 == 0) px[2] = 65535;
    }
    const original = serial;
    for ([_]u16{ 400, 2800 }) |iso| {
        serial = original;
        var parallel = original;
        try process(std.testing.allocator, &serial, w, iso, false);
        try process(std.testing.allocator, &parallel, w, iso, true);
        try std.testing.expect(!std.mem.eql(u8, std.mem.asBytes(&original), std.mem.asBytes(&serial)));
        try std.testing.expectEqualSlices(Pixel, &serial, &parallel);
    }
}
