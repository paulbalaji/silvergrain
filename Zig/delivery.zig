const std = @import("std");

pub export fn sg_delivery_sequence(start: i64, index: usize, padded: bool, output: ?[*]u8, capacity: usize) usize {
    const out = output orelse return 0;
    if (start < 1) return 0;
    const first: u64 = @intCast(start);
    if (index > std.math.maxInt(i64) - first) return 0;
    const value = first + @as(u64, index);

    // Stage the longest possible sequence so a short buffer stays untouched.
    var bytes: [19]u8 = undefined;
    const digits = if (padded)
        std.fmt.bufPrint(&bytes, "{d:0>4}", .{value}) catch return 0
    else
        std.fmt.bufPrint(&bytes, "{d}", .{value}) catch return 0;
    if (digits.len > capacity) return 0;
    @memcpy(out[0..digits.len], digits);
    return digits.len;
}

// The matched renderer has fixed optics. Use it only if no edit would be
// lost and the result agrees with an adjustable lens switch.
pub export fn sg_delivery_match(edited: bool, adjustable: bool, lens: bool, corrects: bool) bool {
    return !edited and (!adjustable or lens == corrects);
}

pub export fn sg_delivery_bytes(kilobytes: i64) i64 {
    if (kilobytes < 1 or kilobytes > std.math.maxInt(i64) / 1000) return 0;
    return kilobytes * 1000;
}

pub const JpegSearch = extern struct {
    low: u8,
    high: u8,
    current: u8,
};

fn quality(percent: u8) f64 {
    return @as(f64, @floatFromInt(percent)) / 100;
}

pub export fn sg_jpeg_begin(search: ?*JpegSearch, ceiling: f64) f64 {
    const s = search orelse return 0;
    if (!(ceiling >= 0.10 and ceiling <= 1)) return 0;
    // Compare on the encoder's grid. ceil(0.55 * 100) can be 56, causing
    // a redundant probe at the same quality after the first miss.
    const nearest: u8 = @intFromFloat(@round(ceiling * 100));
    const high = if (quality(nearest) < ceiling) nearest + 1 else nearest;
    s.* = .{ .low = 10, .high = high, .current = high };
    return ceiling;
}

pub export fn sg_jpeg_next(search: ?*JpegSearch, fits: bool) f64 {
    const s = search orelse return 0;
    if (s.low < 10 or s.high > 100 or s.current < s.low or s.current > s.high) return 0;
    if (fits) s.low = s.current + 1 else s.high = s.current - 1;
    if (s.low > s.high) return 0;
    s.current = (s.low + s.high) / 2;
    return quality(s.current);
}

test "sequences start at the requested number and padding never truncates" {
    var out: [20]u8 = @splat('!');
    try std.testing.expectEqual(4, sg_delivery_sequence(1, 0, true, &out, 4));
    try std.testing.expectEqualStrings("0001!", out[0..5]);
    try std.testing.expectEqual(2, sg_delivery_sequence(9, 1, false, &out, 2));
    try std.testing.expectEqualStrings("10", out[0..2]);
    try std.testing.expectEqual(5, sg_delivery_sequence(9999, 1, true, &out, out.len));
    try std.testing.expectEqualStrings("10000", out[0..5]);
    try std.testing.expectEqual(19, sg_delivery_sequence(std.math.maxInt(i64) - 1, 1, true, &out, 19));
    try std.testing.expectEqualStrings("9223372036854775807!", &out);
}

test "invalid, overflowing and undersized sequences write nothing" {
    const expected: [19]u8 = @splat('!');
    var out = expected;
    try std.testing.expectEqual(0, sg_delivery_sequence(1, 0, false, null, 19));
    try std.testing.expectEqual(0, sg_delivery_sequence(0, 1, false, &out, 19));
    try std.testing.expectEqual(0, sg_delivery_sequence(-1, 2, true, &out, 19));
    try std.testing.expectEqual(0, sg_delivery_sequence(std.math.maxInt(i64), 1, false, &out, 19));
    try std.testing.expectEqual(0, sg_delivery_sequence(1, std.math.maxInt(usize), false, &out, 19));
    try std.testing.expectEqual(0, sg_delivery_sequence(1, 0, true, &out, 3));
    try std.testing.expectEqual(0, sg_delivery_sequence(1, 0, false, &out, 0));
    try std.testing.expectEqualStrings(&expected, &out);
}

test "decimal JPEG budgets reject zero, negative values and overflow" {
    const largest = std.math.maxInt(i64) / 1000;
    try std.testing.expectEqual(1000, sg_delivery_bytes(1));
    try std.testing.expectEqual(largest * 1000, sg_delivery_bytes(largest));
    for ([_]i64{ std.math.minInt(i64), -1, 0, largest + 1, std.math.maxInt(i64) }) |kb| {
        try std.testing.expectEqual(0, sg_delivery_bytes(kb));
    }
}

test "JPEG quality probes stay bounded and find the best fit for monotone sizes" {
    for (100..1001) |tenths| {
        const ceiling = @as(f64, @floatFromInt(tenths)) / 1000;
        for (9..101) |cutoff| {
            const limit = quality(@intCast(cutoff));
            var search: JpegSearch = undefined;
            var probe = sg_jpeg_begin(&search, ceiling);
            try std.testing.expectEqual(ceiling, probe);
            var count: usize = 0;
            var best: f64 = 0;
            var missed: f64 = 2;
            while (probe != 0) {
                count += 1;
                try std.testing.expect(count <= 8 and probe >= 0.10 and probe > best and probe < missed);
                if (probe <= limit) best = probe else missed = probe;
                probe = sg_jpeg_next(&search, probe <= limit);
            }
            if (ceiling <= limit) try std.testing.expectEqual(1, count);
            try std.testing.expectEqual(if (cutoff < 10) 0 else @min(ceiling, limit), best);
            try std.testing.expectEqual(0, sg_jpeg_next(&search, false));
        }
    }
}

test "JPEG search ignores invalid ceilings and uninitialised calls" {
    var search = std.mem.zeroes(JpegSearch);
    for ([_]f64{ 0, 0.099, 1.001, std.math.inf(f64), std.math.nan(f64) }) |ceiling| {
        try std.testing.expectEqual(0, sg_jpeg_begin(&search, ceiling));
    }
    try std.testing.expectEqual(0, sg_jpeg_begin(null, 0.92));
    try std.testing.expectEqual(0, sg_jpeg_next(null, true));
    try std.testing.expectEqual(0, sg_jpeg_next(&search, false));
}

test "Lightroom matching keeps edits and the lens switch" {
    for ([_]bool{ false, true }) |lens| {
        for ([_]bool{ false, true }) |corrects| {
            try std.testing.expectEqual(lens == corrects, sg_delivery_match(false, true, lens, corrects));
            try std.testing.expect(sg_delivery_match(false, false, lens, corrects));
            try std.testing.expect(!sg_delivery_match(true, false, lens, corrects));
            try std.testing.expect(!sg_delivery_match(true, true, lens, corrects));
        }
    }
}
