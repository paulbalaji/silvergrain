//! Fine detail in the optional ISO 12800 Sony Monochrome comparison.
//! The upright crop keeps the RGGB origin. Work on encoded grey values
//! after the contrast curve, reading grey from the red component.
const std = @import("std");
const Pixel = [4]u16;
const Weight = @Vector(2, i32);
const Kernel = [3][3]Weight;

// Signed differences from the centre, in 1/1024 units. Index by absolute
// row and column distance. The two responses meet the 5x5 mean at codes
// 16384 and 49152. See the single-frame calibration in raw-profiles.md.
const red = Kernel{
    .{ .{ 0, 0 }, .{ -76, -48 }, .{ 8, 64 } },
    .{ .{ -76, -48 }, .{ -4, -56 }, .{ 32, 21 } },
    .{ .{ 8, 64 }, .{ 32, 21 }, .{ -38, -22 } },
};
const green = Kernel{
    .{ .{ 0, 0 }, .{ -60, 56 }, .{ -4, -40 } },
    .{ .{ -48, -68 }, .{ 22, 20 }, .{ 40, 30 } },
    .{ .{ -16, -44 }, .{ 34, 62 }, .{ -56, -64 } },
};
const blue = Kernel{
    .{ .{ 0, 0 }, .{ -46, -78 }, .{ 34, 2 } },
    .{ .{ -46, -78 }, .{ 28, 72 }, .{ 0, -12 } },
    .{ .{ 34, 2 }, .{ 0, -12 }, .{ -8, -16 } },
};

// The shadow fit combines grey differences with differences between
// groups of like sensor sites. Raw taps sum to zero for each group of
// sites of the same colour. They include the +1 EV scale, halved at 0 EV.
const redGray = Kernel{
    .{ .{ 0, 0 }, .{ 42, -2 }, .{ 30, 66 } },
    .{ .{ 42, -2 }, .{ -18, -58 }, .{ 12, 13 } },
    .{ .{ 30, 66 }, .{ 12, 13 }, .{ -20, -16 } },
};
const redRaw = Kernel{
    .{ .{ 12272, 352 }, .{ -1032, -134 }, .{ -2952, -52 } },
    .{ .{ -1032, -134 }, .{ 0, 0 }, .{ 516, 67 } },
    .{ .{ -2952, -52 }, .{ 516, 67 }, .{ -116, -36 } },
};
const greenGray = Kernel{
    .{ .{ 0, 0 }, .{ 20, 80 }, .{ 4, -36 } },
    .{ .{ -16, -60 }, .{ 20, 18 }, .{ 22, 24 } },
    .{ .{ 20, -28 }, .{ 18, 58 }, .{ -28, -56 } },
};
const greenRaw = Kernel{
    .{ .{ 8600, 48 }, .{ -896, -92 }, .{ -1256, -8 } },
    .{ .{ -1436, -88 }, .{ 0, 0 }, .{ 718, 44 } },
    .{ .{ -1764, 0 }, .{ 448, 46 }, .{ -640, -8 } },
};
const blueGray = Kernel{
    .{ .{ 0, 0 }, .{ -24, -60 }, .{ 38, 4 } },
    .{ .{ -24, -60 }, .{ 40, 70 }, .{ 5, -12 } },
    .{ .{ 38, 4 }, .{ 5, -12 }, .{ -10, -14 } },
};
const blueRaw = Kernel{
    .{ .{ 6920, 440 }, .{ 562, -108 }, .{ -1874, -64 } },
    .{ .{ 562, -108 }, .{ 0, 0 }, .{ -281, 54 } },
    .{ .{ -1874, -64 }, .{ -281, 54 }, .{ 144, -46 } },
};

fn bounded(z: u16, low: u16, high: u16, response: Weight, mix: f64, divisor: f64) u16 {
    const a: f64 = @floatFromInt(response[0]);
    const b: f64 = @floatFromInt(response[1]);
    const delta = (a + mix * (b - a)) / divisor;
    const t = delta / 3072;
    const value = @round(@as(f64, @floatFromInt(z)) + delta / (1 + t * t));
    if (value <= 0 or value >= 65535 or value < @as(f64, @floatFromInt(low)) or value > @as(f64, @floatFromInt(high))) return z;
    return @intFromFloat(value);
}

fn corrected(pixels: []const Pixel, width: usize, i: usize, raw: []const u16, pitch: usize, perturbed: bool, comptime row: usize, comptime col: usize) u16 {
    const z = pixels[i][0];
    if (z == 0 or z == 65535) return z;
    const kernel = if (row != col) green else if (row == 0) red else blue;
    const grey = if (row != col) greenGray else if (row == 0) redGray else blueGray;
    const sensor = if (row != col) greenRaw else if (row == 0) redRaw else blueRaw;
    var shadow: Weight = @splat(0);
    var detail: Weight = @splat(0);
    var sum: u32 = 0;
    var low = z;
    var high = z;
    var response: Weight = @splat(0);
    inline for (0..5) |y| {
        inline for (0..5) |x| {
            const dy = if (y < 2) 2 - y else y - 2;
            const dx = if (x < 2) 2 - x else x - 2;
            // Transpose the second green phase to keep the red axis fixed.
            const transpose = row == 1 and col == 0;
            const u = if (transpose) dx else dy;
            const vcol = if (transpose) dy else dx;
            const v = pixels[i - 2 * width - 2 + y * width + x][0];
            low = @min(low, v);
            high = @max(high, v);
            sum += v;
            const diff: Weight = @splat(@as(i32, v) - z);
            response += kernel[u][vcol] * diff;
            if (z < 24576) {
                shadow += grey[u][vcol] * diff;
                detail += sensor[u][vcol] * @as(Weight, @splat(raw[y * pitch + x]));
            }
        }
    }
    const mix = std.math.clamp(@as(f64, @floatFromInt(sum)) / (25 * 32768) - 0.5, 0, 1);
    const base = bounded(z, low, high, response, mix, 1024);
    if (z >= 24576) return base;
    const combined = if (perturbed) shadow + detail else shadow + shadow + detail;
    const dark = bounded(z, low, high, combined, mix, if (perturbed) 1024 else 2048);
    if (z <= 8192) return dark;
    const weight: u32 = z - 8192;
    return @intCast((weight * base + (16384 - weight) * dark + 8192) >> 14);
}

pub fn finish(pixels: []Pixel, width: usize, mosaic: []const u16, pitch: usize, perturbed: bool) void {
    const height = pixels.len / width;
    // Store the result in green until every window has read the original.
    inline for (0..2) |row| {
        inline for (0..2) |col| {
            var y: usize = 2 + row;
            while (y + 2 < height) : (y += 2) {
                var x: usize = 2 + col;
                while (x + 2 < width) : (x += 2) {
                    const i = y * width + x;
                    pixels[i][1] = corrected(pixels, width, i, mosaic[(y - 2) * pitch + x - 2 ..], pitch, perturbed, row, col);
                }
            }
        }
    }
    for (pixels) |*p| p.* = .{ p[1], p[1], p[1], p[3] };
}

test "Sony Monochrome resolves the four phases without feeding corrections back" {
    const cases = [_]struct { z: u16, step: u16, expected: [4]u16 }{
        .{ .z = 12000, .step = 512, .expected = .{ 12013, 12009, 11997, 11988 } },
        .{ .z = 32768, .step = 4096, .expected = .{ 32581, 32881, 32656, 32545 } },
        .{ .z = 50000, .step = 512, .expected = .{ 49982, 50044, 49982, 49965 } },
    };
    for (cases) |c| {
        for (c.expected, 0..) |expected, phase| {
            var frame: [64]Pixel = @splat(.{ c.z, c.z, c.z, 57 });
            const i = (2 + phase / 2) * 8 + 2 + phase % 2;
            const east = c.z + c.step;
            const corner = c.z - c.step / 2;
            frame[i + 1] = .{ east, east, east, 57 };
            frame[i - 18] = .{ corner, corner, corner, 57 };
            finish(&frame, 8, &@as([64]u16, @splat(512)), 8, false);
            try std.testing.expectEqual(Pixel{ expected, expected, expected, 57 }, frame[i]);
            try std.testing.expectEqual(Pixel{ corner, corner, corner, 57 }, frame[i - 18]);
        }
    }
}

test "Sony Monochrome keeps endpoints and rejects overshoot" {
    var frame: [64]Pixel = @splat(.{ 12000, 12000, 12000, 65535 });
    frame[19] = @splat(12200);
    frame[36] = .{ 0, 0, 0, 729 };
    frame[37] = @splat(65535);
    const before = frame;
    finish(&frame, 8, &@as([64]u16, @splat(512)), 8, false);
    try std.testing.expectEqual(before[36], frame[36]);
    try std.testing.expectEqual(before[37], frame[37]);
    for (frame, before) |p, old| {
        try std.testing.expectEqual(old[3], p[3]);
        if (old[0] != 0 and old[0] != 65535) try std.testing.expect(p[0] > 0 and p[0] < 65535);
    }
    var impulse: [36]Pixel = @splat(@splat(12000));
    // A bright diagonal has negative weight in both the grey and shadow fits.
    impulse[21] = @splat(12512);
    finish(&impulse, 6, &@as([36]u16, @splat(512)), 6, false);
    try std.testing.expectEqual(@as(u16, 12000), impulse[14][0]);
}

test "Sony shadow detail reads compacted rows and scales the raw signal with exposure" {
    const expected = [2][4]u16{ .{ 6476, 6333, 6263, 6178 }, .{ 6806, 6583, 6518, 6388 } };
    for (expected, 0..) |values, exposure| {
        for (values, 0..) |target, phase| {
            var frame: [64]Pixel = @splat(@splat(6000));
            var raw: [80]u16 = @splat(512);
            const y = 2 + phase / 2;
            const x = 2 + phase % 2;
            raw[y * 10 + x] += 64;
            const i = y * 8 + x;
            frame[i + 1] = @splat(8048);
            frame[i - 18] = @splat(4976);
            finish(&frame, 8, &raw, 10, exposure == 1);
            try std.testing.expectEqual(Pixel{ target, target, target, 6000 }, frame[i]);
        }
    }
}
