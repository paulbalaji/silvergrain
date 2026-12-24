const std = @import("std");
const finite = std.math.isFinite;

const inset = 6;
const thumb_size = 10;
const ticks = 11;
const reset = 2;

// Group resets leave white balance, profile and other panels untouched.
const ResetFields = extern struct {
    exposure: bool = false,
    contrast: bool = false,
    highlights: bool = false,
    shadows: bool = false,
    whites: bool = false,
    blacks: bool = false,
    texture: bool = false,
    clarity: bool = false,
    dehaze: bool = false,
    vibrance: bool = false,
    saturation: bool = false,
};

pub export fn sg_basic_reset_fields(presence: bool, monochrome: bool) ResetFields {
    if (presence) return .{ .texture = true, .clarity = true, .dehaze = true, .vibrance = !monochrome, .saturation = !monochrome };
    return .{ .exposure = true, .contrast = true, .highlights = true, .shadows = true, .whites = true, .blacks = true };
}

test "Tone and Presence each reset a distinct group of Basic sliders" {
    const tone = sg_basic_reset_fields(false, false);
    const presence = sg_basic_reset_fields(true, false);
    const mono = sg_basic_reset_fields(true, true);
    try std.testing.expect(mono.texture and mono.clarity and mono.dehaze);
    try std.testing.expect(!mono.vibrance and !mono.saturation);
    try std.testing.expectEqualDeep(tone, sg_basic_reset_fields(false, true));
    try std.testing.expect(tone.exposure and tone.contrast and tone.highlights and tone.shadows and tone.whites and tone.blacks);
    try std.testing.expect(presence.texture and presence.clarity and presence.dehaze and presence.vibrance and presence.saturation);
    inline for (@typeInfo(ResetFields).@"struct".field_names) |name| {
        try std.testing.expect(@field(tone, name) != @field(presence, name));
    }
}

const Scale = extern struct {
    lower: f64,
    upper: f64,
    neutral: f64,
    digits: u32,

    fn span(self: Scale) f64 {
        return self.upper - self.lower;
    }

    fn valid(self: Scale) bool {
        return finite(self.neutral) and self.span() > 0 and finite(self.span()) and
            self.digits <= 6 and finite(self.lower * self.precision()) and finite(self.upper * self.precision());
    }

    fn precision(self: Scale) f64 {
        return ([_]f64{ 1, 10, 100, 1000, 10000, 100000, 1000000 })[self.digits];
    }

    fn clamp(self: Scale, value: f64) f64 {
        return std.math.clamp(value, self.lower, self.upper);
    }

    fn rounded(self: Scale, value: f64) f64 {
        const result = @round(self.clamp(value) * self.precision()) / self.precision();
        return if (result == 0) 0 else self.clamp(result);
    }

    fn increment(self: Scale, coarse: bool, fine: bool) f64 {
        if (fine) return 1 / self.precision();
        if (self.lower == -5 and self.upper == 5 and self.digits == 2) return if (coarse) 0.33 else 0.1;
        if (self.lower >= 1000) return if (coarse) 250 else 50;
        if (self.digits == 0 and self.span() >= 200) return if (coarse) 20 else 5;
        return @as(f64, if (coarse) 5 else 1) / self.precision();
    }

    fn thumbCenter(self: Scale, value: f64, width: f64) f64 {
        const fraction = (self.clamp(value) - self.lower) / self.span();
        return inset + travel(width) * fraction;
    }
};

const CaptureExposure = extern struct {
    aperture: f64,
    iso: f64,
    shutter: f64,

    fn stops(self: CaptureExposure) ?f64 {
        inline for (.{ self.aperture, self.iso, self.shutter }) |value| {
            if (!finite(value) or value <= 0) return null;
        }
        // Older catalogues may store the saturated EXIF short instead of the actual ISO.
        if (self.iso == 65_535) return null;
        // The recorded settings already reflect any camera exposure compensation.
        return @log2(self.shutter) + @log2(self.iso) - 2 * @log2(self.aperture);
    }
};

pub export fn sg_match_exposure(reference: CaptureExposure, edit: f64, target: CaptureExposure, out: ?*f64) i32 {
    const result = out orelse return 1;
    const source = reference.stops() orelse return 1;
    const destination = target.stops() orelse return 1;
    const value = edit + (source - destination);
    // Allow log subtraction noise at exactly ±5 EV. Never clip a real overrun.
    if (!finite(edit) or exposure.clamp(edit) != edit or @abs(value - exposure.clamp(value)) > 1e-12) return 2;
    result.* = exposure.rounded(value);
    return 0;
}

fn travel(width: f64) f64 {
    return @max(1, width - 2 * inset);
}

pub export fn sg_slider_value(scale: Scale, value: f64, direction: i32, coarse: u32, fine: u32, out: ?*f64) i32 {
    const result = out orelse return 1;
    if (!scale.valid() or !finite(value) or coarse > 1 or fine > 1) return 1;
    const target = switch (direction) {
        -1, 1 => value + @as(f64, @floatFromInt(direction)) * scale.increment(coarse != 0, fine != 0),
        0 => value,
        reset => scale.neutral,
        else => return 1,
    };
    result.* = scale.rounded(target);
    return 0;
}

const Drag = extern struct {
    position: f64 = 0,
    last_x: f64 = 0,
    units_per_point: f64 = 0,
    value: f64 = 0,
    active: u32 = 0,
    changed: u32 = 0,
    write_value: u32 = 0,

    fn valid(self: Drag) bool {
        return self.active <= 1 and self.changed <= self.active and self.write_value <= self.changed and
            finite(self.position) and finite(self.last_x) and finite(self.units_per_point) and
            self.units_per_point >= 0 and finite(self.value);
    }
};

pub export fn sg_slider_update(scale: Scale, drag: ?*Drag, value: f64, start_x: f64, x: f64, width: f64, scrub: u32, fine: u32) i32 {
    const state = drag orelse return 1;
    if (!scale.valid() or !state.valid() or !finite(value) or !finite(start_x) or !finite(x) or
        !finite(width) or width < 0 or scrub > 1 or fine > 1) return 1;
    var next = state.*;
    if (next.active == 0) {
        // A numeric click opens the editor unless motion crosses the scrub threshold.
        if (scrub == 1 and @abs(x - start_x) < 2) return 0;
        next.active = 1;
        next.last_x = start_x;
        next.position = value;
        if (scrub == 1) {
            next.units_per_point = @max(1 / scale.precision(), scale.span() / 500);
        } else {
            const span = travel(width);
            next.units_per_point = scale.span() / span;
            // Preserve the grab offset on the thumb. Jump on bare rail clicks
            // and keep the gentler sensitivity for the rest of that drag.
            if (@abs(start_x - scale.thumbCenter(value, width)) > inset) {
                next.position = scale.clamp(scale.lower + scale.span() * (start_x - inset) / span);
                next.units_per_point *= 0.75;
            }
        }
    }
    // Integrate unrounded motion so toggling Shift does not move the thumb.
    const delta = (x - next.last_x) * next.units_per_point;
    if (!finite(delta)) return 1;
    next.position = scale.clamp(next.position + if (fine == 1) delta / 10 else delta);
    next.last_x = x;
    next.value = scale.rounded(next.position);
    next.write_value = @intFromBool(next.value != scale.rounded(value));
    next.changed |= next.write_value;
    state.* = next;
    return 0;
}

pub export fn sg_slider_end(drag: ?*Drag, scrub: u32, action: ?*u32) i32 {
    const state = drag orelse return 1;
    const result = action orelse return 1;
    if (scrub > 1 or !state.valid()) return 1;
    result.* = if (state.changed == 1) 1 else if (scrub == 1 and state.active == 0) 2 else 0;
    state.* = .{};
    return 0;
}

const Point = extern struct { x: f64, y: f64 };
const Geometry = extern struct {
    thumb_x: f64,
    thumb_size: f64,
    track_height: f64,
    track_inset: f64,
    tip: Point,
    right_shoulder: Point,
    right_control: Point,
    right_base: Point,
    left_base: Point,
    left_control: Point,
    left_shoulder: Point,
    tick_count: u32,
};

const Mark = extern struct { x: f64, y: f64, width: f64, height: f64 };

const Metrics = extern struct {
    gap: f64,
    label_width: f64,
    label_height: f64,
    field_width: f64,
    field_height: f64,
    rail_height: f64,
    trailing: f64 = 0,
};

pub export fn sg_slider_row(basic_width: f64) Metrics {
    // Reserve readable numeric gutters only once the rail has 106 points.
    const extra = @min(6, @max(0, (basic_width - 220) / 2));
    return .{
        .gap = 7,
        .label_width = 60,
        .label_height = if (basic_width > 0) 19 else 20,
        .field_width = 40 + extra,
        .field_height = 18,
        .rail_height = 16,
        .trailing = extra,
    };
}

test "Basic readouts use spare width without compressing narrower rails" {
    for (220..257) |width| {
        const available: f64 = @floatFromInt(width);
        const row = sg_slider_row(available);
        const span = available - row.label_width - row.field_width - 2 * row.gap - row.trailing;
        try std.testing.expect(span >= 106 and row.label_height == 19);
        if (width == 256) try std.testing.expect(span == 130 and row.trailing == 6);
    }
    try std.testing.expect(sg_slider_row(0).label_height == 20);
}

const slider_shape = Geometry{
    .thumb_x = 0,
    .thumb_size = thumb_size,
    .track_height = 4,
    .track_inset = 0.9,
    .tip = .{ .x = thumb_size / 2, .y = 0 },
    .right_shoulder = .{ .x = thumb_size - 0.6, .y = thumb_size / 2 },
    .right_control = .{ .x = thumb_size + 1, .y = thumb_size - 1 },
    .right_base = .{ .x = thumb_size - 3, .y = thumb_size },
    .left_base = .{ .x = 3, .y = thumb_size },
    .left_control = .{ .x = -1, .y = thumb_size - 1 },
    .left_shoulder = .{ .x = 0.6, .y = thumb_size / 2 },
    .tick_count = ticks,
};

pub export fn sg_slider_layout(scale: Scale, value: f64, width: f64, out: ?*Geometry) i32 {
    const geometry = out orelse return 1;
    if (!scale.valid() or !finite(value) or !finite(width) or width < 0) return 1;
    geometry.* = slider_shape;
    geometry.thumb_x = scale.thumbCenter(value, width) - thumb_size / 2;
    return 0;
}

pub export fn sg_slider_tick(width: f64, index: u32, out: ?*Mark) i32 {
    const mark = out orelse return 1;
    if (!finite(width) or width < 0 or index >= ticks) return 1;
    const i: f64 = @floatFromInt(index);
    const thickness: f64 = 0.8;
    mark.* = .{
        .x = inset - thickness / 2 + travel(width) * (i / (ticks - 1)),
        .y = -4,
        .width = thickness,
        .height = if (index % 5 == 0) 3 else 2,
    };
    return 0;
}

const shader = @embedFile("slider.metal");
const Float4 = [4]f32;
const Uniforms = extern struct {
    rail: Float4,
    thumb: Float4,
    marks: [ticks]Float4,
    edges: [15]Float4,
    stops: [8]Float4,
};

pub export fn sg_slider_shader(length: ?*usize) ?[*]const u8 {
    const size = length orelse return null;
    size.* = shader.len;
    return shader.ptr;
}

pub export fn sg_slider_uniform_size() usize {
    return @sizeOf(Uniforms);
}

fn vector(x: f64, y: f64, z: f64, w: f64) Float4 {
    return .{ @floatCast(x), @floatCast(y), @floatCast(z), @floatCast(w) };
}

// Precompute signed edge distances once for the fixed thumb shape. Subdivide
// the two quadratic shoulders from the same control points as the CPU path.
fn edge(a: Point, b: Point) Float4 {
    const x = b.y - a.y;
    const y = a.x - b.x;
    const length = @sqrt(x * x + y * y);
    return vector(x / length, y / length, -(x * a.x + y * a.y) / length, 0);
}

fn shoulder(edges: *[6]Float4, a: Point, control: Point, b: Point) void {
    var previous = a;
    for (edges, 1..) |*item, i| {
        const t = @as(f64, @floatFromInt(i)) / edges.len;
        const u = 1 - t;
        const p = Point{
            .x = u * u * a.x + 2 * t * u * control.x + t * t * b.x,
            .y = u * u * a.y + 2 * t * u * control.y + t * t * b.y,
        };
        item.* = edge(previous, p);
        previous = p;
    }
}

fn thumbEdges(g: Geometry) [15]Float4 {
    var edges: [15]Float4 = undefined;
    edges[0] = edge(g.tip, g.right_shoulder);
    shoulder(edges[1..7], g.right_shoulder, g.right_control, g.right_base);
    edges[7] = edge(g.right_base, g.left_base);
    shoulder(edges[8..14], g.left_base, g.left_control, g.left_shoulder);
    edges[14] = edge(g.left_shoulder, g.tip);
    return edges;
}

pub export fn sg_slider_uniforms(scale: Scale, value: f64, width: f64, height: f64, highlighted: u32, rgba: ?[*]const f32, count: usize, out: ?[*]u8, capacity: usize) i32 {
    const buffer = out orelse return 1;
    if (capacity < @sizeOf(Uniforms) or highlighted > 1 or count == 1 or count > 8 or
        !finite(height) or height <= 0 or height > 65536 or width <= 0 or width > 65536) return 1;
    var g: Geometry = undefined;
    if (sg_slider_layout(scale, value, width, &g) != 0) return 1;
    var u = std.mem.zeroes(Uniforms);
    u.rail = vector(width, height, g.track_height, g.track_inset);
    u.thumb = vector(g.thumb_x, g.thumb_size, if (highlighted == 1) 0.12 else 0, if (count == 0) 3 else @floatFromInt(count));
    u.edges = comptime thumbEdges(slider_shape);
    for (&u.marks, 0..) |*mark, i| {
        var m: Mark = undefined;
        if (sg_slider_tick(width, @intCast(i), &m) != 0) return 1;
        mark.* = vector(m.x + m.width / 2, m.y, m.width / 2, m.height / 2);
    }
    if (count == 0) {
        for ([_]f32{ 0.17, 0.33, 0.59 }, 0..) |gray, i| u.stops[i] = .{ gray, gray, gray, 1 };
    } else {
        const colors = rgba orelse return 1;
        for (0..count) |i| {
            for (0..4) |c| {
                const component = colors[i * 4 + c];
                if (!finite(component)) return 1;
                u.stops[i][c] = std.math.clamp(component, 0, 1);
            }
            u.stops[i][3] *= 0.72;
        }
    }
    @memcpy(buffer[0..@sizeOf(Uniforms)], std.mem.asBytes(&u));
    return 0;
}

const expect = std.testing.expect;
const exposure: Scale = .{ .lower = -5, .upper = 5, .neutral = 0, .digits = 2 };

test "match total exposure balances shutter, ISO and squared aperture against the active edit" {
    const source: CaptureExposure = .{ .aperture = 4, .iso = 100, .shutter = 0.008 };
    var target = source;
    var result: f64 = 99;
    target.shutter /= 2;
    try expect(sg_match_exposure(source, -0.25, target, &result) == 0 and result == 0.75);
    target.iso *= 2;
    try expect(sg_match_exposure(source, -0.25, target, &result) == 0 and result == -0.25);
    target.aperture = 2.8;
    try expect(sg_match_exposure(source, -0.25, target, &result) == 0 and result == -1.28);
    target.aperture = 8;
    try expect(sg_match_exposure(source, 3, target, &result) == 0 and result == 5);
    try expect(sg_match_exposure(target, -3, source, &result) == 0 and result == -5);
    try expect(sg_match_exposure(source, 3.001, target, &result) == 2 and result == -5);
    try expect(sg_match_exposure(target, -3.001, source, &result) == 2 and result == -5);
}

test "match total exposure rejects invalid settings on either frame without writing" {
    const source: CaptureExposure = .{ .aperture = 4, .iso = 100, .shutter = 0.01 };
    var result: f64 = 99;
    inline for (@typeInfo(CaptureExposure).@"struct".field_names) |field| {
        for ([_]f64{ 0, -1, std.math.inf(f64), std.math.nan(f64) }) |bad| {
            var target = source;
            @field(target, field) = bad;
            try expect(sg_match_exposure(source, 0, target, &result) == 1 and result == 99);
            try expect(sg_match_exposure(target, 0, source, &result) == 1 and result == 99);
        }
    }
    var legacy = source;
    legacy.iso = 65_535;
    try expect(sg_match_exposure(source, 0, legacy, &result) == 1 and result == 99);
    try expect(sg_match_exposure(legacy, 0, source, &result) == 1 and result == 99);
    try expect(sg_match_exposure(source, std.math.nan(f64), source, &result) == 2 and result == 99);
}

test "round away from zero, clamp, reset and step across slider kinds" {
    var result: f64 = 0;
    try expect(sg_slider_value(exposure, -1.125, 0, 0, 0, &result) == 0 and result == -1.13);
    try expect(sg_slider_value(exposure, -0.001, 0, 0, 0, &result) == 0 and !std.math.signbit(result));
    try expect(sg_slider_value(exposure, 0, 1, 1, 1, &result) == 0 and result == 0.01);
    try expect(sg_slider_value(exposure, 0, -1, 1, 0, &result) == 0 and result == -0.33);
    const temperature: Scale = .{ .lower = 2000, .upper = 10000, .neutral = 6500, .digits = 0 };
    try expect(sg_slider_value(temperature, 2200, reset, 0, 0, &result) == 0 and result == 6500);
    try expect(sg_slider_value(temperature, 9999, 1, 1, 0, &result) == 0 and result == 10000);
    const tone: Scale = .{ .lower = -100, .upper = 100, .neutral = 0, .digits = 0 };
    try expect(sg_slider_value(tone, 50, -1, 0, 0, &result) == 0 and result == 45);
    try expect(sg_slider_value(tone, -50, 1, 1, 0, &result) == 0 and result == -30);
    const quality: Scale = .{ .lower = 0.1, .upper = 1, .neutral = 0.92, .digits = 2 };
    try expect(sg_slider_value(quality, 0.5, 1, 1, 0, &result) == 0 and result == 0.55);
}

test "thumb preserves grab offset, rail jumps then follows at reduced speed" {
    var drag = Drag{};
    var action: u32 = 0;
    try expect(sg_slider_update(exposure, &drag, 0, 62, 62, 112, 0, 0) == 0 and drag.write_value == 0);
    try expect(sg_slider_update(exposure, &drag, 0, 62, 72, 112, 0, 0) == 0 and drag.value == 1);
    try expect(sg_slider_update(exposure, &drag, 1, 62, 72, 112, 0, 1) == 0 and drag.write_value == 0);
    try expect(sg_slider_update(exposure, &drag, 1, 62, 73, 112, 0, 1) == 0 and drag.value == 1.01);
    try expect(sg_slider_end(&drag, 0, &action) == 0 and action == 1 and drag.active == 0);
    try expect(sg_slider_end(&drag, 0, &action) == 0 and action == 0);
    try expect(sg_slider_update(exposure, &drag, 0, 31, 31, 112, 0, 0) == 0 and drag.value == -2.5);
    try expect(sg_slider_update(exposure, &drag, -2.5, 31, 41, 112, 0, 0) == 0 and drag.value == -1.75);
    try expect(sg_slider_update(exposure, &drag, -1.75, 31, -100, 112, 0, 0) == 0 and drag.value == -5);
    try expect(sg_slider_update(exposure, &drag, -5, 31, -98, 112, 0, 0) == 0 and drag.value == -4.85);
}

test "numeric click, fine scrub and unchanged gestures" {
    var drag = Drag{};
    var action: u32 = 0;
    try expect(sg_slider_update(exposure, &drag, 2, 0, 1.99, 0, 1, 0) == 0 and drag.active == 0);
    try expect(sg_slider_end(&drag, 1, &action) == 0 and action == 2);
    try expect(sg_slider_update(exposure, &drag, 2, 0, 2, 0, 1, 1) == 0 and drag.active == 1);
    try expect(sg_slider_end(&drag, 1, &action) == 0 and action == 0);
    try expect(sg_slider_update(exposure, &drag, 2, 0, -10, 0, 1, 0) == 0 and drag.value == 1.8);
    try expect(sg_slider_end(&drag, 1, &action) == 0 and action == 1);
}

test "thumb and tick bounds share the same rail insets" {
    var layout: Geometry = undefined;
    var mark: Mark = undefined;
    for ([_]f64{ 0, 12, 112, 178.5 }) |width| {
        try expect(sg_slider_layout(exposure, 100, width, &layout) == 0);
        try expect(sg_slider_tick(width, layout.tick_count - 1, &mark) == 0);
        try std.testing.expectApproxEqAbs(layout.thumb_x + layout.thumb_size / 2, mark.x + mark.width / 2, 1e-10);
        try expect(sg_slider_layout(exposure, -100, width, &layout) == 0 and layout.thumb_x == 1);
        try expect(sg_slider_tick(width, 1, &mark) == 0 and mark.height == 2);
    }
}

test "invalid calls preserve the state and output buffers" {
    var bad = exposure;
    bad.digits = 7;
    var result: f64 = 99;
    try expect(sg_slider_value(bad, 3, 0, 0, 0, &result) == 1);
    bad = exposure;
    bad.upper = bad.lower;
    try expect(sg_slider_value(bad, 3, 1, 0, 0, &result) == 1);
    try expect(sg_slider_value(exposure, std.math.nan(f64), 0, 0, 0, &result) == 1);
    try expect(sg_slider_value(exposure, 0, -2, 0, 0, &result) == 1 and result == 99);
    try expect(sg_slider_value(exposure, 0, 0, 1, 0, null) == 1);
    var drag = Drag{};
    try expect(sg_slider_update(exposure, &drag, 0, 0, std.math.inf(f64), 112, 0, 0) == 1);
    try expect(sg_slider_update(exposure, &drag, 0, 0, 10, 112, 2, 0) == 1);
    try expect(sg_slider_update(exposure, &drag, 0, 0, 10, 112, 1, 2) == 1 and drag.active == 0);
    try expect(sg_slider_end(&drag, 0, null) == 1);
    var layout: Geometry = undefined;
    try expect(sg_slider_layout(exposure, 0, -1, &layout) == 1);
    var mark: Mark = undefined;
    try expect(sg_slider_tick(112, ticks, &mark) == 1);
}

test "packed shader inputs match the native path and reject malformed stops" {
    var u: Uniforms = undefined;
    const bytes = std.mem.asBytes(&u);
    try expect(bytes.len == 36 * 16);
    try expect(sg_slider_uniforms(exposure, 0, 112, 20, 0, null, 0, bytes, bytes.len) == 0);
    try expect(u.thumb[0] == 51 and u.thumb[3] == 3 and u.marks[5][0] == 56);
    for (u.edges) |plane| try expect(plane[0] * 5 + plane[1] * 5 + plane[2] < 0);
    const colors = [_]f32{ 1, 0, 0, 1, 0, 0, 1, 1 };
    try expect(sg_slider_uniforms(exposure, 5, 112, 20, 1, &colors, 2, bytes, bytes.len) == 0);
    try expect(u.thumb[0] == 101 and u.thumb[2] == 0.12 and u.stops[1][2] == 1 and u.stops[1][3] == 0.72);
    try expect(sg_slider_uniforms(exposure, 0, 112, 20, 0, null, 2, bytes, bytes.len) == 1);
    try expect(sg_slider_uniforms(exposure, 0, 112, 20, 0, &colors, 9, bytes, bytes.len) == 1);
    try expect(sg_slider_uniforms(exposure, 0, 112, 20, 0, null, 0, bytes, bytes.len - 1) == 1);
}
