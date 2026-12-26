// Offline only. Measure the contrast parameter q (EV) from the linear DNG
// and its matching Adobe Standard matrices, before exposure, tables or tone.
const std = @import("std");
const dng = @import("iphone_dng.zig");
const frame = @import("iphone_frame.zig");
const dcp = @import("dcp.zig");
const matrix = @import("dcp_matrix.zig");
const wb = @import("dcp_neutral.zig");
const Transform = @import("profile_probe.zig").Transform;
const RGB = [3]f64;
const side = 32;
const shift = 0.004 * 65535;

fn projection(forward: [9]f64, neutral: RGB) !RGB {
    // Transform the basis without clipping, normalize each ProPhoto row by
    // its white and restore green-relative camera units after cameraWhite.
    const white = try matrix.applyForward(forward, neutral, neutral);
    for (white) |v| if (v <= 0) return error.InvalidMatrix;
    var weights: RGB = undefined;
    for (&weights, 0..) |*weight, i| {
        var basis: RGB = @splat(0);
        basis[i] = 1;
        const rgb = try matrix.applyForward(forward, neutral, basis);
        weight.* = neutral[1] * (0.299 * rgb[0] / white[0] + 0.587 * rgb[1] / white[1] + 0.114 * rgb[2] / white[2]);
        if (!std.math.isFinite(weight.*) or weight.* <= 0) return error.InvalidMatrix;
    }
    return weights;
}

fn cameraWeights(input: *const dng.Input, p: dcp.Profile) !RGB {
    const ev = input.baseline + p.exposure_offset;
    if (p.curve != null or p.disable_black or !(ev >= 0 and ev <= 32)) return error.UnsupportedProfile;
    const white = try wb.iphoneNeutral(p, input.model, input.first, input.second, input.analog);
    const t = try Transform.init(p, input.model, white[0], white[1..4].*);
    return projection(t.forward, t.neutral);
}

fn tileEv(pixels: []const [3]u16, stride: usize, weights: RGB) !f64 {
    var sum: f64 = 0;
    for (0..side) |y| {
        for (pixels[y * stride ..][0..side]) |pixel| {
            // The measured inputs need no green-channel recovery.
            if (pixel[1] == 65535) return error.SaturatedGreen;
            var light: f64 = 0;
            inline for (pixel, weights) |value, weight| light += @as(f64, @floatFromInt(value)) * weight;
            sum += @sqrt(light + shift);
        }
    }
    const root = sum / (side * side);
    return -@log2(@max(1, root * root - shift));
}

fn contrast(tiles: []f64) !f64 {
    if (tiles.len < 2) return error.NoContrast;
    var sum: f64 = 0;
    for (tiles) |ev| sum += ev;
    if (!std.math.isFinite(sum)) return error.InvalidSample;
    const last = tiles.len - 1;
    const mean = sum / @as(f64, @floatFromInt(tiles.len));
    std.mem.sortUnstable(f64, tiles, {}, std.sort.asc(f64));
    // Linear interpolation at the 0.01st and 99.99th percentiles in EV.
    const tail = 0.0001 * @as(f64, @floatFromInt(last));
    const i: usize = @intFromFloat(tail);
    const t = tail - @as(f64, @floatFromInt(i));
    const bright = tiles[i] + (tiles[i + 1] - tiles[i]) * t;
    const dark = tiles[last - i] + (tiles[last - i - 1] - tiles[last - i]) * t;
    if (dark <= bright) return error.NoContrast;
    return -@log2(@as(f64, 0.18)) - 2 + 4 * (mean - bright) / (dark - bright);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) return error.ExpectedDngAndDcp;
    const dir = std.Io.Dir.cwd();
    const input = try dng.parse(try dir.readFileAlloc(init.io, args[1], arena, .limited(256 << 20)));
    const profile = try dcp.parse(try dir.readFileAlloc(init.io, args[2], arena, .limited(16 << 20)));
    const weights = try cameraWeights(&input, profile);
    const pixels = try frame.cameraFrame(arena, &input);
    const columns = @divExact(frame.width, side);
    const rows = @divExact(frame.height, side);
    const tiles = try arena.alloc(f64, rows * columns);
    for (0..rows) |y| {
        for (0..columns) |x| {
            const start = (y * frame.width + x) * side;
            tiles[y * columns + x] = try tileEv(pixels[start..], frame.width, weights);
        }
    }
    var buf: [64]u8 = undefined;
    try std.Io.File.stdout().writeStreamingAll(init.io, try std.fmt.bufPrint(&buf, "{d}\n", .{try contrast(tiles)}));
}

test "iPhone contrast projects unclipped camera samples in green-relative units" {
    const forward = [9]f64{ 0.68, 0.24, 0.04, 0.13, 0.93, -0.06, -0.02, 0.11, 0.73 };
    const neutral = RGB{ 1, 0.8, 0.5 };
    const weights = try projection(forward, neutral);
    const camera = RGB{ 0.02, 0.1, 1.3 };
    const rgb = try matrix.applyForward(forward, neutral, camera);
    const white = try matrix.applyForward(forward, neutral, neutral);
    try std.testing.expect(rgb[2] > 1 and rgb[1] < 0);
    var light: f64 = 0;
    for (weights, camera) |weight, value| light += weight * value;
    const expected = 0.8 * (0.299 * rgb[0] / white[0] + 0.587 * rgb[1] / white[1] + 0.114 * rgb[2] / white[2]);
    try std.testing.expectApproxEqAbs(expected, light, 1e-14);
    try std.testing.expectError(error.InvalidMatrix, projection(@splat(0), neutral));
}

test "iPhone contrast requires the matching Adobe Standard profile and supported exposure" {
    const identity = [9]f64{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    var input: dng.Input = undefined;
    input.model = wb.iphone_models[0];
    input.first = identity;
    input.second = identity;
    input.analog = @splat(1);
    input.baseline = 0;
    var p = dcp.Profile{
        .model = input.model,
        .name = "Adobe Standard",
        .matrix1 = identity,
        .matrix2 = identity,
        .illuminant1 = 17,
        .illuminant2 = 21,
        .forward1 = identity,
        .forward2 = identity,
    };
    const initial = try cameraWeights(&input, p);
    input.baseline = 32;
    try std.testing.expectEqual(initial, try cameraWeights(&input, p));
    p.exposure_offset = 1;
    try std.testing.expectError(error.UnsupportedProfile, cameraWeights(&input, p));
    p.exposure_offset = 0;
    p.model = wb.iphone_models[1];
    try std.testing.expectError(error.WrongModel, cameraWeights(&input, p));
    p.model = input.model;
    p.name = "Other";
    try std.testing.expectError(error.UnsupportedProfile, cameraWeights(&input, p));
}

test "iPhone contrast averages shifted roots inside a strided 32 pixel tile" {
    const stride = side + 1;
    var pixels: [side * stride][3]u16 = @splat(@splat(0));
    const weights = RGB{ 0.25, 0.5, 0.25 };
    try std.testing.expectEqual(0.0, try tileEv(&pixels, stride, weights));
    for (0..side) |y| {
        @memset(pixels[y * stride ..][0 .. side / 2], .{ 0, 32768, 0 });
        pixels[y * stride + side] = @splat(65535);
    }
    try std.testing.expectApproxEqAbs(-12.290420335723873, try tileEv(&pixels, stride, weights), 1e-12);
    pixels[pixels.len - 2] = .{ 65535, 65534, 65535 };
    _ = try tileEv(&pixels, stride, weights);
    pixels[pixels.len - 2][1] = 65535;
    try std.testing.expectError(error.SaturatedGreen, tileEv(&pixels, stride, weights));
}

test "iPhone contrast interpolates EV tails but keeps every tile in the mean" {
    const tiles = try std.testing.allocator.alloc(f64, 47628);
    defer std.testing.allocator.free(tiles);
    @memset(tiles, -5);
    @memset(tiles[100..104], -12);
    @memset(tiles[200..204], 0);
    try std.testing.expectError(error.NoContrast, contrast(tiles));
    tiles[100] = -10;
    tiles[200] = -2;
    // Each endpoint is 0.7627 of the way from the fifth to the sixth
    // sample, measured inward from its end of the sorted array.
    try std.testing.expectApproxEqAbs(2.97348879362651, try contrast(tiles), 1e-12);
    tiles[0] = std.math.nan(f64);
    try std.testing.expectError(error.InvalidSample, contrast(tiles));
}
