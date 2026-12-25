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

pub const Bounds = extern struct {
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,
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
    monochrome: u32,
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
    if (s.has_tint > 1 or s.has_vibrance > 1 or s.has_finishing > 1 or
        s.geometry_only > 1 or s.monochrome > 1) return 1;
    const quarter = @rem(s.turns, 4);
    if (quarter < 0) return 1;
    const tint: f64 = if (s.has_tint == 1) s.tint else 0;
    // Global colour controls are dormant in Monochrome. Keep the stored
    // edits so switching back to a colour profile restores both.
    const vibrance: f64 = if (s.monochrome == 0 and s.has_vibrance == 1) s.vibrance else 0;
    const saturation: f64 = if (s.monochrome == 0) s.saturation else 1;
    out.* = .{
        .quarter_turns = @intCast(quarter),
        .apply_exposure = @intFromBool(s.exposure != 0),
        .apply_temperature = @intFromBool(s.warmth != 0 or tint != 0),
        .apply_vibrance = @intFromBool(vibrance != 0),
        .apply_controls = @intFromBool(saturation != 1 or s.contrast != 1),
        .apply_finishing = @intFromBool(s.geometry_only == 0 and s.has_finishing == 1),
        .exposure = s.exposure,
        .neutral_temperature = daylight + s.warmth,
        .neutral_tint = tint,
        .target_temperature = daylight,
        .target_tint = 0,
        .vibrance = vibrance,
        .contrast = s.contrast,
        .saturation = saturation,
    };
    return 0;
}

// Classic records opposite corners in sensor coordinates. Straighten
// the diagonal in pixels before mapping to the already oriented decoder.
pub export fn sg_render_framing(sensor: ?*const Bounds, degrees: f64, width: i64, height: i64, orientation: i64, result: ?*Bounds) i32 {
    const r = sensor orelse return 1;
    const out = result orelse return 1;
    if (width <= 0 or height <= 0) return 1;
    if (!(degrees >= -45 and degrees <= 45 and
        r.left >= 0 and r.left < r.right and r.right <= 1 and
        r.top >= 0 and r.top < r.bottom and r.bottom <= 1)) return 1;
    const w: f64 = @floatFromInt(width);
    const h: f64 = @floatFromInt(height);
    const cx = (r.left + r.right) / 2;
    const cy = (r.top + r.bottom) / 2;
    const dx = (r.right - r.left) * w;
    const dy = (r.bottom - r.top) * h;
    const radians = degrees * std.math.pi / 180;
    const c = @cos(radians);
    const s = @sin(radians);
    const x = (dx * c + dy * s) / 2;
    const y = (dy * c - dx * s) / 2;
    // Allow half a pixel for rounded catalogue coordinates at the sensor edge.
    if (x < 0.5 or y < 0.5 or x * c + y * @abs(s) > @min(cx, 1 - cx) * w + 0.5 or
        y * c + x * @abs(s) > @min(cy, 1 - cy) * h + 0.5) return 1;
    const left = @max(0, cx - x / w);
    const right = @min(1, cx + x / w);
    const top = @max(0, cy - y / h);
    const bottom = @min(1, cy + y / h);
    // The decoder already rotated the image. Rotate the bounds about its
    // centre after straightening in sensor pixels. Rotations preserve angle.
    out.* = switch (orientation) {
        1 => .{ .left = left, .top = top, .right = right, .bottom = bottom },
        3 => .{ .left = 1 - right, .top = 1 - bottom, .right = 1 - left, .bottom = 1 - top },
        6 => .{ .left = 1 - bottom, .top = left, .right = 1 - top, .bottom = right },
        8 => .{ .left = top, .top = 1 - right, .right = bottom, .bottom = 1 - left },
        else => return 1,
    };
    return 0;
}

// Complementing normalised coordinates can move an exact half pixel
// just below the tie. Use the same half-up rule on both sensor axes.
fn frameRound(value: f64) f64 {
    return @round(value + 1e-9);
}

// An unstraightened Classic crop snaps the sensor origin and the two
// lengths independently, then rotates that integer region for display.
// Work from the far edge for axes reversed by EXIF rotation.
pub export fn sg_render_framed_region(box: Bounds, width: f64, height: f64, orientation: i64) Rect {
    const w = @min(width, @max(1, frameRound((box.right - box.left) * width)));
    const h = @min(height, @max(1, frameRound((box.bottom - box.top) * height)));
    const x = if (orientation == 3 or orientation == 6)
        width - w - frameRound((1 - box.right) * width)
    else
        frameRound(box.left * width);
    const y = if (orientation == 3 or orientation == 8)
        height - h - frameRound((1 - box.bottom) * height)
    else
        frameRound(box.top * height);
    return .{
        .x = std.math.clamp(x, 0, width - w),
        .y = std.math.clamp(y, 0, height - h),
        .width = w,
        .height = h,
    };
}

// Classic rounds the long edge of a straightened frame first. Preserve
// the aspect ratio when deriving the other edge, even for portrait crops.
pub export fn sg_render_framed_size(width: f64, height: f64) Rect {
    const longest = @max(width, height);
    const scale = if (longest > 0) frameRound(longest) / longest else 1;
    return .{
        .x = 0,
        .y = 0,
        .width = @max(1, frameRound(width * scale)),
        .height = @max(1, frameRound(height * scale)),
    };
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

pub export fn sg_crop_position(start: f64, delta: f64, travel: f64) f64 {
    if (!std.math.isFinite(start)) return 0.5;
    // A rounded preview can leave a sliver on a dimension that already fits.
    if (!std.math.isFinite(delta) or !std.math.isFinite(travel) or travel < 1) return start;
    return std.math.clamp(start + delta / travel, 0, 1);
}

// A 3:2 sensor scaled to 2048 pixels spans 1365 1/3 rows. The last
// sample centre lies outside the image, even if the decoder returns alpha 1.
pub export fn sg_raw_preview_padding(width: f64, height: f64) bool {
    return width > 2048 and std.math.isFinite(width) and width * 2 == height * 3;
}

pub export fn sg_raw_preview_interior(rect: *Rect, orientation: u32) bool {
    switch (orientation) {
        1...4 => {
            if (rect.width != 2048 or rect.height != 1366) return false;
            rect.height -= 1;
            if (orientation == 3 or orientation == 4) rect.y += 1;
        },
        5...8 => {
            if (rect.height != 2048 or rect.width != 1366) return false;
            rect.width -= 1;
            if (orientation == 5 or orientation == 8) rect.x += 1;
        },
        else => return false,
    }
    return true;
}

// Grain is applied before the final resize. A proxy scales the one-pixel
// minimum by the decode ratio, even when a tight crop changes the long axis.
fn grainScale(native_edge: f64, decoded_edge: f64, crop_edge: f64) f64 {
    const minimum = if (decoded_edge > 0 and decoded_edge < native_edge and std.math.isFinite(native_edge))
        decoded_edge / native_edge
    else
        1;
    return greatest(minimum, crop_edge / 2048);
}

pub const Grain = extern struct {
    smooth: f64,
    rough: f64,
    gain: f64,
};

pub export fn sg_render_grain(native_edge: f64, decoded_edge: f64, crop_edge: f64, size: f64, mix: f64) Grain {
    const scale = grainScale(native_edge, decoded_edge, crop_edge);
    const smooth = (0.75 + size * 0.035) * scale;
    const rough = smooth * 1.73;
    // A reduced preview skips averaging many noise samples into one pixel.
    // Approximate the lost attenuation for subpixel grain in each layer.
    const gain = if (scale < 1 and smooth < 1) (1 - mix) * smooth + mix * least(1, rough) else 1;
    return .{ .smooth = smooth, .rough = rough, .gain = gain };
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
    .monochrome = 0,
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

test "monochrome skips global colour controls while retaining contrast" {
    var settings = neutral;
    settings.has_vibrance = 1;
    settings.vibrance = -1;
    settings.saturation = 2;
    settings.monochrome = 1;
    try expectApplied(try planned(settings), .{ 0, 0, 0, 0, 0 });

    settings.contrast = 1.25;
    const gray = try planned(settings);
    try expectApplied(gray, .{ 0, 0, 0, 1, 0 });
    try testing.expectEqual(@as(f64, 1.25), gray.contrast);
    try testing.expectEqual(@as(f64, 1), gray.saturation);
    try testing.expectEqual(@as(f64, 0), gray.vibrance);

    settings.monochrome = 0;
    const colour = try planned(settings);
    try expectApplied(colour, .{ 0, 0, 1, 1, 0 });
    try testing.expectEqual(settings.saturation, colour.saturation);
    try testing.expectEqual(settings.vibrance, colour.vibrance);

    settings.monochrome = 2;
    var output = colour;
    try testing.expectEqual(@as(i32, 1), sg_render_plan(&settings, &output));
    try testing.expectEqualDeep(colour, output);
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

test "drag moves a preset within its spare width or height and stops at either edge" {
    const extent = Rect{ .x = 0, .y = 0, .width = 300, .height = 200 };
    var crop: Rect = undefined;
    try testing.expectEqual(@as(i32, 0), sg_render_crop(&extent, 1, 0.5, 0.5, &crop));
    const x = sg_crop_position(0.5, 25, extent.width - crop.width);
    try testing.expectEqual(@as(i32, 0), sg_render_crop(&extent, 1, x, 0.5, &crop));
    try testing.expectEqual(@as(f64, 75), crop.x);
    try testing.expectEqual(@as(f64, 0.5), sg_crop_position(0.5, 25, extent.height - crop.height));

    try testing.expectEqual(@as(i32, 0), sg_render_crop(&extent, 2, 0.5, 0.5, &crop));
    const y = sg_crop_position(0.5, 10, extent.height - crop.height);
    try testing.expectEqual(@as(i32, 0), sg_render_crop(&extent, 2, 0.5, y, &crop));
    try testing.expectEqual(@as(f64, 15), crop.y);
    try testing.expectEqual(@as(f64, 0), sg_crop_position(y, -100, 50));
    try testing.expectEqual(@as(f64, 1), sg_crop_position(y, 100, 50));
}

test "invalid drag inputs never produce nonfinite crop positions" {
    try testing.expectEqual(@as(f64, 0.25), sg_crop_position(0.25, 10, -1));
    try testing.expectEqual(@as(f64, 0.25), sg_crop_position(0.25, 10, 0.5));
    for ([_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }) |bad| {
        try testing.expectEqual(@as(f64, 0.5), sg_crop_position(bad, 10, 50));
        try testing.expectEqual(@as(f64, 0.25), sg_crop_position(0.25, bad, 50));
        try testing.expectEqual(@as(f64, 0.25), sg_crop_position(0.25, 10, bad));
    }
}

test "crop floors its size and rounds its offset" {
    const extent = Rect{ .x = 0, .y = 0, .width = 101, .height = 50 };
    var crop: Rect = undefined;
    try testing.expectEqual(@as(i32, 0), sg_render_crop(&extent, 1.25, 0.5, 0.5, &crop));
    // Width 62.5 floors to 62, and the 19.5 offset rounds away from zero.
    try testing.expectEqual(Rect{ .x = 20, .y = 0, .width = 62, .height = 50 }, crop);
}

test "grain retains the full resolution scale and follows cropped proxies" {
    try testing.expectEqual(@as(f64, 3), grainScale(6144, 6144, 6144));
    try testing.expectEqual(@as(f64, 1), grainScale(6144, 6144, 1536));
    try testing.expectEqual(@as(f64, 1), grainScale(6144, 2048, 2048));
    try testing.expectEqual(@as(f64, 0.5), grainScale(6144, 2048, 1024));
    try testing.expectEqual(@as(f64, 1.0 / 3.0), grainScale(6144, 2048, 512));
    try testing.expectEqual(@as(f64, 0.3125), grainScale(6144, 640, 640));
    // Use the actual decoded edge, including a pixel of decoder rounding.
    try testing.expectEqual(@as(f64, 2049.0 / 6000.0), grainScale(6000, 2049, 512));
    try testing.expectEqual(@as(f64, 1), grainScale(1024, 1025, 512));
}

test "grain attenuates subpixel preview texture without changing full-size exports" {
    const full = sg_render_grain(0, 6144, 1536, 0, 0);
    try testing.expectEqual(@as(f64, 1), full.gain);
    try testing.expectEqual(@as(f64, 0.75), full.smooth);
    const preview = sg_render_grain(6144, 2048, 512, 0, 0.5);
    try testing.expectEqual(@as(f64, 0.25), preview.smooth);
    try testing.expectEqual((preview.smooth + preview.rough) / 2, preview.gain);
    try testing.expectEqual(@as(f64, 1), sg_render_grain(6144, 2048, 1024, 25, 1).gain);
    try testing.expectEqual(@as(f64, 1), sg_render_grain(6144, 2048, 1366, 25, 0.5).gain);
}

test "invalid decode dimensions preserve the native grain minimum" {
    for ([_]f64{ 0, -1, std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }) |bad| {
        try testing.expectEqual(@as(f64, 1), grainScale(bad, 2048, 512));
        try testing.expectEqual(@as(f64, 1), grainScale(6144, bad, 512));
    }
    try testing.expectEqual(@as(f64, 2), grainScale(0, 0, 4096));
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

test "sensor diagonal straightens in pixels before mapping to EXIF orientation" {
    const sensor = Bounds{ .left = 380.0 / 900.0, .top = 0.1, .right = 520.0 / 900.0, .bottom = 0.9 };
    var frame: Bounds = undefined;
    try testing.expectEqual(@as(i32, 0), sg_render_framing(&sensor, 36.86989764584402, 900, 600, 1, &frame));
    try testing.expectApproxEqAbs(@as(f64, 400), (frame.right - frame.left) * 900, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 300), (frame.bottom - frame.top) * 600, 1e-9);
    const left = Bounds{ .left = 0, .top = 0.25, .right = 0.5, .bottom = 1 };
    try testing.expectEqual(@as(i32, 0), sg_render_framing(&left, 0, 900, 600, 3, &frame));
    try testing.expectEqual(Bounds{ .left = 0.5, .top = 0, .right = 1, .bottom = 0.75 }, frame);
    try testing.expectEqual(@as(i32, 0), sg_render_framing(&left, 0, 900, 600, 6, &frame));
    try testing.expectEqual(Bounds{ .left = 0, .top = 0, .right = 0.75, .bottom = 0.5 }, frame);
    try testing.expectEqual(@as(i32, 0), sg_render_framing(&left, 0, 900, 600, 8, &frame));
    try testing.expectEqual(Bounds{ .left = 0.25, .top = 0.5, .right = 1, .bottom = 1 }, frame);
}

test "unstraightened crop snaps the origin in sensor space before rotation" {
    const box = Bounds{ .left = 0.13313, .top = 0.18494, .right = 0.73455, .bottom = 0.88134 };
    const targets = [_]Rect{
        .{ .x = 799, .y = 740, .width = 3609, .height = 2786 },
        .{ .x = 1592, .y = 474, .width = 3609, .height = 2786 },
        .{ .x = 474, .y = 799, .width = 2786, .height = 3609 },
        .{ .x = 740, .y = 1592, .width = 2786, .height = 3609 },
    };
    for ([_]i64{ 1, 3, 6, 8 }, targets) |orientation, expected| {
        var frame: Bounds = undefined;
        try testing.expectEqual(@as(i32, 0), sg_render_framing(&box, 0, 6000, 4000, orientation, &frame));
        const size: Rect = if (orientation < 5)
            sg_render_framed_region(frame, 6000, 4000, orientation)
        else
            sg_render_framed_region(frame, 4000, 6000, orientation);
        try testing.expectEqual(expected, size);
    }
}

test "half-pixel ties survive reversal of both sensor axes" {
    const box = Bounds{ .left = 0.1, .top = 0.126625, .right = 0.22625, .bottom = 0.8 };
    for ([_]i64{ 1, 3 }) |orientation| {
        var frame: Bounds = undefined;
        try testing.expectEqual(@as(i32, 0), sg_render_framing(&box, 0, 6000, 4000, orientation, &frame));
        const region = sg_render_framed_region(frame, 6000, 4000, orientation);
        try testing.expectEqual(@as(f64, 758), region.width);
        try testing.expectEqual(@as(f64, 507), if (orientation == 1) region.y else 4000 - region.y - region.height);
    }
}

test "straightened crop derives the short edge from the rounded long edge" {
    // Two independent proportions where rounding each edge would add a pixel.
    const phone = sg_render_framed_size(4233.6, 4838.4);
    try testing.expectEqual(@as(f64, 4233), phone.width);
    try testing.expectEqual(@as(f64, 4838), phone.height);
    const ricoh = sg_render_framed_size(3895.0466, 1765.5061);
    try testing.expectEqual(@as(f64, 3895), ricoh.width);
    try testing.expectEqual(@as(f64, 1765), ricoh.height);
    const thin = sg_render_framed_size(0.1, 0.2);
    try testing.expectEqual(@as(f64, 1), thin.width);
    try testing.expectEqual(@as(f64, 1), thin.height);
}

test "invalid sensor framing leaves output untouched" {
    const full = Bounds{ .left = 0, .top = 0, .right = 1, .bottom = 1 };
    var frame = full;
    try testing.expectEqual(@as(i32, 1), sg_render_framing(null, 0, 900, 600, 1, &frame));
    try testing.expectEqual(@as(i32, 1), sg_render_framing(&full, 0, 900, 600, 1, null));
    try testing.expectEqual(@as(i32, 1), sg_render_framing(&full, 0, 0, 600, 1, &frame));
    for ([_]i64{ 0, 2, 4, 5, 7, 9 }) |orientation| {
        try testing.expectEqual(@as(i32, 1), sg_render_framing(&full, 0, 900, 600, orientation, &frame));
    }
    for ([_]f64{ -46, -5, 5, 46, std.math.nan(f64) }) |degrees| {
        try testing.expectEqual(@as(i32, 1), sg_render_framing(&full, degrees, 900, 600, 1, &frame));
    }
    var invalid = full;
    for ([_]f64{ -1, 1, 2, std.math.nan(f64) }) |x| {
        invalid.left = x;
        try testing.expectEqual(@as(i32, 1), sg_render_framing(&invalid, 0, 900, 600, 1, &frame));
    }
    try testing.expectEqual(full, frame);
}

test "only extend the incomplete 3:2 RAW preview edge after orientation" {
    try std.testing.expect(sg_raw_preview_padding(6720, 4480));
    try std.testing.expect(!sg_raw_preview_padding(9520, 6336));
    try std.testing.expect(!sg_raw_preview_padding(1920, 1280));
    const wide = Rect{ .x = 2, .y = 3, .width = 2048, .height = 1366 };
    const tall = Rect{ .x = 2, .y = 3, .width = 1366, .height = 2048 };
    for (1..9) |i| {
        var r = if (i < 5) wide else tall;
        try std.testing.expect(sg_raw_preview_interior(&r, @intCast(i)));
        try std.testing.expectEqual(if (i < 5) @as(f64, 1365) else 2048, r.height);
        try std.testing.expectEqual(if (i < 5) @as(f64, 2048) else 1365, r.width);
        try std.testing.expectEqual(if (i == 5 or i == 8) @as(f64, 3) else 2, r.x);
        try std.testing.expectEqual(if (i == 3 or i == 4) @as(f64, 4) else 3, r.y);
        try std.testing.expect(!sg_raw_preview_interior(&r, @intCast(i)));
    }
    var untouched = wide;
    try std.testing.expect(!sg_raw_preview_interior(&untouched, 0));
    try std.testing.expect(!sg_raw_preview_interior(&untouched, 8));
    try std.testing.expectEqual(wide, untouched);
}
