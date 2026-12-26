//! Offline demosaic for unrotated 14-bit RGGB active areas.
//! The additive green estimate follows Malvar, He and Cutler, "High-Quality Linear Interpolation for
//! Demosaicing of Bayer-Patterned Color Images" (ICASSP 2004).
const std = @import("std");

const Levels = struct { black: comptime_int, white: comptime_int = 16383, relative: bool = false, allow_zero: bool = false, edge_green: bool = false, profile_green: bool = false };
const q3_levels = Levels{ .black = 512 };
const zr_levels = Levels{ .black = 1008 };

// Reflect about the outermost sample to preserve Bayer phase.
fn neighbors(i: usize, size: usize) [5]usize {
    if (size == 2) return .{ i, 1 - i, i, 1 - i, i };
    const right = size - 1 - i;
    return .{
        if (i < 2) 2 - i else i - 2,
        if (i == 0) 1 else i - 1,
        i,
        if (right == 0) i - 1 else i + 1,
        if (right < 2) size - 3 + right else i + 2,
    };
}

// The filters sum to 16. Subtract black and round once, after interpolation.
fn scale(comptime levels: Levels, value: i32) u16 {
    const span = 16 * (levels.white - levels.black);
    const signal: i64 = std.math.clamp(value - 16 * levels.black, 0, span);
    return @intCast(@divTrunc(signal * 65535 + span / 2, span));
}

/// Raw and camera RGB must be disjoint and hold exactly width × height pixels.
/// The decoder must resolve any defect markers before interpolation.
pub fn demosaic(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    return interpolate(q3_levels, raw, width, height, output, neutral, .{});
}

/// Relative interpolation for the Q3 and the optional ILCE-7M4 comparison.
/// Both have black 512 and white 16383.
pub fn q3(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    return q3Relative(raw, width, height, output, neutral, .{});
}

// Leave low ISO and missing EXIF unchanged. Ramp over two stops to
// avoid a discontinuity at the first measured high ISO exposure.
pub fn isoStrength(iso: u16) f64 {
    return @min(1, @as(f64, @floatFromInt(iso -| 800)) / 2400);
}

pub const Q3Noise = struct {
    iso: u16 = 0,
    colour: bool = false,
    low_iso_colour: bool = false,

    fn colourStrength(self: Q3Noise) f64 {
        return if (self.colour) isoStrength(self.iso) else 0;
    }
};

pub const DirectionMode = enum { local, shared };

const Settings = struct {
    noise: Q3Noise = .{},
    directions: DirectionMode = .local,
};

pub fn q3Relative(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64, noise: Q3Noise) !void {
    return interpolate(.{ .black = q3_levels.black, .relative = true }, raw, width, height, output, neutral, .{
        .noise = noise,
        .directions = if (noise.low_iso_colour) .shared else .local,
    });
}

/// Lossless Sony retains the full 14-bit range, including clipped
/// negative excursions below the 512 pedestal on high-ISO exposures.
pub fn sonyLossless(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64, relative: bool) !void {
    if (relative) return interpolate(.{ .black = 512, .relative = true, .allow_zero = true }, raw, width, height, output, neutral, .{});
    return interpolate(.{ .black = 512, .allow_zero = true }, raw, width, height, output, neutral, .{});
}

pub fn zr(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    return interpolate(zr_levels, raw, width, height, output, neutral, .{});
}

pub fn zrRelative(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    return zrRelativeWithDirections(raw, width, height, output, neutral, .local);
}

pub fn zrRelativeWithDirections(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64, directions: DirectionMode) !void {
    return interpolate(.{ .black = zr_levels.black, .relative = true }, raw, width, height, output, neutral, .{ .directions = directions });
}

pub fn gr3(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64, comptime black: u16, comptime white: u16) !void {
    // These Ricoh strips have no bad-pixel opcode. Preserve zero as
    // a below-black code in the same way as other shadow samples.
    return interpolate(.{ .black = black, .white = white, .allow_zero = true }, raw, width, height, output, neutral, .{});
}

/// GR III edge interpolation retains additive chroma and blends only missing green.
pub fn gr3EdgeGreen(raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64, comptime black: u16, comptime white: u16, comptime profile_green: bool) !void {
    return interpolate(.{ .black = black, .white = white, .allow_zero = true, .edge_green = true, .profile_green = profile_green }, raw, width, height, output, neutral, .{});
}

/// The 5D IV probe subtracts plane differences before interpolation.
pub fn canon5d4(comptime black: comptime_int, comptime relative: bool, raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    return interpolate(.{ .black = black, .relative = relative }, raw, width, height, output, neutral, .{});
}

/// Controlled EOS R6 Mark III. The caller clips the mosaic at
/// the DNG white level and retains the extra DHT/DCB camera margins.
pub fn r6(comptime black: u16, comptime white: u16, raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64) !void {
    const levels = Levels{ .black = black, .white = white, .relative = true, .allow_zero = true };
    try interpolate(levels, raw, width, height, output, neutral, .{});
    // Match the independent probe's single-precision truncation at each
    // measured site. Only the two missing colours come from interpolation.
    const multiplier: f32 = 65535.0 / @as(f32, levels.white - levels.black);
    for (raw, output, 0..) |sample, *pixel, i| {
        const c = ((i % width) & 1) + ((i / width) & 1);
        const value = @as(f32, @floatFromInt(sample -| levels.black)) * multiplier;
        pixel[c] = @intFromFloat(@min(value, 65535));
    }
}

test "R6 relative preserves measured codes with the Canon level span and truncation" {
    const samples = [_]u16{ 0, 513, 514, 13995 };
    var pixels: [4][3]u16 = undefined;
    try r6(512, 13995, &samples, 2, 2, &pixels, .{ 0.5, 1, 0.6 });
    for (pixels, [4]usize{ 0, 1, 1, 2 }, [4]u16{ 0, 4, 9, 65535 }) |pixel, c, value|
        try std.testing.expectEqual(value, pixel[c]);
    try r6(2048, 14351, &.{ 2048, 2049, 2050, 14351 }, 2, 2, &pixels, .{ 0.5, 1, 0.6 });
    for (pixels, [4]usize{ 0, 1, 1, 2 }, [4]u16{ 0, 5, 10, 65535 }) |pixel, c, value|
        try std.testing.expectEqual(value, pixel[c]);
}

fn interpolate(comptime levels: Levels, raw: []const u16, width: usize, height: usize, output: [][3]u16, neutral: [3]f64, settings: Settings) !void {
    if (width < 2 or height < 2 or raw.len != output.len or
        raw.len % width != 0 or raw.len / width != height) return error.InvalidDimensions;
    // All supported layouts normalize camera neutral to green.
    if (neutral[1] != 1) return error.InvalidNeutral;
    for (neutral) |v| if (!(v >= 0.001 and v <= 1)) return error.InvalidNeutral;
    const src = @intFromPtr(raw.ptr);
    const dst = @intFromPtr(output.ptr);
    const overlaps = if (src <= dst)
        dst - src < std.mem.sliceAsBytes(raw).len
    else
        src - dst < std.mem.sliceAsBytes(output).len;
    if (overlaps) return error.OverlappingBuffers;
    for (raw) |sample| if ((!levels.allow_zero and sample == 0) or sample > levels.white) return error.InvalidSample;

    const frame = Frame{
        .raw = raw,
        .width = width,
        .height = height,
        .output = output,
        .neutral = neutral,
        .noise = settings.noise,
        .directions = settings.directions,
    };
    const parallel = raw.len >= 256 * 1024 and height >= workers * 2;
    runPass(levels, .green, &frame, parallel);
    runPass(levels, .colour, &frame, parallel);
}

const Frame = struct {
    raw: []const u16,
    width: usize,
    height: usize,
    output: [][3]u16,
    neutral: [3]f64,
    noise: Q3Noise,
    directions: DirectionMode = .local,

    fn directionRatio(self: *const Frame, y: usize) f64 {
        if (y & 1 != 0) return self.neutral[2];
        // Only low-ISO Q3 colour uses a quarter curvature floor on red.
        return if (self.noise.low_iso_colour) @max(self.neutral[0], 0.5) else self.neutral[0];
    }
};

const workers = 8;
const Pass = enum { green, colour };

fn runPass(comptime levels: Levels, comptime pass: Pass, frame: *const Frame, parallel: bool) void {
    const Worker = struct {
        fn run(image: *const Frame, begin: usize, end: usize) void {
            if (pass == .green)
                greenRows(levels, image, begin, end)
            else
                colourRows(levels, image, begin, end);
        }
    };
    if (@import("builtin").single_threaded or !parallel) return Worker.run(frame, 0, frame.height);

    // Green reads only the mosaic. Colour reads entire RGB neighbours up
    // to one row away, so leave one read-only row between writing workers.
    const span = frame.height / workers;
    const gap: usize = @intFromBool(pass == .colour);
    var threads: [workers - 1]std.Thread = undefined;
    var started: usize = 0;
    for (&threads, 0..) |*thread, i| {
        const begin = i * span;
        thread.* = std.Thread.spawn(.{}, Worker.run, .{ frame, begin, begin + span - gap }) catch break;
        started += 1;
    }
    // The caller owns the tail, including all ranges that failed to start.
    Worker.run(frame, started * span, frame.height);
    for (threads[0..started]) |thread| thread.join();

    if (pass == .colour) {
        for (0..started) |i| {
            const boundary = (i + 1) * span;
            Worker.run(frame, boundary - 1, boundary);
        }
    }
}

fn greenRows(comptime levels: Levels, frame: *const Frame, begin: usize, end: usize) void {
    if (levels.relative and frame.directions == .shared and frame.width >= 9 and frame.height >= 9) {
        var start: usize = 0;
        while (start < frame.width) : (start += Directions.span)
            greenStrip(levels, frame, begin, end, start, @min(start + Directions.span, frame.width), true);
    } else greenStrip(levels, frame, begin, end, 0, frame.width, false);
}

fn greenStrip(comptime levels: Levels, frame: *const Frame, begin: usize, end: usize, start: usize, stop: usize, comptime diffuse: bool) void {
    var cache: Directions = undefined;
    var next = @max(begin, 4) - 2;
    const raw = frame.raw;
    const width = frame.width;
    const height = frame.height;
    const output = frame.output;
    const neutral = frame.neutral;
    const noise = frame.noise;
    for (begin..end) |y| {
        var rows: [5][]const u16 = undefined;
        for (neighbors(y, height), &rows) |j, *row| row.* = raw[j * width ..][0..width];
        const pooled = diffuse and y >= 4 and y + 4 < height;
        if (pooled) {
            while (next <= y + 2) : (next += 1)
                cache.fill(levels, frame, start, stop, next);
        }
        for (start..stop) |x| {
            const left2, const left, _, const right, const right2 = neighbors(x, width);
            const c: i32 = rows[2][x];
            const measured = scale(levels, 16 * c);
            const pixel = &output[y * width + x];
            if ((x ^ y) & 1 == 0) {
                const h = Axis.init(rows[2][left], rows[2][right], rows[2][left2] + rows[2][right2]);
                const v = Axis.init(rows[1][x], rows[3][x], rows[0][x] + rows[4][x]);
                const interior = x >= 2 and y >= 2 and x + 2 < width and y + 2 < height;
                const n = if (y & 1 == 0) neutral[0] else neutral[2];
                const green = if ((levels.relative or levels.edge_green) and interior and c != levels.white) green: {
                    const code = if (pooled and x >= 4 and x + 4 < width)
                        cache.twice(levels, noise, x - start, y)
                    else
                        direction(levels, c, frame.directionRatio(y), noise, rows, x).direct(levels, noise);
                    // Both fades can apply on a saturated coloured edge.
                    const shadow = if (code < 1024) blend(greenEstimate(levels, c, n, h, v, true), code, code) else code;
                    const headroom = 65535 - measured;
                    const relative = if (headroom >= 1024) shadow else blend(greenEstimate(levels, c, n, h, v, false), shadow, headroom);
                    if (!levels.edge_green) break :green relative;

                    // In smooth GR III regions the relative estimate amplifies
                    // noise. Compare the larger green difference squared with
                    // a shot noise proxy from the same four samples.
                    const gradient: f64 = @floatFromInt(@max(h.gradient, v.gradient));
                    const signal: f64 = @floatFromInt(@max(1, h.greens + v.greens - 4 * levels.black));
                    const energy = gradient * gradient;
                    const weight = 1024 * energy / (energy + 16 * signal);
                    const gain = if (levels.profile_green and y & 1 == 0)
                        redCurvature(levels, c, n, signal, measured, code)
                    else
                        0;
                    const additive = greenEstimateAdjusted(levels, c, n, h, v, true, gain);
                    break :green blend(additive, relative, @intFromFloat(@round(weight)));
                } else greenEstimate(levels, c, n, h, v, interior);
                pixel.* = if (y & 1 == 0) .{ measured, green, 0 } else .{ 0, green, measured };
            } else {
                pixel.* = .{ 0, measured, 0 };
            }
        }
    }
}

fn colourRows(comptime levels: Levels, frame: *const Frame, begin: usize, end: usize) void {
    const width = frame.width;
    const height = frame.height;
    const output = frame.output;
    const neutral = frame.neutral;
    const chroma = Chroma{ .raw = frame.raw, .strength = frame.noise.colourStrength() };

    // Fill only missing red and blue. Keep the additive estimate at
    // the border and at clipped centres.
    for (begin..end) |y| {
        const ys = neighbors(y, height);
        const above = ys[1] * width;
        const below = ys[3] * width;
        const mid = y * width;
        const row: usize = if (y & 1 == 0) 0 else 2;
        for (0..width) |x| {
            const xs = neighbors(x, width);
            const l = xs[1];
            const r = xs[3];
            const pixel = &output[mid + x];
            if (levels.relative and x >= 2 and y >= 2 and x + 2 < width and y + 2 < height) {
                if ((x ^ y) & 1 == 0) {
                    const indices = [4]usize{ above + l, above + r, below + l, below + r };
                    const headroom = 65535 - pixel[row];
                    const relative = relativeDiagonal(levels, chroma, output, neutral, pixel[1], 2 - row, indices);
                    pixel[2 - row] = if (headroom < 1024)
                        blend(quantize(average(levels, output, neutral, pixel[1], 2 - row, indices)), relative, headroom)
                    else
                        relative;
                } else {
                    pixel[row] = relativePair(levels, chroma, output, neutral, pixel[1], row, mid + l, mid + r);
                    pixel[2 - row] = relativePair(levels, chroma, output, neutral, pixel[1], 2 - row, above + x, below + x);
                }
            } else if ((x ^ y) & 1 == 0) {
                pixel[2 - row] = diagonal(levels, output, neutral, pixel.*, 2 - row, .{
                    above + l, above + r, below + l, below + r,
                });
            } else {
                pixel[row] = quantize(average(levels, output, neutral, pixel[1], row, .{ mid + l, mid + r }));
                pixel[2 - row] = quantize(average(levels, output, neutral, pixel[1], 2 - row, .{ above + x, below + x }));
            }
        }
    }
}

// Work in positive camera codes, retaining a pedestal to limit shadow gain.
fn lifted(comptime levels: Levels, code: i32) f64 {
    return @as(f64, @floatFromInt(@max(0, code - levels.black))) + 192;
}

const Estimate = struct {
    value: f64,
    cost: f64,

    fn along(comptime levels: Levels, centre: f64, n: f64, noise: Q3Noise, offset: f64, a: u16, b: u16, l: u16, r: u16) Estimate {
        const gl = lifted(levels, a);
        const gr = lifted(levels, b);
        const cl = lifted(levels, l) + offset;
        const cr = lifted(levels, r) + offset;
        const green = @sqrt(gl * gr);
        const colour = @sqrt(cl * cr);
        const delta = centre - colour;
        // Trust the colour ratio more where green rises above the
        // estimated noise floor. Keep a third of the shift in shadows.
        const signal = green - 192;
        const floor = @as(f64, @floatFromInt(noise.iso)) / 4;
        const w = if (noise.iso != 0) signal * signal / (signal * signal + floor * floor) else 0;
        // A smaller curvature correction limits chroma errors where
        // the same green estimate feeds the missing red or blue.
        const exponent = (n + isoStrength(noise.iso) * ((1 + 2 * w) / 3) * (1 - n)) / 2;
        const q = exponent * (1 - noise.colourStrength() / 8);
        // First-order rational approximation of (centre/colour)^q
        // about unity, matching its linear and quadratic terms.
        const gain = 1 + q * delta / (colour + 0.5 * (1 - q) * delta);
        const slope = 2 * (gl - gr) / (gl + gr);
        const mismatch = slope - 2 * (cl - cr) / (cl + cr);
        const bend = 4 * delta / (centre + colour);
        const change = @abs(slope) + @max(@abs(mismatch), @abs(bend));
        return .{ .value = green * gain, .cost = change };
    }
};

const Direction = struct {
    h: f64,
    v: f64,
    wh: f64,
    wv: f64,

    fn direct(d: Direction, comptime levels: Levels, noise: Q3Noise) u16 {
        return relativeGreen(levels, noise, d.h, d.v, (d.h * d.wh + d.v * d.wv) / (d.wh + d.wv));
    }
};

fn direction(comptime levels: Levels, c: i32, n: f64, noise: Q3Noise, rows: [5][]const u16, x: usize) Direction {
    // In noisy Q3 frames, match the colour pedestal to the
    // as-shot neutral and move the curvature exponent towards 1/2.
    const strength = isoStrength(noise.iso);
    const offset = 192 * (n - 1) * strength;
    const centre = lifted(levels, c) + offset;
    const h = Estimate.along(levels, centre, n, noise, offset, rows[2][x - 1], rows[2][x + 1], rows[2][x - 2], rows[2][x + 2]);
    const v = Estimate.along(levels, centre, n, noise, offset, rows[1][x], rows[3][x], rows[0][x], rows[4][x]);
    // Use a common floor when neither axis is resolved. On a sharp
    // stripe a flat axis should win without contamination from across it.
    const floor = @max(0, 0.375 - @max(h.cost, v.cost));
    const wh = @max(floor, v.cost) * @max(floor, v.cost);
    const wv = @max(floor, h.cost) * @max(floor, h.cost);
    return .{ .h = h.value, .v = v.value, .wh = wh, .wv = wv };
}

// A worker owns five rows of red/blue sites, including a two-pixel
// halo on each side. Keep both proposals so the centre is evaluated once.
const Directions = struct {
    const span = 512;
    const Site = struct { h: f64, v: f64, share: f64 };
    ring: [5][span / 2 + 2]Site,

    fn fill(self: *Directions, comptime levels: Levels, frame: *const Frame, start: usize, stop: usize, y: usize) void {
        const w = frame.width;
        var rows: [5][]const u16 = undefined;
        for (&rows, 0..) |*row, i| row.* = frame.raw[(y - 2 + i) * w ..][0..w];
        const ratio = frame.directionRatio(y);
        // Clipped sites still vote, even though their own output uses the fallback.
        var x = @max(start -| 2, 2) + (y & 1);
        while (x < @min(stop + 2, w - 2)) : (x += 2) {
            const d = direction(levels, rows[2][x], ratio, frame.noise, rows, x);
            self.ring[y % 5][(x + 2 - start) / 2] = .{ .h = d.h, .v = d.v, .share = d.wh / (d.wh + d.wv) };
        }
    }

    fn twice(self: *const Directions, comptime levels: Levels, noise: Q3Noise, x: usize, y: usize) u16 {
        const a = &self.ring[(y - 2) % 5];
        const b = &self.ring[(y - 1) % 5];
        const m = &self.ring[y % 5];
        const d = &self.ring[(y + 1) % 5];
        const e = &self.ring[(y + 2) % 5];
        const i = x / 2 + 1;
        const j = (x + 1) / 2; // left diagonal in the opposite Bayer phase
        // Average the centre with the four diagonal directions, twice.
        // Only the horizontal weight travels between sites. Both green
        // estimates still come from the centre's own axes.
        const diagonal_votes = b[j].share + b[j + 1].share + d[j].share + d[j + 1].share;
        const axial = a[i].share + e[i].share + m[i - 1].share + m[i + 1].share;
        const corners = a[i - 1].share + a[i + 1].share + e[i - 1].share + e[i + 1].share;
        const share = (20 * m[i].share + 8 * diagonal_votes + 2 * axial + corners) / 64;
        return relativeGreen(levels, noise, m[i].h, m[i].v, m[i].h * share + m[i].v * (1 - share));
    }
};

fn relativeGreen(comptime levels: Levels, noise: Q3Noise, h: f64, v: f64, directional: f64) u16 {
    // Noise can make one direction look much stronger by chance.
    const value = directional + (0.875 * isoStrength(noise.iso)) * (0.5 * (h + v) - directional);
    return scale(levels, @intFromFloat(@round(std.math.clamp(16 * (value + levels.black - 192), 0, 16 * levels.white))));
}

fn blend(base: u16, value: u16, distance: u16) u16 {
    const w: f64 = @as(f64, @floatFromInt(distance)) / 1024;
    return quantize(w * @as(f64, @floatFromInt(value)) + (1 - w) * @as(f64, @floatFromInt(base)));
}

const Chroma = struct {
    raw: []const u16,
    strength: f64,
};

fn relativePair(comptime levels: Levels, chroma: Chroma, rgb: []const [3]u16, n: [3]f64, g: u16, c: usize, i: usize, j: usize) u16 {
    const a = rgb[i];
    const b = rgb[j];
    const s: f64 = @floatFromInt(@as(u32, a[1]) + b[1]);
    const m: f64 = @floatFromInt(@as(u32, a[c]) + b[c]);
    const d = @as(f64, @floatFromInt(g)) - s / 2;
    const base = average(levels, rgb, n, g, c, .{ i, j });
    // Measured sites have already been clipped to unsigned RGB. Keep
    // the negative contribution of a below-black neighbour in the
    // additive estimate. Such a pair has no support for a ratio.
    if (chroma.strength > 0 and (a[c] == 0 or b[c] == 0)) {
        const deficit = (levels.black -| chroma.raw[i]) + (levels.black -| chroma.raw[j]);
        const scale_pair = 65535.0 / (2.0 * (levels.white - levels.black));
        return quantize(base - chroma.strength * @as(f64, @floatFromInt(deficit)) * scale_pair);
    }
    // Fade back to the additive estimate across clipped or poorly supported edges.
    const floor: f64 = @floatFromInt(@min(a[1], b[1], a[c], b[c], g));
    if (floor == 0 or @abs(d) * 4 >= s) return quantize(base);
    const ceiling: f64 = @floatFromInt(65535 - @max(a[1], b[1], a[c], b[c], g));
    const support = @min(1, @min(floor, ceiling) / 1024) * @min(1, 4 - 16 * @abs(d) / s);
    const ratio = m / 2 + d * ((m + 2048 * n[c]) / (s + 2048));
    return quantize(base + support * (ratio - base));
}

fn relativeDiagonal(comptime levels: Levels, chroma: Chroma, rgb: []const [3]u16, n: [3]f64, g: u16, c: usize, indices: [4]usize) u16 {
    const nw, const ne, const sw, const se = indices;
    const ac = relativePair(levels, chroma, rgb, n, g, c, nw, se);
    const bc = relativePair(levels, chroma, rgb, n, g, c, ne, sw);
    const mean = @as(f64, @floatFromInt(@as(u32, ac) + bc)) / 2;
    if (chroma.strength == 1) return quantize(mean);
    const ga: f64 = @floatFromInt(@abs(@as(i32, rgb[nw][1]) - rgb[se][1]));
    const gb: f64 = @floatFromInt(@abs(@as(i32, rgb[ne][1]) - rgb[sw][1]));
    const t = @as(f64, @floatFromInt(g)) / 8 + 256;
    // In noise, a large green jump can give the wrong diagonal
    // nearly all the weight. Average the two directions instead.
    const weighted = (@as(f64, @floatFromInt(ac)) * (gb + t) + @as(f64, @floatFromInt(bc)) * (ga + t)) / (ga + gb + 2 * t);
    return quantize(weighted + chroma.strength * (mean - weighted));
}

// Use the symmetric Malvar estimate near borders, at saturation and when
// the directional difference is consistent with sensor noise. Otherwise
// favour the smoother axis, comparing gradients in the measured channel.
const Axis = struct {
    greens: i32,
    far: i32,
    gradient: u32,

    fn init(a: i32, b: i32, far: i32) Axis {
        return .{ .greens = a + b, .far = far, .gradient = @abs(a - b) };
    }
};

// At red sites, express the symmetric estimate's second difference
// in green units. Red samples are twice as far from the centre as
// green, so a smooth signal needs one quarter of the red curvature.
// Fade back to the ordinary estimate near clipping and where the
// local red and green signals disagree after white balance.
fn redCurvature(comptime levels: Levels, c: i32, n: f64, green_sum: f64, red: u16, green: u16) f64 {
    const distance = @min(red, 65535 - red, green, 65535 - green, 1024);
    const signal = 4 * @as(f64, @floatFromInt(@max(0, c - levels.black)));
    const expected = green_sum * n;
    const agreement = @min(signal, expected) / @max(signal, expected);
    return (1 / n - 2) * agreement * @as(f64, @floatFromInt(distance)) / 1024;
}

fn greenEstimate(comptime levels: Levels, c: i32, n: f64, h: Axis, v: Axis, interior: bool) u16 {
    return greenEstimateAdjusted(levels, c, n, h, v, interior, 0);
}

fn greenEstimateAdjusted(comptime levels: Levels, c: i32, n: f64, h: Axis, v: Axis, interior: bool, gain: f64) u16 {
    const curvature = 4 * c - h.far - v.far;
    const extra: i32 = @intFromFloat(@round(gain * @as(f64, @floatFromInt(curvature))));
    const base = 4 * (h.greens + v.greens) + 2 * curvature + extra;
    if (!interior or c == levels.white) return scale(levels, base);
    const h2: f64 = @floatFromInt(2 * c - h.far);
    const v2: f64 = @floatFromInt(2 * c - v.far);
    const dh = @as(f64, @floatFromInt(h.gradient)) * n + @abs(h2);
    const dv = @as(f64, @floatFromInt(v.gradient)) * n + @abs(v2);
    const green_sum: f64 = @floatFromInt(@max(0, h.greens + v.greens - 4 * levels.black));
    const colour_sum: f64 = @floatFromInt(@max(0, 4 * c + h.far + v.far - 8 * levels.black));
    const noise = @sqrt(4 + green_sum * n * n + colour_sum);
    const excess = @abs(dh - dv) - 3 * noise;
    if (excess <= 0) return scale(levels, base);

    const weight = excess / (dh + dv);
    const pair: f64 = @floatFromInt(if (dh < dv) h.greens else v.greens);
    const correction = if (dh < dv) h2 else v2;
    // The colour samples sit twice as far away as the green pair.
    // A smooth quadratic therefore needs one quarter of their curvature.
    // At a sharp step, blend back to the half-curvature edge estimate
    // using the Michelson contrast on the perpendicular axis.
    const across = if (dh < dv) v else h;
    const signal = @as(f64, @floatFromInt(@max(1, across.greens - 2 * levels.black)));
    const contrast = @min(1, @as(f64, @floatFromInt(across.gradient)) / signal);
    const directional = 8 * pair + 2 * (1 + contrast) * correction / n;
    const blended = (1 - weight) * @as(f64, @floatFromInt(base)) + weight * directional;
    return scale(levels, @intFromFloat(@round(std.math.clamp(blended, 0, 16 * levels.white))));
}

fn jump(a: [3]u16, b: [3]u16, c: usize, scale_g: f64) f64 {
    const colour: f64 = @floatFromInt(@as(i32, a[c]) - b[c]);
    const green: f64 = @floatFromInt(@as(i32, a[1]) - b[1]);
    return @abs(colour - scale_g * green);
}

// At a red or blue site, prefer the diagonal with the smaller change in
// white-balanced chroma. Leave clipped centres and low-contrast pairs alone.
fn diagonal(comptime levels: Levels, rgb: []const [3]u16, neutral: [3]f64, centre: [3]u16, c: usize, indices: [4]usize) u16 {
    const nw, const ne, const sw, const se = indices;
    const a = jump(rgb[nw], rgb[se], c, neutral[c]);
    const b = jump(rgb[ne], rgb[sw], c, neutral[c]);
    if (a != b and centre[2 - c] < 65535) {
        // Approximate shot noise in scaled camera codes. Use a four-code
        // floor and steer only on jumps beyond three estimated deviations.
        const signal: f64 = @floatFromInt(@as(u32, rgb[nw][c]) + rgb[ne][c] + rgb[sw][c] + rgb[se][c]);
        const noise = @sqrt(16 + signal * (65535.0 / @as(f64, levels.white - levels.black)) * (1 + neutral[c]) / 2);
        const wa = noise + @max(0, b - 3 * noise);
        const wb = noise + @max(0, a - 3 * noise);
        if (wa != wb) {
            const first = average(levels, rgb, neutral, centre[1], c, .{ nw, se });
            const second = average(levels, rgb, neutral, centre[1], c, .{ ne, sw });
            return quantize((wa * first + wb * second) / (wa + wb));
        }
    }
    const base = average(levels, rgb, neutral, centre[1], c, indices);
    if (centre[2 - c] == 65535) return quantize(base);
    const first = slopeCorrection(levels, rgb[nw], rgb[se], centre[1], c, neutral[c]);
    const second = slopeCorrection(levels, rgb[ne], rgb[sw], centre[1], c, neutral[c]);
    return quantize(base + (first + second) / 2);
}

// In scaled camera codes the three-sigma test is a comparison of
// integer products. The largest product is 65535² × 16250.
inline fn excessEnergy(comptime levels: Levels, a: u16, b: u16) i64 {
    const delta: i64 = @as(i32, b) - a;
    const sum: i64 = @as(i32, a) + b;
    return delta * delta * (levels.white - levels.black) - 9 * (16 * (levels.white - levels.black) + 65535 * sum);
}

// The usual colour-difference estimate fixes the colour versus green slope
// at the camera neutral. On a resolved edge, blend toward the observed
// slope only when the channels move together and green is bracketed.
// The target lies between the two measured colours.
inline fn slopeCorrection(comptime levels: Levels, a: [3]u16, b: [3]u16, green: i32, c: usize, n: f64) f64 {
    if (@min(excessEnergy(levels, a[1], b[1]), excessEnergy(levels, a[c], b[c])) <= 0) return 0;
    if ((a[1] < b[1]) != (a[c] < b[c]) or @min(a[c], b[c], a[1], b[1]) == 0 or @max(a[c], b[c], a[1], b[1]) == 65535 or
        green < @min(a[1], b[1]) or green > @max(a[1], b[1])) return 0;
    const scale16 = 65535.0 / @as(f64, levels.white - levels.black);
    const dg: f64 = @floatFromInt(@as(i32, b[1]) - a[1]);
    const dc: f64 = @floatFromInt(@as(i32, b[c]) - a[c]);
    const sum: f64 = @floatFromInt(@as(i32, a[1]) + b[1]);
    const variance = 16 + sum * scale16;
    const colour_sum: f64 = @floatFromInt(@as(i32, a[c]) + b[c]);
    const colour_variance = 16 + colour_sum * scale16;
    // Use the weaker channel for the blend.
    const strength = @min(@abs(dg) / @sqrt(variance), @abs(dc) / @sqrt(colour_variance));
    const offset = @as(f64, @floatFromInt(green)) - sum / 2;
    return (1 - 3 / strength) * (dc / dg - n) * offset;
}

fn quantize(value: f64) u16 {
    return @intFromFloat(@round(std.math.clamp(value, 0, 65535)));
}

inline fn average(comptime levels: Levels, rgb: []const [3]u16, neutral: [3]f64, green: i32, channel: usize, indices: anytype) f64 {
    var sum: f64 = 0;
    inline for (indices) |i| {
        const delta: f64 = @floatFromInt(green - rgb[i][1]);
        sum += @as(f64, @floatFromInt(rgb[i][channel])) + neutral[channel] * delta;
    }
    if (indices.len == 2) return sum / 2 + slopeCorrection(levels, rgb[indices[0]], rgb[indices[1]], green, channel, neutral[channel]);
    return sum / indices.len;
}

const testing = std.testing;
const test_neutral = [3]f64{ 0.5, 1, 0.625 };

test "Bayer row workers match serial interpolation across odd seams and an uneven tail" {
    const w = 31;
    const h = 43;
    var raw: [w * h]u16 = undefined;
    for (&raw, 0..) |*code, i| code.* = if (i % 29 == 0) 16383 else @intCast(1 + (i * 3571) % 16383);
    var expected: [w * h][3]u16 = undefined;
    var actual: [w * h][3]u16 = undefined;
    var frame = Frame{
        .raw = &raw,
        .width = w,
        .height = h,
        .output = &expected,
        .neutral = test_neutral,
        .noise = .{ .iso = 3200, .colour = true },
    };
    inline for (.{ q3_levels, Levels{ .black = 512, .relative = true }, Levels{ .black = 512, .edge_green = true } }) |levels| {
        frame.output = &expected;
        runPass(levels, .green, &frame, false);
        runPass(levels, .colour, &frame, false);
        frame.output = &actual;
        runPass(levels, .green, &frame, true);
        runPass(levels, .colour, &frame, true);
        try testing.expectEqualSlices([3]u16, &expected, &actual);
    }
}

test "flat RGGB colour extends through mirrored borders and the smallest tile" {
    const tile = [_]u16{ 1024, 8192, 8192, 15000 };
    var raw: [6 * 5]u16 = undefined;
    for (&raw, 0..) |*sample, i| sample.* = tile[(i / 6 % 2) * 2 + i % 2];
    var rgb: [raw.len][3]u16 = undefined;
    try demosaic(&raw, 6, 5, &rgb, test_neutral);
    const expected = [3]u16{ 2114, 31712, 59824 };
    for (rgb) |pixel| try testing.expectEqual(expected, pixel);
    try demosaic(&tile, 2, 2, rgb[0..4], test_neutral);
    for (rgb[0..4]) |pixel| try testing.expectEqual(expected, pixel);
}

test "measured sites, directional green-site estimates and clipped corners" {
    const raw = [_]u16{ 1, 513, 1012, 2400, 16383, 700, 540, 8192, 1234 };
    var rgb: [9][3]u16 = undefined;
    try demosaic(&raw, 3, 3, &rgb, test_neutral);
    const expected = [_][3]u16{
        .{ 0, 2300, 60678 },    .{ 158, 4, 59243 },      .{ 2065, 1205, 59993 },
        .{ 0, 7796, 64113 },    .{ 1290, 10072, 65535 }, .{ 0, 776, 59725 },
        .{ 116, 19594, 65535 }, .{ 8209, 31712, 65535 }, .{ 2981, 17190, 65535 },
    };
    try testing.expectEqual(expected, rgb);
}

test "invalid dimensions, overlapping storage and invalid samples leave output intact" {
    var raw = [_]u16{ 512, 512, 512, 512 };
    var rgb: [4][3]u16 = @splat(@splat(1000));
    const original = rgb;
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, 1, 4, &rgb, test_neutral));
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, 0, 0, &rgb, test_neutral));
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, std.math.maxInt(usize), 2, &rgb, test_neutral));
    try testing.expectError(error.InvalidDimensions, demosaic(&raw, 2, 2, rgb[0..3], test_neutral));
    try testing.expectError(error.OverlappingBuffers, demosaic(std.mem.bytesAsSlice(u16, std.mem.asBytes(&rgb))[1..5], 2, 2, &rgb, test_neutral));
    try testing.expectError(error.InvalidNeutral, demosaic(&raw, 2, 2, &rgb, .{ 0.5, 0.5, 1 }));
    try testing.expectError(error.InvalidNeutral, demosaic(&raw, 2, 2, &rgb, .{ 0, 1, 1 }));
    try testing.expectError(error.InvalidNeutral, demosaic(&raw, 2, 2, &rgb, .{ 0.0001, 1, 1 }));
    for ([_]u16{ 0, 16384 }) |bad| {
        raw[3] = bad;
        try testing.expectError(error.InvalidSample, demosaic(&raw, 2, 2, &rgb, test_neutral));
    }
    try testing.expectEqual(original, rgb);
}

test "as-shot gains affect interpolation only at missing sites" {
    var raw: [11 * 8]u16 = undefined;
    for (&raw, 0..) |*v, i| v.* = @intCast(1 + ((i * 1237) % 16383));
    var rgb: [raw.len][3]u16 = undefined;
    try demosaic(&raw, 11, 8, &rgb, test_neutral);
    for (rgb, 0..) |pixel, i| {
        const c = (i / 11) % 2 + (i % 11) % 2;
        try testing.expectEqual(scale(q3_levels, @as(i32, raw[i]) * 16), pixel[c]);
    }
}

test "opposite colour follows the smooth diagonal only on a resolved edge" {
    var rgb = [_][3]u16{
        .{ 0, 10000, 1000 },  .{ 0, 10000, 1000 },
        .{ 0, 10000, 61000 }, .{ 0, 10000, 1000 },
    };
    const centre = [3]u16{ 20000, 10000, 0 };
    const edge = diagonal(q3_levels, &rgb, test_neutral, centre, 2, .{ 0, 1, 2, 3 });
    try testing.expect(edge > 1000 and edge < 2000);
    try testing.expectEqual(edge, diagonal(q3_levels, &rgb, test_neutral, centre, 2, .{ 1, 0, 3, 2 }));
    try testing.expectEqual(16000, diagonal(q3_levels, &rgb, test_neutral, .{ 65535, 10000, 0 }, 2, .{ 0, 1, 2, 3 }));
    rgb[2][2] = 1100;
    try testing.expectEqual(1025, diagonal(q3_levels, &rgb, test_neutral, centre, 2, .{ 0, 1, 2, 3 }));
}

test "green follows a resolved edge, retaining the symmetric estimate at borders and saturation" {
    const smooth = Axis.init(3000, 3000, 6000);
    const edge = Axis.init(3000, 15000, 6000);
    const along = greenEstimate(q3_levels, 3000, 0.5, smooth, edge, true);
    try testing.expectEqual(along, greenEstimate(q3_levels, 3000, 0.5, edge, smooth, true));
    try testing.expect(along >= scale(q3_levels, 16 * 3000) and along < scale(q3_levels, 16 * 3500));
    try testing.expectEqual(scale(q3_levels, 16 * 6000), greenEstimate(q3_levels, 3000, 0.5, smooth, edge, false));
    try testing.expectEqual(greenEstimate(q3_levels, q3_levels.white, 0.5, smooth, edge, false), greenEstimate(q3_levels, q3_levels.white, 0.5, smooth, edge, true));
    try testing.expectEqual(scale(q3_levels, 16 * 3000), greenEstimate(q3_levels, 3000, 0.5, smooth, smooth, true));
}

test "directional green scales curvature by the neutral and bounds large corrections" {
    const edge = Axis.init(3000, 3000, 30000);
    const peak = Axis.init(3000, 3000, 5900);
    const dip = Axis.init(3000, 3000, 6100);
    try testing.expect(greenEstimate(q3_levels, 3000, 0.001, peak, edge, true) < 65535);
    try testing.expectEqual(65535, greenEstimate(q3_levels, 3000, 0.001, Axis.init(3000, 3000, 5800), edge, true));
    try testing.expectEqual(0, greenEstimate(q3_levels, 3000, 0.001, dip, edge, true));
    const half = greenEstimate(q3_levels, 3000, 0.5, peak, edge, true);
    try testing.expect(half > greenEstimate(q3_levels, 3000, 1, peak, edge, true));
}

test "a resolved edge steers missing colour along either axis or diagonal" {
    const a = [3]u16{ 1000, 1000, 41000 };
    const b = [3]u16{ 41000, 41000, 1000 };
    const pair = [_][3]u16{ a, b };
    const v = average(q3_levels, &pair, test_neutral, 11000, 0, .{ 0, 1 });
    // A fixed slope gives 16000, direct interpolation gives 11000.
    try testing.expect(v > 11000 and v < 12000);
    try testing.expectEqual(v, average(q3_levels, &pair, test_neutral, 11000, 0, .{ 1, 0 }));
    const corners = [_][3]u16{ a, b, a, b };
    try testing.expectEqual(quantize(v), diagonal(q3_levels, &corners, test_neutral, .{ 0, 11000, 20000 }, 0, .{ 0, 1, 2, 3 }));
    try testing.expectEqual(16000, diagonal(q3_levels, &corners, test_neutral, .{ 0, 11000, 65535 }, 0, .{ 0, 1, 2, 3 }));
}

test "colour reversals, small jumps, clipping and extrapolation keep the neutral slope" {
    const a = [3]u16{ 1000, 1000, 41000 };
    const b = [3]u16{ 41000, 41000, 1000 };
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, b, 11000, 2, test_neutral[2]));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, .{ 41000, 1100, 0 }, 1050, 0, 0.5));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, .{ 1100, 41000, 0 }, 11000, 0, 0.5));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, .{ 65535, 41000, 0 }, 11000, 0, 0.5));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, b, 42000, 0, 0.5));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, b, 500, 0, 0.5));
    try testing.expectEqual(0, slopeCorrection(q3_levels, a, b, 21000, 0, 0.5));
}

test "integer noise gate matches the original threshold for every RGB16 pair sum" {
    // At a fixed sum both tests are monotone in the absolute difference.
    // Check the nearest attainable differences on either side of the boundary.
    inline for (.{ q3_levels, zr_levels, Levels{ .black = 64, .white = 16314 } }) |levels| {
        for (0..2 * 65535 + 1) |sum| {
            const variance = 16 + @as(f64, @floatFromInt(sum)) * (65535.0 / @as(f64, levels.white - levels.black));
            const threshold = 9 * variance;
            const edge = @min(sum, 2 * 65535 - sum, @as(usize, @intFromFloat(@sqrt(threshold))));
            for (edge -| 1..edge + 3) |delta| {
                if (sum < delta or sum + delta > 2 * 65535 or (sum + delta) % 2 != 0) continue;
                const a: u16 = @intCast((sum - delta) / 2);
                const b: u16 = @intCast((sum + delta) / 2);
                try testing.expectEqual(@as(f64, @floatFromInt(delta * delta)) > threshold, excessEnergy(levels, a, b) > 0);
            }
        }
    }
}

test "ZR 14-bit sites subtract 1008 and clamp under-black" {
    const raw = [_]u16{ 1007, 1008, 1009, 16383 };
    var rgb: [4][3]u16 = undefined;
    try zr(&raw, 2, 2, &rgb, test_neutral);
    try testing.expectEqual(0, rgb[0][0]);
    try testing.expectEqual(0, rgb[1][1]);
    try testing.expectEqual(4, rgb[2][1]);
    try testing.expectEqual(65535, rgb[3][2]);
}

test "green follows a smooth quadratic until a high-contrast step crosses it" {
    // G(t) = 3000 + 100*t², with measured colour half of green.
    // Keep the perpendicular pair sum constant while changing its contrast.
    const smooth = Axis.init(3100, 3100, 3400);
    const flat = Axis.init(8000, 8000, 23000);
    const across = Axis.init(1000, 15000, 23000);
    const quadratic = greenEstimate(q3_levels, 1500, 0.5, smooth, flat, true);
    try testing.expectEqual(scale(q3_levels, 3000 * 16), quadratic);
    const green = greenEstimate(q3_levels, 1500, 0.5, smooth, across, true);
    try testing.expectEqual(green, greenEstimate(q3_levels, 1500, 0.5, across, smooth, true));
    try testing.expect(green > scale(q3_levels, 2900 * 16) and green < quadratic);
}

test "GR III uses the Ricoh black pedestal and DNG white" {
    const raw = [_]u16{ 64, 65, 8189, 16314 };
    var rgb: [4][3]u16 = undefined;
    try gr3(&raw, 2, 2, &rgb, test_neutral, 64, 16314);
    try testing.expectEqual(0, rgb[0][0]);
    try testing.expectEqual(4, rgb[1][1]);
    try testing.expectEqual(32768, rgb[2][1]);
    try testing.expectEqual(65535, rgb[3][2]);
    try testing.expectError(error.InvalidSample, gr3(&.{ 64, 65, 8189, 16315 }, 2, 2, &rgb, test_neutral, 64, 16314));
}

test "GR III scales missing colours against the same DNG levels as measured sites" {
    const raw = [_]u16{ 511, 1512, 1512, 15355 };
    var rgb: [4][3]u16 = undefined;
    try gr3(&raw, 2, 2, &rgb, test_neutral, 512, 15355);
    for (rgb) |pixel| try testing.expectEqual([3]u16{ 0, 4415, 65535 }, pixel);
    try testing.expectError(error.InvalidSample, gr3(&.{ 511, 1512, 1512, 15356 }, 2, 2, &rgb, test_neutral, 512, 15355));
}

test "a narrow stripe with constant colour differences has no alternating tint along its length" {
    try checkStripe(demosaic);
    try checkStripe(q3);
}

fn checkStripe(comptime reconstruct: anytype) !void {
    // A 1.5-pixel stripe covers one column fully and the next by half.
    // Moving it by one pixel exchanges red and blue sampling phases.
    const size = 16;
    var raw: [size * size]u16 = undefined;
    var rgb: [raw.len][3]u16 = undefined;
    for ([_]usize{ 1, size }) |along| {
        for (7..9) |start| {
            for (&raw, 0..) |*sample, i| {
                const x = i % size;
                const y = i / size;
                const across = if (along == 1) y else x;
                const green: u16 = if (across == start) 9600 else if (across == start + 1) 5600 else 1600;
                const channels = [3]u16{ green / 2 + 1200, green, green / 2 - 600 };
                sample.* = q3_levels.black + channels[(x & 1) + (y & 1)];
            }
            try reconstruct(&raw, size, size, &rgb, .{ 0.5, 1, 0.5 });
            for (4..size - 4) |y| {
                for (4..size - 4) |x| {
                    const i = y * size + x;
                    const a = rgb[i];
                    const b = rgb[i - along];
                    for ([_]usize{ 0, 2 }) |c| {
                        const colour = @as(i32, a[c]) - b[c];
                        const green = @as(i32, a[1]) - b[1];
                        // Allow one sensor code of rounding at 2x gain.
                        try testing.expect(@abs(2 * colour - green) <= 8);
                    }
                }
            }
        }
    }
}

test "Q3 relative interpolation preserves RGGB measurements and transposes exactly" {
    const side = 13;
    var raw: [side * side]u16 = undefined;
    var transposed: [raw.len]u16 = undefined;
    var rgb: [raw.len][3]u16 = undefined;
    var rotated: [raw.len][3]u16 = undefined;
    for (&raw, 0..) |*v, i| {
        v.* = switch (i % 17) {
            0 => 1,
            1 => 512,
            2 => 16383,
            else => @intCast(1 + (i * 1237) % 16383),
        };
        transposed[(i % side) * side + i / side] = v.*;
    }
    try q3(&raw, side, side, &rgb, test_neutral);
    const original = rgb;
    for ([_]bool{ false, true }) |colour| {
        for ([_]u16{ 0, 800, 1600, 3200, 8000 }) |iso| {
            const settings = Q3Noise{ .iso = iso, .colour = colour };
            try q3Relative(&raw, side, side, &rgb, test_neutral, settings);
            try q3Relative(&transposed, side, side, &rotated, test_neutral, settings);
            var changed = false;
            for (rgb, 0..) |pixel, i| {
                const c = (i / side) % 2 + (i % side) % 2;
                try testing.expectEqual(scale(q3_levels, @as(i32, raw[i]) * 16), pixel[c]);
                try testing.expectEqual(pixel, rotated[(i % side) * side + i / side]);
                changed = changed or pixel[1] != original[i][1];
            }
            try testing.expectEqual(iso > 800, changed);
        }
    }
}

test "Q3 Colour retains negative red contributions only at missing sites" {
    const raw = [_]u16{ 384, 768 };
    const rgb = [_][3]u16{ .{ 0, 512, 0 }, .{ 1057, 512, 0 } };
    const levels = Levels{ .black = q3_levels.black, .relative = true };
    // Both green neighbours equal the centre. ISO therefore changes
    // only the contribution of the red sample 128 codes below black.
    for ([_]f64{ 0, 0.5, 1 }, [_]u16{ 529, 396, 264 }) |strength, expected| {
        const pair = Chroma{ .raw = &raw, .strength = strength };
        try testing.expectEqual(expected, relativePair(levels, pair, &rgb, test_neutral, 512, 0, 0, 1));
    }
}

test "Q3 flat competing axes and extrapolation tolerate a one-code change" {
    var raw: [81]u16 = @splat(1512);
    var rgb: [raw.len][3]u16 = undefined;
    raw[31] = 10512;
    raw[49] = 10512;
    try q3(&raw, 9, 9, &rgb, test_neutral);
    const original = rgb[40][1];
    try testing.expectEqual(scale(q3_levels, 16 * (5500 + 512)), original);
    raw[41] += 1;
    try q3(&raw, 9, 9, &rgb, test_neutral);
    try testing.expect(@abs(@as(i32, rgb[40][1]) - original) <= 5);
    raw[39] = 512;
    raw[41] = 514;
    try q3(&raw, 9, 9, &rgb, test_neutral);
    const shadow = rgb[40][1];
    raw[41] += 1;
    try q3(&raw, 9, 9, &rgb, test_neutral);
    try testing.expect(@abs(@as(i32, rgb[40][1]) - shadow) <= 5);

    for (&raw, 0..) |*code, i| {
        const x = i % 9;
        const y = i / 9;
        code.* = if ((x ^ y) & 1 == 0) 8512 else if (x == 5) 6512 else 4512;
    }
    try q3(&raw, 9, 9, &rgb, test_neutral);
    const red = rgb[41][0];
    raw[41] += 1;
    try q3(&raw, 9, 9, &rgb, test_neutral);
    try testing.expect(@abs(@as(i32, rgb[41][0]) - red) <= 16);
}

test "Q3 avoids a green discontinuity at sensor white" {
    var raw: [81]u16 = @splat(1512);
    var rgb: [raw.len][3]u16 = undefined;
    for ([_]usize{ 22, 38, 42, 58 }) |i| raw[i] = 2512;
    raw[40] = 16382;
    try q3(&raw, 9, 9, &rgb, test_neutral);
    const previous = rgb[40];
    raw[40] += 1;
    try q3(&raw, 9, 9, &rgb, test_neutral);
    try testing.expectEqual(65535, rgb[40][0]);
    for (1..3) |c| try testing.expect(@abs(@as(i32, rgb[40][c]) - previous[c]) < 160);
}

test "Q3 shadow fallback stays continuous as the measured colour approaches white" {
    var raw: [81]u16 = @splat(512);
    var rgb: [raw.len][3]u16 = undefined;
    for ([_]usize{ 22, 38, 42, 58 }) |i| raw[i] = 2512;
    raw[40] = 16135;
    try q3(&raw, 9, 9, &rgb, test_neutral);
    const green = rgb[40][1];
    raw[40] += 1;
    try q3(&raw, 9, 9, &rgb, test_neutral);
    try testing.expect(@abs(@as(i32, rgb[40][1]) - green) < 160);
}

test "Q3 red curvature floor preserves measured samples, blue sites and stronger corrections" {
    // Isolate the curvature floor on a tile without a diffusion interior.
    const side = 8;
    var raw: [side * side]u16 = @splat(3000);
    const r = 4 * side + 4;
    const b = 5 * side + 5;
    raw[r] += 150;
    raw[b] += 150;
    var original: [raw.len][3]u16 = undefined;
    var changed: [raw.len][3]u16 = undefined;
    for ([_]f64{ 0.43, 0.50, 0.55 }) |red| {
        const neutral = [3]f64{ red, 1, 0.43 };
        try q3Relative(&raw, side, side, &original, neutral, .{ .iso = 200 });
        try q3Relative(&raw, side, side, &changed, neutral, .{ .iso = 200, .low_iso_colour = true });
        if (red >= 0.5) {
            try std.testing.expectEqual(original, changed);
        } else {
            try std.testing.expect(changed[r][1] > original[r][1]);
            try std.testing.expectEqual(original[b][1], changed[b][1]);
            for (0..raw.len) |i| {
                const channel = (i % side & 1) + (i / side & 1);
                try std.testing.expectEqual(original[i][channel], changed[i][channel]);
            }
        }
    }
}

test "Q3 direction diffusion agrees across strip and worker seams" {
    const w = Directions.span + 11;
    const h = 43;
    var raw: [w * h]u16 = undefined;
    for (&raw, 0..) |*code, i| code.* = if (i % 29 == 0) 16383 else @intCast(1 + (i * 3571) % 16383);
    var expected: [raw.len][3]u16 = undefined;
    var actual: [raw.len][3]u16 = undefined;
    var frame = Frame{
        .raw = &raw,
        .width = w,
        .height = h,
        .output = &expected,
        .neutral = test_neutral,
        .noise = .{ .iso = 200, .low_iso_colour = true },
        .directions = .shared,
    };
    const levels = Levels{ .black = 512, .relative = true };
    greenStrip(levels, &frame, 0, h, 0, 16, true);
    greenStrip(levels, &frame, 0, h, 16, w, true);
    frame.output = &actual;
    runPass(levels, .green, &frame, true);
    try testing.expectEqualSlices([3]u16, &expected, &actual);
    greenStrip(levels, &frame, 0, h, 0, w, false);
    var changed = false;
    for (actual, expected, 0..) |base, pixel, i| {
        const x = i % w;
        const y = i / w;
        if (x < 4 or x + 4 >= w or y < 4 or y + 4 >= h or raw[i] == 16383)
            try testing.expectEqual(base, pixel);
        changed = changed or base[1] != pixel[1];
    }
    try testing.expect(changed);
}

test "Q3 direction weights preserve the centre estimates on both Bayer phases" {
    const levels = Levels{ .black = 512, .relative = true };
    const settings = Q3Noise{ .iso = 200, .low_iso_colour = true };
    var cache = std.mem.zeroes(Directions);
    for (4..6) |c| {
        // Separate the local estimates by 64 codes per unit of weight.
        // A neighbouring impulse can move the blend but cannot replace them.
        cache.ring[c % 5][c / 2 + 1] = .{ .h = 192 + 4096, .v = 192, .share = 0 };
        for (c - 2..c + 3) |y| {
            for (c - 2..c + 3) |x| {
                if ((x ^ y) & 1 != 0) continue;
                const weight: i32 = if (x == c and y == c) 20 else if ((x ^ c) & 1 == 1) 8 else if (x == c or y == c) 2 else 1;
                const site = &cache.ring[y % 5][x / 2 + 1];
                site.share = 1;
                try std.testing.expectEqual(scale(levels, 16 * (levels.black + 64 * weight)), cache.twice(levels, settings, c, c));
                site.share = 0;
            }
        }
    }
}
