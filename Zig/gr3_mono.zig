// Controlled GR III Adobe Monochrome at ISO 100, 200 and 320 to 500.
const std = @import("std");
const scene = @import("import_scene.zig");
const dng = @import("gr3_dng.zig");
const mono_detail = @import("mono_detail.zig");
const Pixel = [4]u16;
const radius = 14;
const side = 2 * radius + 1;

// Integrate the hue weight along the actual change in linear light.
// The slope rises from 1/2 at 1/8 to 1 at 1/4. Since it stays in [0,1],
// increasing either projection cannot reverse the blended tone.
fn hueIntegral(y: f64) f64 {
    if (y <= 0.125) return 0.5 * y;
    if (y >= 0.25) return y - 3.0 / 32.0;
    const t = y - 0.125;
    return 0.5 * y + 2 * t * t;
}

pub const Projection = enum { integrated, guarded };

pub fn projection(iso: u16, black: u16, white_level: u16, plus: bool) ?Projection {
    if (@import("gr3_detail.zig").supported(iso, black, white_level)) return .integrated;
    if (black != 128) return null;
    if ((iso == 320 and white_level == 16249) or (iso == 400 and white_level == 16122))
        return if (plus) .integrated else .guarded;
    return null;
}

// At ISO 320 and 400, small shadow shifts can amplify noise. Shrink
// them towards the original projection, tapering at both ends.
fn quiet(x: f64, y: f64) f64 {
    const floor = x / 32 * std.math.clamp((x - 1.0 / 128.0) * 32, 0, 1);
    const weight = std.math.clamp((0.125 - x) * 16, 0, 1);
    return y - std.math.clamp(y - x, -floor, floor) * weight;
}

fn light(x: f64) f64 {
    return scene.toLab(@splat(x))[0];
}

// Restore at most half a unit of the original profile effect in L*.
// Outside the midtones only the shadow guard can change the blend.
fn midtones(x: f64, y: f64, neutral: f64) f64 {
    // Taper on the blended tone. Using the original here can darken
    // a flat projection as the original gets brighter.
    if (y < 0.08 or y > 0.7) return y;
    const l = light(y);
    const w = std.math.clamp((l - 36) / 18, 0, 1) * std.math.clamp((86 - l) / 12, 0, 1);
    if (w == 0) return y;
    const shift = 0.5 * w * std.math.clamp(light(x) - light(neutral), -1, 1);
    return scene.fromLab(.{ l + shift, 0, 0 })[0];
}

pub fn hueCode(late: f64, early: f64, plus: bool, neutral: ?f64) u16 {
    const shoulder: f64 = if (plus) 15.0 / 16.0 else 13.0 / 16.0;
    if (late <= 0 or late >= shoulder) return scene.proPhoto(late);
    // Preserve the black mask even where a positive input rounds to zero.
    if (late < 1.0 / 65535.0 and scene.proPhoto(late) == 0) return 0;
    const limit = 0.875 * @min(late, shoulder - late);
    const target = late + std.math.clamp(early - late, -limit, limit);
    const y = late + (hueIntegral(target) - hueIntegral(late));
    // Small reset-only lift below quarter grey, tapering to zero at black.
    const v = if (plus) y else y + @max(0, @min(y, 0.25 - y)) / 128;
    const output = if (neutral) |g| midtones(late, quiet(late, v), g) else v;
    return @max(1, scene.proPhoto(output));
}

test "GR III ISO 500 preserves tone order, black and the upper shoulder" {
    for ([_]bool{ false, true }) |plus| {
        const shoulder: f64 = if (plus) 0.9375 else 0.8125;
        for (0..128) |i| {
            const y = @as(f64, @floatFromInt(i)) * 1e-11;
            try std.testing.expectEqual(scene.proPhoto(y) == 0, hueCode(y, 0, plus, null) == 0);
            try std.testing.expectEqual(scene.proPhoto(y) == 0, hueCode(y, 1, plus, null) == 0);
        }
        for ([_]f64{ 0, 0.0625, 0.125, 0.25, 0.5, shoulder, 1 }) |fixed| {
            try std.testing.expectEqual(0, hueCode(0, fixed, plus, null));
            try std.testing.expectEqual(scene.proPhoto(shoulder), hueCode(shoulder, fixed, plus, null));
            try std.testing.expectEqual(65535, hueCode(1, fixed, plus, null));
            var last_late: u16 = 0;
            var last_early: u16 = 0;
            for (0..1025) |i| {
                const y = @as(f64, @floatFromInt(i)) / 1024;
                const late = hueCode(y, fixed, plus, null);
                const early = hueCode(fixed, y, plus, null);
                try std.testing.expect(late >= last_late and early >= last_early);
                last_late = late;
                last_early = early;
            }
        }
    }
    try std.testing.expectEqual(scene.proPhoto(0.09375), hueCode(0.125, 0.0625, true, null));
    try std.testing.expect(hueCode(0.125, 0.125, false, null) > hueCode(0.125, 0.125, true, null));
    try std.testing.expectEqual(scene.proPhoto(0.375), hueCode(0.25, 0.375, false, null));
}

test "GR III lower gain guard only applies to the measured level pairs at reset" {
    const expect = std.testing.expect;
    try expect(projection(320, 128, 16249, false) == .guarded);
    try expect(projection(400, 128, 16122, false) == .guarded);
    try expect(projection(320, 128, 16249, true) == .integrated);
    try expect(projection(400, 128, 16122, true) == .integrated);
    try expect(projection(500, 256, 15867, false) == .integrated);
    try expect(projection(500, 512, 15355, true) == .integrated);
    try expect(projection(320, 128, 16122, false) == null);
    try expect(projection(400, 256, 16122, false) == null);
    try expect(projection(0, 128, 16249, false) == null);
}

test "GR III shadow guard retains strong changes and leaves the toe and high tones alone" {
    const x = 0.0625;
    try std.testing.expectEqual(x, quiet(x, x + 1.0 / 1024.0));
    try std.testing.expectEqual(x, quiet(x, x - 1.0 / 1024.0));
    try std.testing.expectEqual(x + 1.0 / 512.0, quiet(x, x + 1.0 / 256.0));
    try std.testing.expectEqual(0.005, quiet(0.004, 0.005));
    try std.testing.expectEqual(0.25, quiet(0.125, 0.25));
    try std.testing.expectEqual(0.07, midtones(0.07, 0.07, 0.5));
    try std.testing.expectEqual(0.75, midtones(0.75, 0.75, 0.25));
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), light(midtones(0.25, 0.25, 0.1)) - light(0.25), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -0.5), light(midtones(0.25, 0.25, 0.5)) - light(0.25), 1e-9);
}

test "GR III guarded midtones cannot reverse a rising projection" {
    try std.testing.expectEqual(hueCode(0.5, 0.55, false, 0.1), hueCode(0.6, 0.55, false, 0.1));
    for ([_]f64{ 0, 0.1, 0.4, 0.7, 1 }) |neutral| {
        for ([_]f64{ 0, 0.01, 0.0625, 0.125, 0.25, 0.55, 0.8125, 1 }) |fixed| {
            var late: u16 = 0;
            var early: u16 = 0;
            for (0..1025) |i| {
                const y = @as(f64, @floatFromInt(i)) / 1024;
                const a = hueCode(y, fixed, false, neutral);
                const b = hueCode(fixed, y, false, neutral);
                try std.testing.expect(a >= late and b >= early);
                late = a;
                early = b;
            }
        }
    }
}

// Keep the ordinary grey code exact even when the linear Look channels
// need rounding. Alpha is restored after the neighbourhood pass.
pub fn packBlue(rgb: [3]f64, grey: u16) Pixel {
    var out: Pixel = undefined;
    for (rgb, 0..) |v, i| out[i] = @import("warp_probe.zig").quantize(std.math.clamp(v, 0, 1) * 65535);
    out[3] = grey;
    return out;
}

// +1 EV uses a single linear red excess code in the first channel.
pub fn packRed(rgb: [3]f64, grey: u16) Pixel {
    const excess = rgb[0] - @max(11.0 / 16.0, 1.5 * rgb[1], 1.5 * rgb[2]);
    const code = @import("warp_probe.zig").quantize(std.math.clamp(excess, 0, 1) * 65535);
    return .{ code, 0, 0, grey };
}

fn blue(p: Pixel) u8 {
    const r: u32 = p[0];
    const g: u32 = p[1];
    const b: u32 = p[2];
    // Linear blue between 1/4 and 9/16 with little red or green.
    return @intFromBool(b > 16383 and b < 36864 and b > 4 * r and b > 2 * g and 2 * g > 3 * r);
}

fn project(comptime plus: bool, pixels: []const Pixel, i: usize, width: usize, count: usize, samples: usize, decode: *const [65536]f64) u16 {
    const p = pixels[i];
    if (count * (if (plus) @as(usize, 4) else 8) <= samples or p[3] == 0 or p[3] == 65535) return p[3];
    if (plus and p[0] == 0) return p[3];
    // Reflect missing neighbours to keep the opposite Bayer phase.
    const x = i % width;
    const adjacent = [_]usize{
        if (x == 0) i + 1 else i - 1,
        if (x + 1 == width) i - 1 else i + 1,
        if (i < width) i + width else i - width,
        if (i + width >= pixels.len) i - width else i + width,
    };
    var red: f64 = 0;
    for (adjacent) |j| red += @floatFromInt(pixels[j][0]);
    red /= 4 * 65535;
    const coverage = @as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(samples));
    const y = decode[p[3]];
    if (plus) {
        // Lift broad red highlights only. Average the centre with the four
        // adjacent sites, limiting the lift at edges and in darker tones.
        if (y <= 7.0 / 16.0) return p[3];
        const center = @as(f64, @floatFromInt(p[0])) / 65535;
        const lift = @min((center + red) / 16, (y - 7.0 / 16.0) / 8, center / 2);
        return @min(65534, scene.proPhoto(y + @min(1, 4 * coverage - 1) * lift));
    }
    const g = @as(f64, @floatFromInt(p[1])) / 65535;
    const b = @as(f64, @floatFromInt(p[2])) / 65535;
    // Average red across Bayer phases. Fade at both ends of the blue
    // midtones and at the boundary with neutral or green.
    const mix = @min(g - red - 0.125 * (b - red), b - 1.5 * g, b - 0.1875, 0.5625 - b);
    if (mix <= 0) return p[3];
    var detail: f64 = 0;
    for (adjacent) |j| {
        const delta = decode[pixels[j][3]] - y;
        const t = delta / 0.0005;
        const d = 1 + t * t;
        detail += delta / (d * d);
    }
    // In deep blues, ramp in more slowly at the edge of a coloured
    // region. At full strength keep the brighter blues closer to D50.
    const strength = @min(1.0, (coverage - 0.125) * @min(8.0 / 3.0, 16 * (b - 0.1875)));
    const gain = std.math.clamp(0.28125 - 0.375 * b, 0.0625, 0.1875);
    const change = strength * std.math.clamp(mix * gain + detail, 0, mix * 0.5);
    return @max(1, scene.proPhoto(y - change));
}

fn span(position: usize, size: usize) usize {
    return @min(position + radius + 1, size) - (position -| radius);
}

// Tiny speculars do not give reliable evidence of a clipped scene.
// Ease in across half a percentage point around 1% white coverage.
pub fn whiteStrength(pixels: []const Pixel) f64 {
    var clipped: usize = 0;
    for (pixels) |p| clipped += @intFromBool(p[0] == 65535);
    const fraction = @as(f64, @floatFromInt(clipped)) / @as(f64, @floatFromInt(pixels.len));
    return std.math.clamp((fraction - 0.0075) / 0.005, 0, 1);
}

// At ISO 200 the 0 EV projection can clip before the +1 EV shoulder.
// Only borrow darker detail from the shoulder where a sensor channel
// still has headroom. Preserve the ordinary projection below 3/4 Y.
fn white(p: Pixel, count: usize, samples: usize, decode: *const [65536]f64, strength: f64) u16 {
    if (count * 8 <= samples or p[0] >= p[3] or p[2] == 65535) return p[3];
    const y = decode[p[3]];
    if (y <= 0.75) return p[3];
    const support = @as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(samples));
    const t = @min(1, (support - 0.125) * 4);
    const headroom = 1 - @as(f64, @floatFromInt(p[2])) / 65535;
    const drop = @min((y - 0.75) / 4, y - decode[p[0]]) * headroom / 4;
    return scene.proPhoto(y - strength * t * t * (3 - 2 * t) * drop);
}

pub fn finishWhites(pixels: []Pixel, width: usize, decode: *const [65536]f64, strength: f64) void {
    filter(.whites, pixels, width, decode, strength);
}

pub fn finish(comptime plus: bool, pixels: []Pixel, width: usize, decode: *const [65536]f64) void {
    filter(if (plus) .red else .blue, pixels, width, decode, 1);
}

const Mode = enum { red, blue, whites };

// A neighbour can read the first or last 14 rows of this strip, including
// green for the blue mask. Hold just those results until all strips join.
const Border = struct {
    codes: []u16 = &.{},
    top: []Pixel = &.{},
    bottom: []Pixel = &.{},

    fn finish(self: Border) void {
        if (self.top.len == 0) return;
        for (self.top, self.codes[0..self.top.len]) |*p, grey| p.* = .{ grey, grey, grey, 65535 };
        for (self.bottom, self.codes[self.top.len..]) |*p, grey| p.* = .{ grey, grey, grey, 65535 };
    }
};

fn filter(comptime mode: Mode, pixels: []Pixel, width: usize, decode: *const [65536]f64, strength: f64) void {
    const height = pixels.len / width;
    std.debug.assert(width <= dng.width and width >= side and height >= side);
    const Worker = struct {
        fn run(frame: []Pixel, w: usize, table: *const [65536]f64, gain: f64, borders: *[mono_detail.max_workers]Border, worker: usize, first: usize, last: usize) void {
            filterRows(mode, frame, w, table, gain, &borders[worker], first, last);
        }
    };
    var borders: [mono_detail.max_workers]Border = @splat(.{});
    const size = 2 * radius * width;
    const parallel = !@import("builtin").single_threaded and height >= mono_detail.max_workers * side;
    const storage = if (parallel) std.heap.page_allocator.alloc(u16, size * mono_detail.max_workers) catch null else null;
    defer if (storage) |scratch| std.heap.page_allocator.free(scratch);
    if (storage) |scratch| {
        for (&borders, 0..) |*border, i| border.codes = scratch[i * size ..][0..size];
    }
    mono_detail.runRows(height, storage != null, Worker.run, .{ pixels, width, decode, strength, &borders });
    for (borders) |border| border.finish();
}

// Prime the rolling window using real image rows above the strip. Only
// the image edges reduce the sample count. Red and grey stay immutable
// until the final projection in this strip.
fn filterRows(comptime mode: Mode, pixels: []Pixel, width: usize, decode: *const [65536]f64, strength: f64, border: *Border, first: usize, last: usize) void {
    const height = pixels.len / width;
    const keep: usize = if (border.codes.len == 0) 0 else radius;
    border.top = pixels[first * width ..][0 .. keep * width];
    border.bottom = pixels[(last - keep) * width ..][0 .. keep * width];
    const begin = first -| radius;
    var ring: [side][dng.width]u8 = undefined;
    var columns: [dng.width]u8 = @splat(0);
    for (begin..last + radius) |row| {
        const slot = &ring[row % side];
        for (columns[0..width], 0..) |*col, x| {
            if (row >= begin + side) col.* -= slot[x];
            if (row < height) {
                const pixel = pixels[row * width + x];
                slot[x] = switch (mode) {
                    .red => @intFromBool(pixel[0] != 0),
                    .blue => blue(pixel),
                    .whites => @intFromBool(decode[pixel[3]] > 0.75),
                };
                col.* += slot[x];
            }
        }
        if (row < first + radius) continue;
        const y = row - radius;
        const start = y * width;
        const rows = span(y, height);
        const saved = if (y < first + keep)
            border.codes[(y - first) * width ..][0..width]
        else if (y >= last - keep)
            border.codes[(y + 2 * keep - last) * width ..][0..width]
        else
            null;
        var count: usize = 0;
        for (columns[0..radius]) |col| count += col;
        for (start..start + width, 0..) |i, x| {
            if (x > radius) count -= columns[x - radius - 1];
            if (x + radius < width) count += columns[x + radius];
            const samples = rows * span(x, width);
            const grey = if (mode == .whites) white(pixels[i], count, samples, decode, strength) else project(mode == .red, pixels, i, width, count, samples, decode);
            if (saved) |codes| codes[x] = grey else pixels[i][1] = grey;
        }
    }
    for (pixels[(first + keep) * width .. (last - keep) * width]) |*p| p.* = .{ p[1], p[1], p[1], 65535 };
}

test "GR III blue support leaves isolated colours and neutral endpoints alone" {
    const area = side * side;
    const colour = packBlue(.{ 0.0625, 0.125, 0.375 }, 19000);
    const grey = packBlue(@splat(0.125), 20600);
    try std.testing.expectEqual(1, blue(colour));
    try std.testing.expectEqual(0, blue(grey));
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    var pixels: [area]Pixel = @splat(colour);
    const i = area / 2;
    try std.testing.expectEqual(colour[3], project(false, &pixels, i, side, area / 8, area, table));
    const full = project(false, &pixels, i, side, area, area, table);
    const partial = project(false, &pixels, i, side, area / 4, area, table);
    const expected = scene.proPhoto(table[colour[3]] - 1536.0 / 65535.0 * (0.28125 - 0.375 * 24576.0 / 65535.0));
    try std.testing.expectEqual(expected, full);
    try std.testing.expect(full < partial and partial < colour[3]);
    try std.testing.expectEqual(full, project(false, &pixels, i, side, (area + 1) / 2, area, table));
    for ([_]Pixel{ grey, .{ 0, 0, 0, 0 }, .{ 0, 8000, 24000, 65535 } }) |sample| {
        pixels[i] = sample;
        try std.testing.expectEqual(sample[3], project(false, &pixels, i, side, area, area, table));
    }
}

test "GR III rolling blue coverage matches independent windows through the last row" {
    const width = side + 4;
    const height = 2 * side + 3;
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    var original: [width * height]Pixel = undefined;
    for (&original, 0..) |*p, i| {
        const x = i % width;
        const y = i / width;
        const rgb: [3]f64 = if (y < side and x < side / 2 or i % 11 == 0)
            .{ 0.0625, 0.125, 0.375 }
        else
            @splat(0.1);
        p.* = packBlue(rgb, scene.proPhoto(scene.luminance(rgb)));
    }
    var pixels = original;
    finish(false, &pixels, width, table);
    var changed: usize = 0;
    for (pixels, 0..) |p, i| {
        const x = i % width;
        const y = i / width;
        var count: usize = 0;
        var samples: usize = 0;
        for (y -| radius..@min(y + radius + 1, height)) |row| {
            for (x -| radius..@min(x + radius + 1, width)) |col| {
                count += blue(original[row * width + col]);
                samples += 1;
            }
        }
        const expected = project(false, &original, i, width, count, samples, table);
        try std.testing.expectEqual(Pixel{ expected, expected, expected, 65535 }, p);
        if (expected != original[i][3]) changed += 1;
    }
    try std.testing.expect(changed > 0);
}

test "GR III Monochrome strip borders and final partial strip match a single window pass" {
    const width = side + 4;
    const height = mono_detail.max_workers * (side + 8) + 5;
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    const serial = try std.testing.allocator.alloc(Pixel, width * height);
    defer std.testing.allocator.free(serial);
    const parallel = try std.testing.allocator.alloc(Pixel, serial.len);
    defer std.testing.allocator.free(parallel);
    inline for ([_]Mode{ .blue, .red, .whites }) |mode| {
        for (serial, 0..) |*p, i| {
            const active = (i * 7 + i / width) % 23 < 4 + i / width % 11;
            p.* = if (!active) .{ 0, 0, 0, 30000 } else switch (mode) {
                .blue => .{ 4096, 8192, 24576, 19000 },
                .red => .{ 12288, 0, 0, 51000 },
                .whites => .{ 48000, 0, 16000, 65535 },
            };
        }
        @memcpy(parallel, serial);
        var border: Border = .{};
        filterRows(mode, serial, width, table, 1, &border, 0, height);
        // Exercise the projection, not just copying an unmodified grey.
        var changed: usize = 0;
        for (serial, parallel) |result, original| changed += @intFromBool(result[0] != original[3]);
        try std.testing.expect(changed > 0);
        filter(mode, parallel, width, table, 1);
        try std.testing.expectEqualSlices(Pixel, serial, parallel);
    }
}

test "GR III flat blue stays uniform through edges and corners" {
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    const rgb: [3]f64 = .{ 0, 0.15, 0.375 };
    const colour = packBlue(rgb, scene.proPhoto(scene.luminance(rgb)));
    var pixels: [side * side]Pixel = @splat(colour);
    finish(false, &pixels, side, table);
    const center = pixels[pixels.len / 2];
    try std.testing.expect(center[0] < colour[3]);
    for (pixels) |pixel| try std.testing.expectEqual(center, pixel);
}

test "GR III plus one red support respects luminance, coverage and endpoints" {
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    const area = side * side;
    const rgb: [3]f64 = .{ 0.875, 0.375, 0.125 };
    const red = packRed(rgb, scene.proPhoto(scene.luminance(rgb)));
    var pixels: [area]Pixel = @splat(red);
    const i = area / 2;
    try std.testing.expectEqual(red[3], project(true, &pixels, i, side, area / 4, area, table));
    const full = project(true, &pixels, i, side, area / 2 + 1, area, table);
    const partial = project(true, &pixels, i, side, area / 3, area, table);
    try std.testing.expect(red[3] < partial and partial < full);
    for ([_]u16{ 0, scene.proPhoto(0.375), 65535 }) |code| {
        pixels[i] = packRed(rgb, code);
        try std.testing.expectEqual(code, project(true, &pixels, i, side, area, area, table));
    }
    for ([_][3]f64{ @splat(0.75), .{ 0.6875, 0, 0 }, .{ 0.875, 0, 0.625 } }) |neutral| {
        try std.testing.expectEqual(0, packRed(neutral, red[3])[0]);
    }
    pixels[i] = red;
    finish(true, &pixels, side, table);
    for (pixels) |pixel| try std.testing.expectEqual(Pixel{ full, full, full, 65535 }, pixel);
}

test "GR III broad whites need both scene coverage and local recoverable detail" {
    const table = try std.testing.allocator.create([65536]f64);
    defer std.testing.allocator.destroy(table);
    @import("sdr_profile.zig").decodeTable(table);
    var pixels: [40 * 40]Pixel = @splat(@splat(0));
    @memset(pixels[0..12], @splat(65535));
    try std.testing.expectEqual(0, whiteStrength(&pixels));
    @memset(pixels[12..16], @splat(65535));
    try std.testing.expectApproxEqAbs(0.5, whiteStrength(&pixels), 1e-12);
    @memset(pixels[16..21], @splat(65535));
    try std.testing.expectEqual(1, whiteStrength(&pixels));

    const sample: Pixel = .{ 48000, 0, 0, 65535 };
    const full = white(sample, 3, 8, table, 1);
    const partial = white(sample, 2, 8, table, 1);
    try std.testing.expectEqual(scene.proPhoto(1 - 1.0 / 64.0), full);
    try std.testing.expect(full < partial and partial < 65535);
    try std.testing.expectEqual(65535, white(sample, 1, 8, table, 1));
    for ([_]Pixel{ .{ 0, 0, 0, 55000 }, .{ 65535, 0, 0, 60000 }, .{ 0, 0, 65535, 65535 } }) |p| {
        try std.testing.expectEqual(p[3], white(p, 8, 8, table, 1));
    }
    @memset(&pixels, sample);
    finishWhites(&pixels, 40, table, 1);
    for (pixels) |p| try std.testing.expectEqual(Pixel{ full, full, full, 65535 }, p);

    // Enter local support at the same luminance where the recovery
    // starts. A later threshold can reverse a flat, rising ramp.
    var previous: u16 = 0;
    for (55850..56010) |code| {
        @memset(&pixels, .{ 55000, 0, 16000, @intCast(code) });
        finishWhites(&pixels, 40, table, 1);
        try std.testing.expect(pixels[0][0] >= previous);
        previous = pixels[0][0];
    }
}
