//! Offline experiment on D50 Lab strips for untouched import comparisons.
const std = @import("std");
const Pixel = [3]f64;
const Vec = @Vector(3, f64);
const Pair = @Vector(2, f64);

fn average(left: Vec, centre: Vec, right: Vec) Vec {
    return (left + right + centre * @as(Vec, @splat(2))) * @as(Vec, @splat(0.25));
}

// Separable triangular filter. Apply [1,2,1]/4 at strides 1, 2, 4 in
// that order on each axis. Pad the original samples once, not each pass.
fn blurRow(comptime radius: usize, rows: [2 * radius + 1][]const Pixel, work: []Pixel, comptime lab: bool) []Pixel {
    const width = rows[0].len;
    const pad = (work.len - width) / 2;
    for (work[pad..][0..width], 0..) |*dst, x| {
        var col: [rows.len]Vec = undefined;
        inline for (rows, 0..) |row, j| {
            col[j] = row[x];
            if (lab) col[j][0] += 16;
        }
        comptime var remaining = rows.len;
        inline for (.{ 1, 2, 4 }) |step| {
            if (step <= radius) {
                remaining -= 2 * step;
                inline for (0..remaining) |j|
                    col[j] = average(col[j], col[j + step], col[j + 2 * step]);
            }
        }
        dst.* = col[0];
    }
    @memset(work[0..pad], work[pad]);
    @memset(work[pad + width ..], work[pad + width - 1]);
    var line = work;
    inline for (.{ 1, 2, 4 }) |step| {
        if (step <= radius) {
            line = line[0 .. line.len - 2 * step];
            for (line, 0..) |*dst, x|
                dst.* = average(work[x], work[x + step], work[x + 2 * step]);
        }
    }
    return line;
}

// Index y in the image with seven virtual rows on either end. This
// allows the centre itself to fall outside the input for fine moments.
fn sourceRows(comptime radius: usize, input: []const Pixel, width: usize, padded_y: usize) [2 * radius + 1][]const Pixel {
    var rows: [2 * radius + 1][]const Pixel = undefined;
    for (&rows, 0..) |*row, j| {
        const y = @min((padded_y + j) -| (7 + radius), input.len / width - 1);
        row.* = input[y * width ..][0..width];
    }
    return rows;
}

// Normalise the blurred a*, b* pair by its blurred L* + 16. This
// preserves proportional colour across edges in lightness.
fn chroma(sample: Pixel, lightness: f64) Pair {
    const scale = (lightness + 16) / sample[0];
    return .{ sample[1] * scale, sample[2] * scale };
}

/// Input is the output strip plus seven rows above and below, shortened
/// only at frame edges. top counts the supplied rows above the first output.
/// Output is separate. At a frame edge repeat the nearest original pixel.
pub fn filter(allocator: std.mem.Allocator, input: []const Pixel, output: []Pixel, width: usize, top: usize) !void {
    if (width == 0 or input.len == 0 or input.len % width != 0 or output.len % width != 0)
        return error.InvalidDimensions;
    const height = input.len / width;
    const count = output.len / width;
    if (top > height or count > height - top) return error.InvalidDimensions;
    if (count == 0) return;
    // Seven rolling rows of fine-scale moments and three work rows.
    const stride = width + 14;
    const scratch = try allocator.alloc(Pixel, 10 * stride);
    defer allocator.free(scratch);
    var moments: [7][]const Pixel = undefined;
    for (0..count + 6) |r| {
        const rows = sourceRows(1, input, width, top + r + 4);
        // The variance window extends three pixels beyond the output,
        // so compute fine-scale chroma there too, even outside the frame.
        const line = blurRow(1, rows, scratch[(r % 7) * stride ..][0 .. width + 8], true);
        for (line, 0..) |*v, x| {
            const l = rows[1][@min(x -| 3, width - 1)][0];
            const c = chroma(v.*, l);
            v.* = .{ c[0], c[1], @reduce(.Add, c * c) };
        }
        if (r < 6) continue;
        const y = r - 6;
        for (&moments, 0..) |*row, j|
            row.* = scratch[((y + j) % 7) * stride ..][0 .. width + 6];
        const mean = blurRow(3, moments, scratch[7 * stride ..][0 .. width + 6], false);
        const medium = blurRow(3, sourceRows(3, input, width, top + y + 7), scratch[8 * stride ..][0 .. width + 6], true);
        const coarse = blurRow(7, sourceRows(7, input, width, top + y + 7), scratch[9 * stride ..], true);
        for (output[y * width ..][0..width], 0..) |*dst, x| {
            const l = input[(top + y) * width + x][0];
            const m = mean[x];
            const variance = @max(0, m[2] - (m[0] * m[0] + m[1] * m[1]));
            const fine: Pair = moments[3][x + 3][0..2].*;
            const mid = chroma(medium[x], l);
            const wide = chroma(coarse[x], l);
            // In high-variance areas retain more fine-scale colour.
            const c = fine + (mid - fine) / @as(Pair, @splat(1 + variance / 9)) +
                (wide - mid) / @as(Pair, @splat(1 + variance / 2.25));
            dst.* = .{ l, c[0], c[1] };
        }
    }
}

export fn sg_import_chroma(input: [*]const Pixel, input_count: usize, output: [*]Pixel, output_count: usize, width: usize, top: usize) c_int {
    if (input_count > std.math.maxInt(usize) / @sizeOf(Pixel) or output_count > std.math.maxInt(usize) / @sizeOf(Pixel)) return 1;
    filter(std.heap.page_allocator, input[0..input_count], output[0..output_count], width, top) catch return 1;
    return 0;
}

const testing = std.testing;

test "triangular scales and chroma variance agree with the Lab reference at the frame edges" {
    // Independent NumPy reference using replicated padding before filtering.
    const input = [_]Pixel{
        .{ 20, 5, 0 },   .{ 80, -3, 8 },
        .{ 72, 8, 2 },   .{ 0, 0, 0 },
        .{ 42, -1, -6 }, .{ 56, 2, -4 },
    };
    const expected = [_]Pixel{
        .{ 20, 2.071198490720318, 1.021979739411178 },
        .{ 80, 0.015903040177999, 5.529623184647449 },
        .{ 72, 4.412040018380714, -0.349468061868777 },
        .{ 0, 0.299307857544650, 0.148258748505467 },
        .{ 42, 1.206343635057866, -2.948161115664734 },
        .{ 56, 1.555434562196129, -3.259207566443598 },
    };
    var out: [input.len]Pixel = undefined;
    try filter(testing.allocator, &input, &out, 2, 0);
    for (out, expected) |value, ref| {
        try testing.expectEqual(ref[0], value[0]);
        try testing.expectApproxEqAbs(ref[1], value[1], 1e-12);
        try testing.expectApproxEqAbs(ref[2], value[2], 1e-12);
    }
}

test "chroma proportional to L plus 16 is invariant even in a single column" {
    const input = [_]Pixel{ .{ 16, 8, -4 }, .{ 80, 24, -12 }, .{ 32, 12, -6 } };
    var out: [input.len]Pixel = undefined;
    try filter(testing.allocator, &input, &out, 1, 0);
    for (out, input) |value, ref| {
        for (value, ref) |v, r| try testing.expectApproxEqAbs(r, v, 1e-12);
    }
}

test "seven-row halos match full-frame filtering including a short final strip" {
    const w = 19;
    const h = 29;
    var input: [w * h]Pixel = undefined;
    for (&input, 0..) |*v, i| v.* = .{
        @floatFromInt(i % 91),
        @floatFromInt(i % 13),
        -@as(f64, @floatFromInt(i % 17)),
    };
    var full: [input.len]Pixel = undefined;
    var strips: [input.len]Pixel = undefined;
    try filter(testing.allocator, &input, &full, w, 0);
    var y: usize = 0;
    while (y < h) : (y += 9) {
        const start = y -| 7;
        const end: usize = @min(y + 9, h);
        const stop: usize = @min(h, end + 7);
        const src = input[start * w .. stop * w];
        try filter(testing.allocator, src, strips[y * w .. end * w], w, y - start);
    }
    try testing.expectEqualSlices(Pixel, &full, &strips);
}

test "reject malformed strips before writing output" {
    const input = [_]Pixel{.{ 20, 0, 0 }};
    var out = input;
    try testing.expectError(error.InvalidDimensions, filter(testing.allocator, &input, &out, 0, 0));
    try testing.expectError(error.InvalidDimensions, filter(testing.allocator, &input, &out, 2, 0));
    try testing.expectError(error.InvalidDimensions, filter(testing.allocator, &input, &out, 1, 1));
    try testing.expect(sg_import_chroma(&input, 1, &out, 1, 1, 2) != 0);
    try testing.expectEqual(input, out);
}
