const std = @import("std");

// Mirrors include/layout.h. Return complete snapshots so controls sharing a
// viewport use one set of dimensions throughout a SwiftUI layout pass.
const Extent = extern struct { width: f64, height: f64 };
const Defaults = extern struct {
    minimum: Extent = .{ .width = 820, .height = 500 },
    initial: Extent = .{ .width = 1320, .height = 830 },
    thumbnail_min: f64 = 130,
    thumbnail_max: f64 = 330,
    thumbnail_default: f64 = 210,
};
const defaults = Defaults{};
pub const default_thumbnail: f64 = defaults.thumbnail_default;

const Workspace = extern struct {
    left: f64,
    right: f64,
    canvas: f64,
    gap: f64,
    navigator: f64,
    header: f64,
    toolbar_height: f64,
    toolbar_spacing: f64,
    thumbnail_rail: f64,
    status_height: f64,
    strip: f64,
    strip_gap: f64,
    strip_inset: f64,
    strip_cell: Extent,
    compact_toolbar: u32,
};

const Grid = extern struct {
    cell: f64,
    height: f64,
    gap: f64,
    inset: f64,
    columns: u32,
};

const Comparison = extern struct { gap: f64, stacked: u32 };
const Inspector = extern struct {
    histogram: f64,
    toolbox: f64,
    footer: f64,
    leading: f64,
    trailing: f64,
    panel_inset: f64,
    wheel: f64,
    single_wheel: f64,
    curve_inset: f64,
    detail_inset: f64,
    detail_magnified: f64,
};

fn dimension(value: f64) f64 {
    return if (std.math.isFinite(value)) @max(0, value) else 0;
}

pub export fn sg_layout_config() Defaults {
    return defaults;
}

// AppKit already removed the menu bar, Dock and title bar. Leave a small
// margin around new windows without changing restored window sizes.
pub export fn sg_initial_size(available_width: f64, available_height: f64) Extent {
    const margin = 12;
    return .{
        .width = std.math.clamp(dimension(available_width) - 2 * margin, defaults.minimum.width, defaults.initial.width),
        .height = std.math.clamp(dimension(available_height) - 2 * margin, defaults.minimum.height, defaults.initial.height),
    };
}

pub export fn sg_workspace_layout(width: f64, height: f64, show_left: u32, show_right: u32) Workspace {
    const w = @max(defaults.minimum.width, dimension(width));
    const h = @max(defaults.minimum.height, dimension(height));
    const left = if (show_left != 0) std.math.clamp(@round(w * 0.17), 186, 260) else 0;
    const right = if (show_right != 0) std.math.clamp(@round(w * 0.23), 268, 350) else 0;
    const gap: f64 = 1;
    const canvas = w - left - right - (if (show_left != 0) gap else 0) - (if (show_right != 0) gap else 0);
    const compact = canvas < 510;
    // Match the side and lower gutters, leaving one divider above the frames.
    const strip_inset = std.math.clamp(@round((h - 500) / 46) + 8, 8, 15);
    const tile = std.math.clamp(@round(h * 0.092), 50, 110);
    return .{
        .left = left,
        .right = right,
        .canvas = canvas,
        .gap = gap,
        .navigator = @min(left * 0.74, @max(80, @round(h * 0.25 - 45))),
        .header = std.math.clamp(@round(h * 0.056), 33, 46),
        .toolbar_height = 32,
        .toolbar_spacing = if (compact) 6 else 11,
        .thumbnail_rail = if (compact) 64 else 88,
        .status_height = 30,
        .strip = tile + gap + strip_inset,
        .strip_gap = 1,
        .strip_inset = strip_inset,
        .strip_cell = .{ .width = tile, .height = tile },
        .compact_toolbar = @intFromBool(compact),
    };
}

fn preference(value: f64) f64 {
    return if (dimension(value) > 0) value else defaults.thumbnail_default;
}

pub fn resized(current: f64, direction: i8) f64 {
    return sg_resize_thumbnail(current, direction);
}

pub export fn sg_resize_thumbnail(preferred: f64, direction: i32) f64 {
    return std.math.clamp(preference(preferred) + @as(f64, @floatFromInt(direction)) * 20, defaults.thumbnail_min, defaults.thumbnail_max);
}

pub export fn sg_grid_layout(width: f64, preferred: f64, viewport_height: f64, style: u8) Grid {
    const inset = 5;
    const gap = 3;
    const span = @max(1, dimension(width) - 2 * inset) + gap;
    // Bound the array allocation even for a spurious, enormous layout proposal.
    const columns = std.math.clamp(@round(span / (preference(preferred) + gap)), 1, 65535);
    const cell = span / columns - gap;
    // A wide single-column tile must still fit in a short window with its
    // filename and camera settings visible. Grid style 0 omits both rows.
    const labels: f64 = switch (style) {
        0 => 0,
        1 => 23,
        else => 23 + 19,
    };
    const available = @max(1, dimension(viewport_height) - 2 * inset - labels);
    const height = if (viewport_height > 0) @min(cell * 0.72, available) else cell * 0.72;
    return .{ .cell = cell, .height = height, .gap = gap, .inset = inset, .columns = @intFromFloat(columns) };
}

pub export fn sg_comparison_layout(width: f64, height: f64, image_width: f64, image_height: f64, turns: i32) Comparison {
    const rotated = @mod(turns, 2) != 0;
    const w = if (rotated) image_height else image_width;
    const h = if (rotated) image_width else image_height;
    const aspect = dimension(w) / @max(1, dimension(h));
    // Splitting along the longer relative axis maximises the fitted image area.
    return .{ .gap = 2, .stacked = @intFromBool(dimension(width) < dimension(height) * aspect) };
}

pub export fn sg_zoomed_size(width: f64, height: f64) Extent {
    return .{ .width = dimension(width) * 2, .height = dimension(height) * 2 };
}

pub export fn sg_inspector_layout(width: f64, height: f64, cropping: u32, measured_panel_width: f64) Inspector {
    const leading = 10;
    const trailing = 18;
    const inset = 10;
    const span = dimension(width) - leading - trailing;
    const h = dimension(height);
    const compact = h < 540;
    const crop_reserve: f64 = if (cropping != 0) 20 else 0;
    // SwiftUI can reserve space for a persistent scrollbar. Use the measured
    // interior width once available, and the expected width on the first pass.
    const measured = dimension(measured_panel_width);
    const panel = (if (measured > 0) measured else span) - 2 * inset;
    const wheel = @max(60, @floor(panel / 2) - 26);
    return .{
        .histogram = @round(@max(40, @min(span * 0.35, h * 0.16 - crop_reserve))),
        .toolbox = if (compact) 30 else 36,
        .footer = if (compact) 32 else 41,
        .leading = leading,
        .trailing = trailing,
        .panel_inset = inset,
        .wheel = wheel,
        .single_wheel = wheel * 1.7,
        .curve_inset = 6,
        .detail_inset = 34,
        .detail_magnified = 810,
    };
}

test "workspace reserves exactly one gap for each visible side panel" {
    for ([_]u32{ 0, 1 }) |left| {
        for ([_]u32{ 0, 1 }) |right| {
            const layout = sg_workspace_layout(1320, 830, left, right);
            const gaps: f64 = @floatFromInt(left + right);
            try std.testing.expectEqual(@as(f64, 1320), layout.left + layout.right + layout.canvas + gaps * layout.gap);
            try std.testing.expectEqual(@as(f64, if (left != 0) 224 else 0), layout.left);
            try std.testing.expectEqual(@as(f64, if (right != 0) 304 else 0), layout.right);
            try std.testing.expectEqual(@as(f64, if (left != 0) 163 else 0), layout.navigator);
        }
    }
}

test "filmstrip has square cells and responsive three-sided gutters" {
    const compact = sg_workspace_layout(820, 500, 1, 1);
    try std.testing.expect(compact.strip + compact.status_height == 89);
    try std.testing.expect(compact.strip_cell.height == 50);
    try std.testing.expect(sg_workspace_layout(1320, 830, 1, 1).strip_cell.height == 76);
    var previous: f64 = 0;
    for (500..1441) |height| {
        const layout = sg_workspace_layout(1320, @floatFromInt(height), 1, 1);
        const side = layout.strip_cell.width;
        try std.testing.expect(side == layout.strip_cell.height and side >= previous and side <= 110);
        try std.testing.expect(layout.strip == side + layout.strip_gap + layout.strip_inset);
        try std.testing.expect(layout.strip_gap == 1 and layout.strip_inset >= 8 and layout.strip_inset <= 15);
        previous = side;
    }
}

test "minimum, compact breakpoint and large screen limits" {
    const small = sg_workspace_layout(std.math.nan(f64), -20, 1, 1);
    try std.testing.expect(small.canvas == 364 and small.header == 33 and small.strip == 59);
    try std.testing.expect(small.compact_toolbar == 1 and small.thumbnail_rail == 64);
    try std.testing.expect(sg_workspace_layout(965, 580, 1, 1).compact_toolbar == 1);
    try std.testing.expect(sg_workspace_layout(966, 580, 1, 1).compact_toolbar == 0);
    const large = sg_workspace_layout(3600, 2160, 1, 1);
    try std.testing.expect(large.left == 260 and large.right == 350 and large.strip == 126 and large.header == 46);
}

test "grid fills the available width and rounds midpoint ties upwards" {
    const grid = sg_grid_layout(539.5, 210, 600, 1);
    try std.testing.expect(grid.columns == 3);
    try std.testing.expectApproxEqAbs(@as(f64, 539.5), 3 * grid.cell + 2 * grid.gap + 2 * grid.inset, 1e-9);
    try std.testing.expect(sg_grid_layout(0, 0, 0, 0).columns == 1);
    try std.testing.expect(sg_grid_layout(std.math.floatMax(f64), 210, 0, 0).columns == 65535);
    try std.testing.expect(resized(default_thumbnail, 1) == 230);
    try std.testing.expect(resized(322, 1) == 330 and resized(134, -1) == 130);
}

test "initial window and largest grid previews fit reduced work areas" {
    const laptop = sg_initial_size(1280, 720);
    try std.testing.expect(laptop.width == 1256 and laptop.height == 696);
    try std.testing.expectEqual(defaults.initial, sg_initial_size(1900, 1050));
    try std.testing.expectEqual(defaults.minimum, sg_initial_size(810, 480));
    try std.testing.expect(sg_grid_layout(504, 330, 353, 0).height == 343);
    try std.testing.expect(sg_grid_layout(504, 330, 353, 1).height == 320);
    try std.testing.expect(sg_grid_layout(504, 330, 353, 2).height == 301);
    try std.testing.expect(sg_grid_layout(504, 330, 750, 2).height == 494 * 0.72);
}

test "comparison considers turns and defaults to horizontal at equal aspect" {
    try std.testing.expect(sg_comparison_layout(700, 600, 3, 2, 0).stacked == 1);
    try std.testing.expect(sg_comparison_layout(700, 600, 3, 2, -1).stacked == 0);
    try std.testing.expect(sg_comparison_layout(900, 600, 3, 2, 2).stacked == 0);
    try std.testing.expect(sg_comparison_layout(700, 600, 0, 0, 0).stacked == 0);
    const zoom = sg_zoomed_size(456.5, 180);
    try std.testing.expect(zoom.width == 913 and zoom.height == 360);
}

test "inspector reserves height for crop tools and accounts for a visible scrollbar" {
    const narrow = sg_inspector_layout(268, 380, 1, 0);
    try std.testing.expect(narrow.histogram == 41 and narrow.toolbox == 30 and narrow.footer == 32);
    try std.testing.expect(narrow.wheel == 84);
    const normal = sg_inspector_layout(304, 540, 0, 0);
    try std.testing.expect(normal.histogram == 86 and normal.toolbox == 36 and normal.footer == 41);
    try std.testing.expect(normal.wheel == 102);
    const scrolled = sg_inspector_layout(304, 540, 0, 261);
    try std.testing.expect(scrolled.wheel == 94);
}
