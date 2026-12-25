//! Offline SDR comparison for the embedded Apple ProRaw import.
//! Adobe Standard, Adobe Color and Monochrome use the separate SDR path.
const std = @import("std");
const phone = @import("iphone_dng.zig");
const frame = @import("iphone_frame.zig");
const Profile = @import("iphone_profile.zig").Profile;
const scene = @import("import_scene.zig");
const matrix = @import("dcp_matrix.zig");
const neutral = @import("dcp_neutral.zig");
const Pixel = [3]f64;
const Matrix = [9]f64;
const Camera = [3]u16;
const width = frame.width;
const height = frame.height;

fn transform(input: *const phone.Input) !Matrix {
    // These DNGs store unity-neutral RGB. Solve the white in the space
    // of the embedded ColorMatrix tags, then undo AnalogBalance once.
    var reciprocal: Pixel = undefined;
    for (&reciprocal, input.analog) |*v, gain| v.* = 1 / gain;
    const white = try matrix.cameraWhite(reciprocal);
    var m = try neutral.cameraToProPhoto(.{
        .matrix1 = input.first,
        .matrix2 = input.second,
        .illuminant1 = 17,
        .illuminant2 = 21,
    }, white);
    for (&m, 0..) |*v, i| v.* *= white[i % 3];
    return m;
}

fn linear(m: Matrix, camera: Camera, exposure: f64) Pixel {
    const r: f64 = @floatFromInt(camera[0]);
    const g: f64 = @floatFromInt(camera[1]);
    const b: f64 = @floatFromInt(camera[2]);
    var values: Pixel = undefined;
    for (&values, 0..) |*v, i| {
        const row = m[3 * i ..][0..3];
        v.* = @max(0, (r * row[0] + g * row[1] + b * row[2]) * (exposure / 65535));
    }
    return values;
}

const Sample = struct {
    rgb: Pixel,
    lab: Pixel,
};

// Horizontal partial sums for separable kernels. The 3 and 5 tap
// binomials isolate fine lightness detail. A 7 tap tent averages
// chroma over a larger area where there is little lightness detail.
const Vec = @Vector(3, f64);
const small = [7]f64{ 0, 0, 1, 2, 1, 0, 0 };
const medium = [7]f64{ 0, 1, 4, 6, 4, 1, 0 };
const large = [7]f64{ 1, 2, 3, 4, 3, 2, 1 };

const Sums = struct {
    low: f64 = std.math.inf(f64),
    high: f64 = -std.math.inf(f64),
    narrow: f64 = 0,
    square: f64 = 0,
    mid: Vec = @splat(0),
    wide: Vec = @splat(0),

    fn add(self: *Sums, other: Sums, comptime i: usize) void {
        if (medium[i] > 0) {
            self.low = @min(self.low, other.low);
            self.high = @max(self.high, other.high);
        }
        self.narrow += small[i] * other.narrow;
        self.square += medium[i] * other.square;
        self.mid += @as(Vec, @splat(medium[i])) * other.mid;
        self.wide += @as(Vec, @splat(large[i])) * other.wide;
    }
};

const Site = struct {
    sample: Sample,
    sums: Sums,
};

fn horizontal(row: []const Sample, x: usize) Site {
    var sums = Sums{};
    inline for (0..7) |i| {
        const lab = row[@min((x + i) -| 3, row.len - 1)].lab;
        sums.add(.{ .low = lab[0], .high = lab[0], .narrow = lab[0], .square = lab[0] * lab[0], .mid = lab, .wide = lab }, i);
    }
    return .{ .sample = row[x], .sums = sums };
}

fn detail(rows: [7][]const Site, x: usize) Pixel {
    const sample = rows[3][x].sample;
    if (scene.atEndpoint(sample.rgb)) return sample.rgb;
    var sums = Sums{};
    inline for (0..7) |i| sums.add(rows[i][x].sums, i);
    const mid = sums.mid / @as(Vec, @splat(256));
    const wide = sums.wide / @as(Vec, @splat(256));
    const l = sample.lab[0];
    const variance = @max(0, sums.square / 256 - mid[0] * mid[0]);
    // Half an L* unit of local standard deviation gives equal weights.
    const flat = 0.25 / (variance + 0.25);
    const fine = l - 2 * (sums.narrow / 16) + mid[0];
    const band = l - mid[0] - (0.125 + 0.625 * flat) * fine;
    const limit = 6.25;
    const change = (2.25 - 1.125 * flat) * band / @sqrt(1 + band * band / (limit * limit));
    // Fade out overshoot on high-contrast steps. By 60 L* the result
    // must lie inside the range of the five-tap lightness kernel.
    const bound = std.math.clamp(l + change, sums.low, sums.high);
    const guard = std.math.clamp((sums.high - sums.low - 48) / 12, 0, 1);
    const boost = change + guard * (bound - l - change);
    const mean = mid + @as(Vec, @splat(flat)) * (wide - mid);
    const scale = @max(0, 1 + 1.375 * (0.5 * (l - mean[0]) + 0.25 * boost) / (mean[0] + 16));
    const rgb = scene.fromLab(.{ l + boost, mean[1] * scale, mean[2] * scale });
    return if (scene.atEndpoint(rgb)) sample.rgb else rgb;
}

const Scratch = struct {
    row: [width]Sample,
    ring: [7][width]Site,
};

// Both offsets are empirical. Compress the last 4% of the linear
// range slightly, keeping the mapping continuous into overexposure.
fn level(value: f64) f64 {
    const black = 0.005;
    const v = (value - black) / (1 - black);
    const shoulder = 0.002 * std.math.clamp((v - 0.96) / 0.04, 0, 1);
    return std.math.clamp(v - shoulder, 0, 1);
}

const Render = struct {
    profile: Profile,
    m: Matrix,
    exposure: f64,
    camera: []const Camera,
    output: [][4]u16,

    fn row(self: *const Render, y: usize, dst: []Sample) void {
        for (dst, self.camera[y * width ..][0..width], 0..) |*out, c, x| {
            var rgb = linear(self.m, c, self.exposure);
            const gain = self.profile.gain(x, y, rgb);
            // Preserve over-range values until after gain and compression.
            for (&rgb) |*v| v.* = level(v.* * gain);
            const toned = self.profile.curve.apply(rgb);
            out.* = .{ .rgb = toned, .lab = scene.toLab(toned) };
        }
    }

    fn strip(self: *const Render, start: usize, stop: usize, scratch: *Scratch) void {
        const encode = @import("sdr_profile.zig").proPhotoCodes;
        // Read three rows beyond each strip, clamping only at image edges.
        for (start..stop + 6) |i| {
            self.row(@min(i -| 3, height - 1), &scratch.row);
            for (&scratch.ring[i % 7], 0..) |*site, x| site.* = horizontal(&scratch.row, x);
            if (i < start + 6) continue;
            const y = i - 6;
            var rows: [7][]const Site = undefined;
            for (&rows, 0..) |*r, j| r.* = &scratch.ring[(y + j) % 7];
            for (self.output[y * width ..][0..width], 0..) |*out, x| {
                const codes = encode(detail(rows, x));
                out.* = .{ codes[0], codes[1], codes[2], 65535 };
            }
        }
    }

    fn run(self: *const Render, allocator: std.mem.Allocator) !void {
        const count = 8;
        const scratch = try allocator.alloc(Scratch, count);
        defer allocator.free(scratch);
        var threads: [count - 1]std.Thread = undefined;
        var started: usize = 0;
        defer for (threads[0..started]) |thread| thread.join();
        for (&threads, 0..) |*thread, i| {
            thread.* = try std.Thread.spawn(.{}, strip, .{ self, i * height / count, (i + 1) * height / count, &scratch[i] });
            started += 1;
        }
        self.strip((count - 1) * height / count, height, &scratch[count - 1]);
    }
};

pub fn render(bytes: []const u8, rgba: [*][4]u16, w: usize, h: usize) c_int {
    if (w != width or h != height) return 2;
    const allocator = std.heap.page_allocator;
    const input = phone.parse(bytes) catch return 1;
    const profile = Profile.init(allocator, bytes, &input) catch return 3;
    defer profile.deinit(allocator);
    const m = transform(&input) catch return 3;
    const camera = frame.cameraFrame(allocator, &input) catch |err| return switch (err) {
        error.OutOfMemory => 3,
        else => 1,
    };
    defer allocator.free(camera);
    const job = Render{ .profile = profile, .m = m, .exposure = @exp2(input.baseline), .camera = camera, .output = rgba[0 .. w * h] };
    job.run(allocator) catch return 3;
    return 0;
}

test "embedded matrix undoes analog balance once and keeps headroom for gain" {
    var input: phone.Input = undefined;
    input.first = .{ 0.8, 0.1, 0, 0, 1, 0, 0, -0.1, 0.9 };
    input.second = .{ 0.76, 0.1, 0.01, -0.1, 1.05, 0.06, 0.02, -0.07, 0.9 };
    input.analog = .{ 1.0 / 0.8961515711721773, 1, 1.0 / 0.5087875681266146 };
    const m = try transform(&input);
    for (linear(m, @splat(65535), 2)) |v| try std.testing.expectApproxEqAbs(@as(f64, 2), v, 1e-10);
    input.first = @splat(0);
    try std.testing.expectError(error.InvalidMatrix, transform(&input));
}

test "import detail holds constant colour at the border and protects clipped samples" {
    const rgb = Pixel{ 0.1, 0.2, 0.3 };
    var pixels = [1]Sample{.{ .rgb = rgb, .lab = scene.toLab(rgb) }};
    var sites = [1]Site{horizontal(&pixels, 0)};
    const rows: [7][]const Site = @splat(&sites);
    for (detail(rows, 0), rgb) |a, b| try std.testing.expectApproxEqAbs(b, a, 1e-12);
    sites[0].sample.rgb = .{ 0.1, 0.1, 1 };
    try std.testing.expectEqual(sites[0].sample.rgb, detail(rows, 0));
    pixels[0].rgb = .{ 0.95, 0.95, 0.95 };
    pixels[0].lab = scene.toLab(pixels[0].rgb);
    sites[0].sample = pixels[0];
    try std.testing.expectEqual(pixels[0].rgb, detail(rows, 0));
}

test "high contrast steps retain both plateaus without a lightness halo" {
    var pixels: [12]Sample = undefined;
    var sites: [12]Site = undefined;
    for (&pixels, 0..) |*sample, x| {
        const lab = Pixel{ if (x < 6) 10 else 90, 0, 0 };
        sample.* = .{ .rgb = scene.fromLab(lab), .lab = lab };
    }
    for (&sites, 0..) |*site, x| site.* = horizontal(&pixels, x);
    for (pixels, 0..) |pixel, x| {
        const result = detail(@splat(&sites), x);
        try std.testing.expectApproxEqAbs(pixel.lab[0], scene.toLab(result)[0], 1e-10);
    }
}

test "embedded import rolls off near white and still reaches both endpoints" {
    try std.testing.expectEqual(@as(f64, 0), level(0.005));
    try std.testing.expectApproxEqAbs(@as(f64, 0.96), level(0.005 + 0.995 * 0.96), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.998), level(1), 1e-12);
    try std.testing.expectEqual(@as(f64, 1), level(1.01));
    for (0..4096) |i| {
        const x = @as(f64, @floatFromInt(i)) / 4000;
        try std.testing.expect(level(x) <= level(x + 0.00025));
    }
}
