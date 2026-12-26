//! SDR rendering with the embedded Apple ProRaw profile.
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
    return embeddedMatrix(input.first, input.second, input.analog, null);
}

pub fn embeddedWhite(first: Matrix, second: Matrix, analog: Pixel) !struct { @import("dcp.zig").Profile, Pixel } {
    const calibration = @import("dcp.zig").Profile{
        .matrix1 = first,
        .matrix2 = second,
        .illuminant1 = 17,
        .illuminant2 = 21,
    };
    // The linear DNG is already balanced. Adapt to the requested white,
    // but always undo the original AnalogBalance exactly once.
    var reciprocal: Pixel = undefined;
    for (&reciprocal, analog) |*v, gain| v.* = 1 / gain;
    const white = try matrix.cameraWhite(reciprocal);
    return .{ calibration, white };
}

pub fn embeddedMatrix(first: Matrix, second: Matrix, analog: Pixel, custom: ?[2]f64) !Matrix {
    const calibration, const white = try embeddedWhite(first, second, analog);
    var m = if (custom) |selected| blk: {
        const pair, const mix = neutral.slider(try neutral.asShot(calibration, white), selected);
        const target = try neutral.customToProPhoto(calibration, pair[0], pair[1]);
        if (mix == 1) break :blk target;
        var source = try neutral.cameraToProPhoto(calibration, white);
        for (&source, target) |*v, to| v.* += mix * (to - v.*);
        break :blk source;
    } else try neutral.cameraToProPhoto(calibration, white);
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

fn detail(rows: [7][]const Site, x: usize) Sample {
    const sample = rows[3][x].sample;
    if (scene.atEndpoint(sample.rgb)) return sample;
    var sums = Sums{};
    inline for (0..7) |i| sums.add(rows[i][x].sums, i);
    const mid = sums.mid / @as(Vec, @splat(256));
    const wide = sums.wide / @as(Vec, @splat(256));
    const l = sample.lab[0];
    const variance = @max(0, sums.square / 256 - mid[0] * mid[0]);
    // Half an L* unit of local standard deviation gives equal weights.
    const flat = 0.25 / (variance + 0.25);
    const fine = l - 2 * (sums.narrow / 16) + mid[0];
    // In textured areas damp the finest band in shadows and restore
    // more in midtones. Keep the original response near white and
    // where the 5-tap neighbourhood is uniform.
    const tone = std.math.clamp((l - 30) / 10, -1, 1) * std.math.clamp((95 - l) / 25, 0, 1);
    const suppression = 0.125 + 0.625 * flat - (1 - flat) * tone / 16;
    const band = l - mid[0] - suppression * fine;
    const limit = 6.25;
    const change = (2.25 - 1.125 * flat) * band / @sqrt(1 + band * band / (limit * limit));
    // Fade out overshoot on high-contrast steps. By 60 L* the result
    // must lie inside the range of the five-tap lightness kernel.
    const bound = std.math.clamp(l + change, sums.low, sums.high);
    const guard = std.math.clamp((sums.high - sums.low - 48) / 12, 0, 1);
    const boost = change + guard * (bound - l - change);
    const mean = mid + @as(Vec, @splat(flat)) * (wide - mid);
    const scale = @max(0, 1 + 1.375 * (0.5 * (l - mean[0]) + 0.25 * boost) / (mean[0] + 16));
    const lab = Pixel{ l + boost, mean[1] * scale, mean[2] * scale };
    const rgb = scene.fromLab(lab);
    return if (scene.atEndpoint(rgb)) sample else .{ .rgb = rgb, .lab = lab };
}

// Dampen colour noise after sharpening. Weight shadows most strongly,
// and restrict the highlight correction to modest colour differences.
// In midtones smooth hue more than saturation. The regularised
// projection fades to isotropic smoothing near neutral. Each of the four
// neighbours contributes at most 1/8. The weights are empirical.
fn smooth(rows: [3][]const Sample, x: usize) Pixel {
    const row = rows[1];
    const sample = row[x];
    if (scene.atEndpoint(sample.rgb)) return sample.rgb;
    const l, const a, const b = sample.lab;
    const q = l / 24;
    const dark = 1 / (1 + q * q * q * q);
    const light = l / 100;
    const square = light * light;
    const high = square * square * square * square;
    const hue = 0.5 * (1 - dark) * (1 - high);
    const neighbors = [_]Pixel{ row[x -| 1].lab, row[@min(x + 1, row.len - 1)].lab, rows[0][x].lab, rows[2][x].lab };
    var da: f64 = 0;
    var db: f64 = 0;
    for (neighbors) |p| {
        const u = p[1] - a;
        const v = p[2] - b;
        const g = u * u + v * v;
        const mid = 4 * g / ((1 + g) * (1 + g));
        const strength = g * g / (g * g + 0.125);
        const radial = (a * u + b * v) / (1 + a * a + b * b);
        const weight = dark + (1 - dark) * high * mid;
        da += strength * (weight * u + hue * (u - radial * a));
        db += strength * (weight * v + hue * (v - radial * b));
    }
    const rgb = scene.fromLab(.{ l, a + da / 8, b + db / 8 });
    return if (scene.atEndpoint(rgb)) sample.rgb else rgb;
}

// Chroma reads one row beyond the strip and detail reads three more.
// Save these neighbours before any worker replaces camera samples with RGB16.
const radius = 4;
const Row = [width][4]u16;
const Borders = struct {
    above: [radius]Row,
    below: [radius]Row,

    fn save(self: *Borders, rows: []const Row, start: usize, stop: usize) void {
        if (start != 0) @memcpy(&self.above, rows[start - radius .. start]);
        if (stop != rows.len) @memcpy(&self.below, rows[stop..][0..radius]);
    }

    fn source(self: *const Borders, rows: []const Row, start: usize, stop: usize, y: usize) *const Row {
        if (y < start) return &self.above[y + radius - start];
        if (y >= stop) return &self.below[y - stop];
        return &rows[y];
    }
};

const Scratch = struct {
    borders: Borders,
    detailed: [3][width]Sample,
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

// Full and reduced frames both start from linear camera samples. Only
// native resolution runs the spatial detail filters after the profile.
pub const Tone = struct {
    profile: Profile,
    m: Matrix,
    exposure: f64,

    pub fn apply(self: *const Tone, camera: Camera, x: usize, y: usize) Pixel {
        var rgb = linear(self.m, camera, self.exposure);
        const gain = self.profile.gain(x, y, rgb);
        // Preserve over-range values until after gain and compression.
        for (&rgb) |*v| v.* = level(v.* * gain);
        return self.profile.curve.apply(rgb);
    }

    pub fn finish(self: Tone, rgba: [*][4]u16) !void {
        const rows: *[height]Row = @ptrCast(rgba);
        const job = Render{ .tone = self, .output = rows };
        try job.run(std.heap.page_allocator);
    }
};

const Render = struct {
    tone: Tone,
    output: []Row,

    fn row(self: *const Render, y: usize, src: *const Row, dst: []Sample) void {
        for (dst, src, 0..) |*out, c, x| {
            const toned = self.tone.apply(c[0..3].*, x, y);
            out.* = .{ .rgb = toned, .lab = scene.toLab(toned) };
        }
    }

    fn strip(self: *const Render, start: usize, stop: usize, scratch: *Scratch) void {
        // One extra row on each side for chroma, three for detail.
        const first = start -| 1;
        const last = @min(stop + 1, height);
        for (first..last + 6) |i| {
            // Read four rows ahead. At the bottom, finish all clamped reads before writing the last row.
            const y = @min(i -| 3, height - 1);
            self.row(y, scratch.borders.source(self.output, start, stop, y), &scratch.row);
            for (&scratch.ring[i % 7], 0..) |*site, x| site.* = horizontal(&scratch.row, x);
            if (i < first + 6) continue;
            const center = i - 6;
            var rows: [7][]const Site = undefined;
            for (&rows, 0..) |*r, j| r.* = &scratch.ring[(center + j) % 7];
            for (&scratch.detailed[center % 3], 0..) |*pixel, x| pixel.* = detail(rows, x);
            if (center <= start) continue;
            self.write(scratch, center - 1);
        }
        if (stop == height) self.write(scratch, height - 1);
    }

    fn write(self: *const Render, scratch: *const Scratch, y: usize) void {
        var neighbors: [3][]const Sample = undefined;
        for (&neighbors, 0..) |*line, i| line.* = &scratch.detailed[@min((y + i) -| 1, height - 1) % 3];
        for (&self.output[y], 0..) |*out, x| {
            const codes = scene.proPhotoCodes(smooth(neighbors, x));
            out.* = .{ codes[0], codes[1], codes[2], 65535 };
        }
    }

    fn run(self: *const Render, allocator: std.mem.Allocator) !void {
        const count = 8;
        const scratch = try allocator.alloc(Scratch, count);
        defer allocator.free(scratch);
        for (scratch, 0..) |*s, i| s.borders.save(self.output, i * height / count, (i + 1) * height / count);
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

// Validate the layout and colour processing without decoding tiles or
// allocating either full-resolution frame. Tile decoding can still fail.
pub export fn sg_iphone_import_check(raw: [*]const u8, len: usize) c_int {
    return render(raw[0..len], null);
}

pub export fn sg_iphone_import(raw: [*]const u8, len: usize, rgba: [*][4]u16, w: usize, h: usize) c_int {
    if (w != width or h != height) return 2;
    return render(raw[0..len], rgba);
}

fn render(bytes: []const u8, output: ?[*][4]u16) c_int {
    const allocator = std.heap.page_allocator;
    const input = phone.parse(bytes) catch return 1;
    const profile = Profile.init(allocator, bytes, &input) catch |err| return switch (err) {
        // Another gain map or profile layout, not a damaged file.
        error.UnsupportedDng, error.MissingTag, error.InvalidDirectory => 1,
        else => 3,
    };
    defer profile.deinit(allocator);
    const m = transform(&input) catch return 3;
    const rgba = output orelse return 0;
    frame.decode(4, allocator, &input, rgba[0 .. width * height]) catch |err| return switch (err) {
        error.OutOfMemory => 3,
        else => 1,
    };
    const tone = Tone{ .profile = profile, .m = m, .exposure = @exp2(input.baseline) };
    tone.finish(rgba) catch return 3;
    return 0;
}

test "embedded import rejects invalid DNGs and output sizes before writing" {
    var pixel: [1][4]u16 = @splat(@splat(11));
    try std.testing.expectEqual(@as(c_int, 1), sg_iphone_import_check("", 0));
    const truncated = "MM\x00*\x00\x00\x00\x08";
    try std.testing.expectEqual(@as(c_int, 1), sg_iphone_import_check(truncated, truncated.len));
    try std.testing.expectEqual(@as(c_int, 2), sg_iphone_import("", 0, &pixel, 8064, 6048));
    try std.testing.expectEqual(@as(c_int, 1), sg_iphone_import("", 0, &pixel, 6048, 8064));
    try std.testing.expectEqual(@as(c_int, 2), sg_iphone_import("", 0, &pixel, 6048, 8063));
    try std.testing.expectEqual([4]u16{ 11, 11, 11, 11 }, pixel[0]);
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
    for (detail(rows, 0).rgb, rgb) |a, b| try std.testing.expectApproxEqAbs(b, a, 1e-12);
    sites[0].sample.rgb = .{ 0.1, 0.1, 1 };
    try std.testing.expectEqual(sites[0].sample.rgb, detail(rows, 0).rgb);
    pixels[0].rgb = .{ 0.95, 0.95, 0.95 };
    pixels[0].lab = scene.toLab(pixels[0].rgb);
    sites[0].sample = pixels[0];
    try std.testing.expectEqual(pixels[0].rgb, detail(rows, 0).rgb);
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
        const result = detail(@splat(&sites), x).rgb;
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

fn testSample(lab: Pixel) Sample {
    return .{ .rgb = scene.fromLab(lab), .lab = lab };
}

test "import suppresses shadow colour noise without shifting lightness or endpoints" {
    const gray = testSample(.{ 12, 0, 0 });
    const tint = testSample(.{ 12, 1, -1 });
    var row = [_]Sample{ gray, tint, gray };
    const blank: [3]Sample = @splat(gray);
    const rows = [3][]const Sample{ &blank, &row, &blank };
    const lab = scene.toLab(smooth(rows, 1));
    try std.testing.expectApproxEqAbs(@as(f64, 12), lab[0], 1e-10);
    try std.testing.expect(lab[1] >= 0.5 and lab[1] < 0.6);
    try std.testing.expectApproxEqAbs(-lab[1], lab[2], 1e-10);
    row[1] = gray;
    for (smooth(rows, 0), gray.rgb) |a, b| try std.testing.expectApproxEqAbs(b, a, 1e-12);
    for ([_]Pixel{ .{ 0, 0.1, 0.2 }, .{ 1, 0.9, 0.8 } }) |rgb| {
        row[1] = .{ .rgb = rgb, .lab = scene.toLab(rgb) };
        try std.testing.expectEqual(rgb, smooth(rows, 1));
    }
}

test "colour smoothing preserves bright steps on both axes" {
    const bright = testSample(.{ 96, 0, 0 });
    const low = testSample(.{ 10, 0, 0 });
    const flat: [3]Sample = @splat(bright);
    const dark: [3]Sample = @splat(low);
    const step = [_]Sample{ low, bright, bright };
    for ([_][3][]const Sample{ @splat(&step), .{ &dark, &flat, &flat } }) |rows| {
        const lab = scene.toLab(smooth(rows, 1));
        try std.testing.expectApproxEqAbs(@as(f64, 96), lab[0], 1e-10);
    }
}

test "midtone hue noise is damped more than variation along a hue" {
    const center = testSample(.{ 50, 10, 0 });
    const shifted = testSample(.{ 50, 11, 1 });
    const row = [_]Sample{ shifted, center, shifted };
    const sides: [3]Sample = @splat(shifted);
    const lab = scene.toLab(smooth(.{ &sides, &row, &sides }, 1));
    try std.testing.expectApproxEqAbs(@as(f64, 50), lab[0], 1e-10);
    try std.testing.expect(lab[1] > 10 and lab[1] - 10 < lab[2]);
    try std.testing.expect(lab[2] <= 0.5);
}

test "import restores more fine texture in midtones than in shadows and highlights" {
    var gains: [3]f64 = undefined;
    for ([_]f64{ 15, 50, 96 }, &gains) |l, *gain| {
        var pixels: [7]Sample = @splat(testSample(.{ l, 0, 0 }));
        pixels[3] = testSample(.{ l + 1, 0, 0 });
        var sites: [7]Site = undefined;
        for (&sites, 0..) |*site, x| site.* = horizontal(&pixels, x);
        gain.* = detail(@splat(&sites), 3).lab[0] - l;
    }
    try std.testing.expect(gains[0] > 1);
    try std.testing.expect(gains[0] < gains[2] and gains[2] < gains[1]);
}

test "embedded strip reads original camera rows even after both neighbours finish" {
    const allocator = std.testing.allocator;
    const rows = try allocator.alloc(Row, 24);
    defer allocator.free(rows);
    const borders = try allocator.create(Borders);
    defer allocator.destroy(borders);
    for (rows, 0..) |*row, y| row.* = @splat(@splat(@intCast(y)));
    borders.save(rows, 8, 16);
    @memset(rows[0..8], @splat(@splat(65535)));
    @memset(rows[16..], @splat(@splat(65535)));
    for (4..20) |y| {
        const source = borders.source(rows, 8, 16, y);
        try std.testing.expectEqual(y, source[0][0]);
        try std.testing.expectEqual(y, source[width - 1][2]);
    }
}
