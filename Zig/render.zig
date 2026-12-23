// Render decisions for Imaging.render in Sources/Grain/Imaging.swift.
// Swift executes them with Core Image. Extents may be infinite or empty, so
// everything stays in f64 and is never converted to an integer.
const std = @import("std");

pub const Rect = extern struct {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
};

pub const Settings = extern struct {
    turns: i64,
    exposure: f64,
    contrast: f64,
    saturation: f64,
    warmth: f64,
    tint: f64,
    vibrance: f64,
    has_tint: u32,
    has_vibrance: u32,
    has_finishing: u32,
    geometry_only: u32,
};

pub const Steps = extern struct {
    quarter_turns: u32,
    apply_exposure: u32,
    apply_temperature: u32,
    apply_vibrance: u32,
    apply_controls: u32,
    apply_finishing: u32,
    exposure: f64,
    neutral_temperature: f64,
    neutral_tint: f64,
    target_temperature: f64,
    target_tint: f64,
    vibrance: f64,
    contrast: f64,
    saturation: f64,
};

pub const Fit = extern struct {
    translate_x: f64,
    translate_y: f64,
    scale: f64,
    resize: u32,
    reserved: u32,
};

const daylight = 6500.0;

// Swift's generic min and max, including their NaN behaviour, unlike @min and @max.
fn least(a: f64, b: f64) f64 {
    return if (b < a) b else a;
}

fn greatest(a: f64, b: f64) f64 {
    return if (b >= a) b else a;
}

pub export fn sg_render_plan(settings: ?*const Settings, result: ?*Steps) i32 {
    const s = settings orelse return 1;
    const out = result orelse return 1;
    if (s.has_tint > 1 or s.has_vibrance > 1 or s.has_finishing > 1 or s.geometry_only > 1) return 1;
    const quarter = @rem(s.turns, 4);
    if (quarter < 0) return 1;
    const tint: f64 = if (s.has_tint == 1) s.tint else 0;
    const vibrance: f64 = if (s.has_vibrance == 1) s.vibrance else 0;
    out.* = .{
        .quarter_turns = @intCast(quarter),
        .apply_exposure = @intFromBool(s.exposure != 0),
        .apply_temperature = @intFromBool(s.warmth != 0 or tint != 0),
        .apply_vibrance = @intFromBool(vibrance != 0),
        .apply_controls = @intFromBool(s.saturation != 1 or s.contrast != 1),
        .apply_finishing = @intFromBool(s.geometry_only == 0 and s.has_finishing == 1),
        .exposure = s.exposure,
        .neutral_temperature = daylight + s.warmth,
        .neutral_tint = tint,
        .target_temperature = daylight,
        .target_tint = 0,
        .vibrance = vibrance,
        .contrast = s.contrast,
        .saturation = s.saturation,
    };
    return 0;
}

pub export fn sg_render_crop(extent: ?*const Rect, ratio: f64, center_x: f64, center_y: f64, result: ?*Rect) i32 {
    const rect = extent orelse return 1;
    const out = result orelse return 1;
    if (!(ratio > 0)) return 1;
    const w = @floor(least(rect.width, rect.height * ratio));
    const h = @floor(least(rect.height, rect.width / ratio));
    out.* = .{
        .x = rect.x + @round((rect.width - w) * center_x),
        .y = rect.y + @round((rect.height - h) * (1 - center_y)),
        .width = w,
        .height = h,
    };
    return 0;
}

pub export fn sg_render_fit_edge(extent: ?*const Rect, edge: i64, result: ?*Fit) i32 {
    const rect = extent orelse return 1;
    const out = result orelse return 1;
    const longest = greatest(rect.width, rect.height);
    const limit: f64 = @floatFromInt(edge);
    const resize = edge > 0 and longest > limit;
    out.* = .{
        .translate_x = -rect.x,
        .translate_y = -rect.y,
        .scale = if (resize) limit / longest else 1,
        .resize = @intFromBool(resize),
        .reserved = 0,
    };
    return 0;
}

pub export fn sg_render_output(width: f64, height: f64, result: ?*Rect) i32 {
    const out = result orelse return 1;
    out.* = .{ .x = 0, .y = 0, .width = @round(width), .height = @round(height) };
    return 0;
}

const testing = std.testing;

const neutral = Settings{
    .turns = 0,
    .exposure = 0,
    .contrast = 1,
    .saturation = 1,
    .warmth = 0,
    .tint = 0,
    .vibrance = 0,
    .has_tint = 0,
    .has_vibrance = 0,
    .has_finishing = 0,
    .geometry_only = 0,
};

fn planned(settings: Settings) !Steps {
    var steps: Steps = undefined;
    try testing.expectEqual(@as(i32, 0), sg_render_plan(&settings, &steps));
    return steps;
}

fn expectApplied(steps: Steps, expected: [5]u32) !void {
    const actual = [5]u32{
        steps.apply_exposure, steps.apply_temperature, steps.apply_vibrance,
        steps.apply_controls, steps.apply_finishing,
    };
    try testing.expectEqualSlices(u32, &expected, &actual);
}

test "turns wrap to four orientations and reject negative remainders" {
    var settings = neutral;
    for ([_]i64{ 0, 1, 2, 3, 4, 7, -4 }, [_]u32{ 0, 1, 2, 3, 0, 3, 0 }) |turns, expected| {
        settings.turns = turns;
        try testing.expectEqual(expected, (try planned(settings)).quarter_turns);
    }
    settings.turns = -1;
    var steps: Steps = undefined;
    try testing.expectEqual(@as(i32, 1), sg_render_plan(&settings, &steps));
}

test "neutral and present but zero settings apply nothing" {
    try expectApplied(try planned(neutral), .{ 0, 0, 0, 0, 0 });
    var settings = neutral;
    settings.has_tint = 1;
    settings.has_vibrance = 1;
    try expectApplied(try planned(settings), .{ 0, 0, 0, 0, 0 });
    // Values without their flag are absent, whatever they hold.
    settings = neutral;
    settings.tint = 5;
    settings.vibrance = 5;
    const steps = try planned(settings);
    try expectApplied(steps, .{ 0, 0, 0, 0, 0 });
    try testing.expectEqual(@as(f64, 0), steps.neutral_tint);
}

test "each adjustment applies alone with its parameters" {
    var settings = neutral;
    settings.exposure = -0.5;
    var steps = try planned(settings);
    try expectApplied(steps, .{ 1, 0, 0, 0, 0 });
    try testing.expectEqual(@as(f64, -0.5), steps.exposure);

    settings = neutral;
    settings.warmth = 250;
    steps = try planned(settings);
    try expectApplied(steps, .{ 0, 1, 0, 0, 0 });
    try testing.expectEqual(@as(f64, 6750), steps.neutral_temperature);
    try testing.expectEqual(@as(f64, 0), steps.neutral_tint);
    try testing.expectEqual(@as(f64, 6500), steps.target_temperature);
    try testing.expectEqual(@as(f64, 0), steps.target_tint);

    settings = neutral;
    settings.has_tint = 1;
    settings.tint = -12;
    steps = try planned(settings);
    try expectApplied(steps, .{ 0, 1, 0, 0, 0 });
    try testing.expectEqual(@as(f64, 6500), steps.neutral_temperature);
    try testing.expectEqual(@as(f64, -12), steps.neutral_tint);

    settings = neutral;
    settings.has_vibrance = 1;
    settings.vibrance = 0.3;
    steps = try planned(settings);
    try expectApplied(steps, .{ 0, 0, 1, 0, 0 });
    try testing.expectEqual(@as(f64, 0.3), steps.vibrance);

    settings = neutral;
    settings.contrast = 1.2;
    steps = try planned(settings);
    try expectApplied(steps, .{ 0, 0, 0, 1, 0 });
    try testing.expectEqual(@as(f64, 1.2), steps.contrast);
    try testing.expectEqual(@as(f64, 1), steps.saturation);

    settings = neutral;
    settings.saturation = 0;
    steps = try planned(settings);
    try expectApplied(steps, .{ 0, 0, 0, 1, 0 });
    try testing.expectEqual(@as(f64, 1), steps.contrast);
    try testing.expectEqual(@as(f64, 0), steps.saturation);
}

test "geometry-only skips finishing and keeps other adjustments" {
    var settings = neutral;
    settings.has_finishing = 1;
    settings.exposure = 1;
    try expectApplied(try planned(settings), .{ 1, 0, 0, 0, 1 });
    settings.geometry_only = 1;
    try expectApplied(try planned(settings), .{ 1, 0, 0, 0, 0 });
}

test "crop honours origin, centre and downward vertical axis" {
    const extent = Rect{ .x = 10, .y = -20, .width = 300, .height = 200 };
    var crop: Rect = undefined;
    try testing.expectEqual(@as(i32, 0), sg_render_crop(&extent, 1, 0.5, 0.5, &crop));
    try testing.expectEqual(Rect{ .x = 60, .y = -20, .width = 200, .height = 200 }, crop);
    try testing.expectEqual(@as(i32, 0), sg_render_crop(&extent, 1, 1, 0.5, &crop));
    try testing.expectEqual(Rect{ .x = 110, .y = -20, .width = 200, .height = 200 }, crop);
    // 2:1 leaves 50 spare rows. A centre near the top maps to a high Core Image y.
    try testing.expectEqual(@as(i32, 0), sg_render_crop(&extent, 2, 0.5, 0, &crop));
    try testing.expectEqual(Rect{ .x = 10, .y = 30, .width = 300, .height = 150 }, crop);
    try testing.expectEqual(@as(i32, 0), sg_render_crop(&extent, 2, 0.5, 0.25, &crop));
    try testing.expectEqual(@as(f64, 18), crop.y); // 37.5 rounds to 38
    try testing.expectEqual(@as(i32, 1), sg_render_crop(&extent, 0, 0.5, 0.5, &crop));
}

test "crop floors its size and rounds its offset" {
    const extent = Rect{ .x = 0, .y = 0, .width = 101, .height = 50 };
    var crop: Rect = undefined;
    try testing.expectEqual(@as(i32, 0), sg_render_crop(&extent, 1.25, 0.5, 0.5, &crop));
    // Width 62.5 floors to 62, and the 19.5 offset rounds away from zero.
    try testing.expectEqual(Rect{ .x = 20, .y = 0, .width = 62, .height = 50 }, crop);
}

test "fit normalises origin and only shrinks" {
    const extent = Rect{ .x = 5, .y = -7, .width = 300, .height = 400 };
    var fit: Fit = undefined;
    for ([_]i64{ 0, -1, 400, 800 }) |edge| {
        try testing.expectEqual(@as(i32, 0), sg_render_fit_edge(&extent, edge, &fit));
        try testing.expectEqual(Fit{ .translate_x = -5, .translate_y = 7, .scale = 1, .resize = 0, .reserved = 0 }, fit);
    }
    try testing.expectEqual(@as(i32, 0), sg_render_fit_edge(&extent, 100, &fit));
    try testing.expectEqual(Fit{ .translate_x = -5, .translate_y = 7, .scale = 0.25, .resize = 1, .reserved = 0 }, fit);
}

test "output rounds half up and accepts infinite extents" {
    var size: Rect = undefined;
    try testing.expectEqual(@as(i32, 0), sg_render_output(99.5, 66.49, &size));
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 100, .height = 66 }, size);
    try testing.expectEqual(@as(i32, 0), sg_render_output(std.math.inf(f64), 0, &size));
    try testing.expect(std.math.isInf(size.width));
}
