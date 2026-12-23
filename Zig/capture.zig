const std = @import("std");

// EXIF time has no implicit zone. Interpret it as a camera wall clock with
// 86400 seconds per day, independent of host time zone and DST.
const day_seconds = 86400;
const Timestamp = [19]u8;
const Action = enum(i32) { skip = 0, restore = 1, shift = 2 };
const Result = extern struct {
    action: Action = .skip,
    timestamp: Timestamp = @splat(0),
};

fn number(bytes: []const u8) ?u32 {
    var value: u32 = 0;
    for (bytes) |c| {
        if (!std.ascii.isDigit(c)) return null;
        value = value * 10 + (c - '0');
    }
    return value;
}

// Match the Gregorian calendar used by the previous Foundation formatter.
// The Julian calendar runs through 1582-10-04, followed by 1582-10-15.
fn yearStart(year: u32) u32 {
    const prior = year - 1;
    const julian = 365 * prior + prior / 4;
    if (year <= 1582) return julian;
    const skipped_leaps = (prior / 100 - prior / 400) - (1582 / 100 - 1582 / 400);
    return julian - 10 - skipped_leaps;
}

fn monthDays(year: u32, month: u32) u32 {
    const leap = year % 4 == 0 and (year <= 1582 or year % 100 != 0 or year % 400 == 0);
    return switch (month) {
        2 => if (leap) 29 else 28,
        4, 6, 9, 11 => 30,
        10 => if (year == 1582) 21 else 31,
        else => 31,
    };
}

fn parse(text: []const u8) ?i64 {
    if (text.len != 19 or text[4] != ':' or text[7] != ':' or text[10] != ' ' or text[13] != ':' or text[16] != ':') return null;
    const year = number(text[0..4]) orelse return null;
    const month = number(text[5..7]) orelse return null;
    var day = number(text[8..10]) orelse return null;
    const hour = number(text[11..13]) orelse return null;
    const minute = number(text[14..16]) orelse return null;
    const second = number(text[17..19]) orelse return null;
    if (year == 0 or month < 1 or month > 12 or hour >= 24 or minute >= 60 or second >= 60) return null;
    if (year == 1582 and month == 10 and day >= 5) {
        if (day < 15) return null;
        day -= 10;
    }
    if (day < 1 or day > monthDays(year, month)) return null;
    var days: i64 = yearStart(year) + day - 1;
    for (1..month) |m| days += monthDays(year, @intCast(m));
    return days * day_seconds + hour * 3600 + minute * 60 + second;
}

fn format(seconds: i64) ?Timestamp {
    if (seconds < 0 or seconds >= @as(i64, yearStart(10000)) * day_seconds) return null;
    const days: u32 = @intCast(@divTrunc(seconds, day_seconds));
    const clock: u32 = @intCast(@rem(seconds, day_seconds));
    var year: u32 = 1;
    var upper: u32 = 10000;
    while (year + 1 < upper) {
        const middle = (year + upper) / 2;
        if (yearStart(middle) <= days) year = middle else upper = middle;
    }
    var month: u32 = 1;
    var day = days - yearStart(year) + 1;
    while (day > monthDays(year, month)) : (month += 1) day -= monthDays(year, month);
    if (year == 1582 and month == 10 and day >= 5) day += 10;
    var bytes: Timestamp = undefined;
    _ = std.fmt.bufPrint(&bytes, "{d:0>4}:{d:0>2}:{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}", .{
        year, month, day, clock / 3600, clock / 60 % 60, clock % 60,
    }) catch return null;
    return bytes;
}

pub export fn sg_capture_align(reference: ?[*]const u8, reference_len: usize, target: ?[*]const u8, target_len: usize, seconds: ?*i64) bool {
    const out = seconds orelse return false;
    if (reference_len != 19 or target_len != 19) return false;
    const start = parse((reference orelse return false)[0..19]) orelse return false;
    const end = parse((target orelse return false)[0..19]) orelse return false;
    out.* = end - start;
    return true;
}

pub export fn sg_capture_adjust(original: ?[*]const u8, original_len: usize, displayed: ?[*]const u8, displayed_len: usize, reset: bool, seconds: i64) Result {
    const source = if (original_len == 0) "" else (original orelse return .{})[0..original_len];
    const current = if (displayed_len == 0) "" else (displayed orelse return .{})[0..displayed_len];
    if (reset) {
        return if (std.mem.eql(u8, source, current)) .{} else .{ .action = .restore };
    }
    if (seconds == 0) return .{};
    const start = parse(current) orelse return .{};
    const shifted = format(std.math.add(i64, start, seconds) catch return .{}) orelse return .{};
    if (std.mem.eql(u8, source, &shifted)) return .{ .action = .restore };
    return .{ .action = .shift, .timestamp = shifted };
}

test "camera clock round trips across every year and leap century" {
    for (1..10000) |y| {
        const year: u32 = @intCast(y);
        var day = yearStart(year);
        for (1..13) |m| {
            day += monthDays(year, @intCast(m));
            const t = @as(i64, day) * day_seconds - 1;
            const text = format(t).?;
            try std.testing.expectEqual(t, parse(&text).?);
        }
        try std.testing.expectEqual(yearStart(year + 1), day);
    }
    try std.testing.expect(parse("1900:02:29 11:22:33") == null);
    try std.testing.expect(parse("2000:02:29 11:22:33") != null);
    try std.testing.expect(parse("1582:10:05 00:00:00") == null);
    try std.testing.expectEqual(@as(i64, 1), parse("1582:10:15 00:00:00").? - parse("1582:10:04 23:59:59").?);
}

test "invalid spans and impossible camera clocks are never normalised" {
    const valid = "2024:03:01 00:00:00";
    var difference: i64 = 17;
    try std.testing.expect(!sg_capture_align(null, 19, valid, 19, &difference));
    try std.testing.expect(!sg_capture_align(valid, 19, valid, 19, null));
    try std.testing.expectEqual(Action.skip, sg_capture_adjust(valid, 19, null, 19, false, 1).action);
    try std.testing.expectEqual(Action.skip, sg_capture_adjust(null, 0, null, 0, true, 0).action);
    for ([_][]const u8{
        "",                    "0000:01:01 00:00:00", "2024:00:01 00:00:00", "2024:13:01 00:00:00",
        "2024:01:00 00:00:00", "2024:04:31 00:00:00", "2024:05:01 24:00:00", "2024:05:01 00:60:00",
        "2024:05:01 00:00:60", "2024-05-01 07:00:00", "2024:05:01 00:00:0x", "2024:05:01 00:00:00Z",
    }) |bad| {
        try std.testing.expect(!sg_capture_align(valid, 19, bad.ptr, bad.len, &difference));
        try std.testing.expectEqual(Action.skip, sg_capture_adjust(valid, 19, bad.ptr, bad.len, false, 1).action);
    }
    try std.testing.expectEqual(@as(i64, 17), difference);
}

test "offsets never overflow or leave the four-digit EXIF year range" {
    const min = "0001:01:01 00:00:00";
    const max = "9999:12:31 23:59:59";
    try std.testing.expectEqual(Action.skip, sg_capture_adjust(min, 19, min, 19, false, -1).action);
    try std.testing.expectEqual(Action.skip, sg_capture_adjust(max, 19, max, 19, false, 1).action);
    try std.testing.expectEqual(Action.skip, sg_capture_adjust(max, 19, max, 19, false, std.math.maxInt(i64)).action);
    try std.testing.expectEqual(Action.skip, sg_capture_adjust(min, 19, min, 19, false, std.math.minInt(i64)).action);
}

test "aligned shifts preserve elapsed seconds and reset to the original" {
    const a = "2024:03:01 00:00:00";
    const b = "2024:02:29 23:59:59";
    var diff: i64 = 0;
    try std.testing.expect(sg_capture_align(a, 19, b, 19, &diff));
    try std.testing.expectEqual(@as(i64, -1), diff);
    const edit = sg_capture_adjust(a, 19, a, 19, false, diff);
    try std.testing.expectEqual(Action.shift, edit.action);
    try std.testing.expectEqualStrings(b, &edit.timestamp);
    try std.testing.expectEqual(Action.restore, sg_capture_adjust(a, 19, b, 19, false, 1).action);
    try std.testing.expectEqual(Action.restore, sg_capture_adjust(a, 19, b, 19, true, 0).action);
    try std.testing.expectEqual(Action.skip, sg_capture_adjust(a, 19, a, 19, true, 0).action);
    try std.testing.expectEqual(Action.skip, sg_capture_adjust(a, 19, b, 19, false, 0).action);
}
