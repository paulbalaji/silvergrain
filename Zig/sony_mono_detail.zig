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

fn corrected(pixels: []const Pixel, width: usize, i: usize, comptime row: usize, comptime col: usize) u16 {
    const z = pixels[i][0];
    if (z == 0 or z == 65535) return z;
    const kernel = if (row != col) green else if (row == 0) red else blue;
    var sum: u32 = 0;
    var low = z;
    var high = z;
    var response: Weight = @splat(0);
    inline for (0..5) |y| {
        inline for (0..5) |x| {
            const dy = if (y < 2) 2 - y else y - 2;
            const dx = if (x < 2) 2 - x else x - 2;
            // Transpose the second green phase to keep the red axis fixed.
            const w = if (row == 1 and col == 0) kernel[dx][dy] else kernel[dy][dx];
            const v = pixels[i - 2 * width - 2 + y * width + x][0];
            low = @min(low, v);
            high = @max(high, v);
            sum += v;
            response += w * @as(Weight, @splat(@as(i32, v) - z));
        }
    }
    const mix = std.math.clamp(@as(f64, @floatFromInt(sum)) / (25 * 32768) - 0.5, 0, 1);
    const a: f64 = @floatFromInt(response[0]);
    const b: f64 = @floatFromInt(response[1]);
    const delta = (a + mix * (b - a)) / 1024;
    const t = delta / 3072;
    const value = @round(@as(f64, @floatFromInt(z)) + delta / (1 + t * t));
    // Preserve both endpoint masks and stay within the input 5x5 range.
    if (value <= 0 or value >= 65535 or value < @as(f64, @floatFromInt(low)) or value > @as(f64, @floatFromInt(high))) return z;
    return @intFromFloat(value);
}

pub fn finish(pixels: []Pixel, width: usize) void {
    const height = pixels.len / width;
    // Store the result in green until every window has read the original.
    inline for (0..2) |row| {
        inline for (0..2) |col| {
            var y: usize = 2 + row;
            while (y + 2 < height) : (y += 2) {
                var x: usize = 2 + col;
                while (x + 2 < width) : (x += 2) {
                    const i = y * width + x;
                    pixels[i][1] = corrected(pixels, width, i, row, col);
                }
            }
        }
    }
    for (pixels) |*p| p.* = .{ p[1], p[1], p[1], p[3] };
}

test "Sony Monochrome resolves the four phases without feeding corrections back" {
    const cases = [_]struct { z: u16, step: u16, expected: [4]u16 }{
        .{ .z = 12000, .step = 512, .expected = .{ 11972, 11984, 11990, 11979 } },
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
            finish(&frame, 8);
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
    finish(&frame, 8);
    try std.testing.expectEqual(before[36], frame[36]);
    try std.testing.expectEqual(before[37], frame[37]);
    for (frame, before) |p, old| {
        try std.testing.expectEqual(old[3], p[3]);
        if (old[0] != 0 and old[0] != 65535) try std.testing.expect(p[0] > 0 and p[0] < 65535);
    }
    var impulse: [36]Pixel = @splat(@splat(12000));
    impulse[15] = @splat(12512);
    finish(&impulse, 6);
    try std.testing.expectEqual(@as(u16, 12000), impulse[14][0]);
}
