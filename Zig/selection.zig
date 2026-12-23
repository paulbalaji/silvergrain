const std = @import("std");

const Input = extern struct {
    visible_count: isize,
    selected_count: isize,
    anchor: isize = -1,
    target: isize = -1,
    shift: bool = false,
    command: bool = false,
    extend: bool = false,
    selected: bool = false,
};

const Action = enum(u8) { ignore = 0, only = 1, range = 2, add = 3, remove = 4 };
const Plan = extern struct {
    lower: isize = 0,
    upper: isize = 0,
    action: Action,
};
const Anchor = enum(u8) { none = 0, keep = 1, first_selected = 2, first_visible = 3 };

// Ordinary clicks and Command toggles don't need a scan of the catalogue.
// Shift-arrow extends the existing set even if its neighbour is already in it.
pub export fn sg_select(input: Input) Plan {
    if (input.visible_count <= 0) return .{ .action = .ignore };
    if (input.extend) return .{ .action = .add };
    if (input.shift) {
        if (input.target < 0 or input.target >= input.visible_count) return .{ .action = .ignore };
        if (input.anchor >= 0 and input.anchor < input.visible_count) {
            return .{
                .action = .range,
                .lower = @min(input.anchor, input.target),
                .upper = @max(input.anchor, input.target) + 1,
            };
        }
    }
    if (!input.command) return .{ .action = .only };
    if (input.selected and input.selected_count > 1) return .{ .action = .remove };
    return .{ .action = .add };
}

// Reconcile after a toggle or after filtering the selection to visible IDs.
// Keep the active frame when possible, otherwise use display order, never Set order.
pub export fn sg_selection_anchor(visible_count: isize, selected_count: isize, active_selected: bool) Anchor {
    if (visible_count <= 0) return .none;
    if (selected_count <= 0) return .first_visible;
    return if (active_selected) .keep else .first_selected;
}

test "click replaces, Command toggles but retains the last selection" {
    var input = Input{ .visible_count = 10, .selected_count = 3 };
    try std.testing.expectEqual(Action.only, sg_select(input).action);
    input.command = true;
    try std.testing.expectEqual(Action.add, sg_select(input).action);
    input.selected = true;
    try std.testing.expectEqual(Action.remove, sg_select(input).action);
    input.selected_count = 1;
    try std.testing.expectEqual(Action.add, sg_select(input).action);
}

test "Shift-click replaces with an inclusive range in either direction" {
    for (0..10) |i| {
        const start: isize = @intCast(i);
        for (0..10) |j| {
            const end: isize = @intCast(j);
            const result = sg_select(.{
                .visible_count = 10,
                .selected_count = 3,
                .shift = true,
                .command = start > end,
                .anchor = start,
                .target = end,
            });
            try std.testing.expectEqual(Action.range, result.action);
            try std.testing.expectEqual(@min(start, end), result.lower);
            try std.testing.expectEqual(@max(start, end) + 1, result.upper);
        }
    }
}

test "missing anchor starts a new selection and stale range targets are ignored" {
    var input = Input{ .visible_count = 5, .selected_count = 0, .shift = true, .target = 2 };
    try std.testing.expectEqual(Action.only, sg_select(input).action);
    input.anchor = 9;
    try std.testing.expectEqual(Action.only, sg_select(input).action);
    input.target = 5;
    try std.testing.expectEqual(Action.ignore, sg_select(input).action);
    input.target = -1;
    try std.testing.expectEqual(Action.ignore, sg_select(input).action);
    try std.testing.expectEqual(Action.ignore, sg_select(.{ .visible_count = 0, .selected_count = 0 }).action);
}

test "keyboard extension keeps earlier selections when revisiting a frame" {
    var input = Input{ .visible_count = 8, .selected_count = 2, .extend = true };
    try std.testing.expectEqual(Action.add, sg_select(input).action);
    input.selected = true;
    try std.testing.expectEqual(Action.add, sg_select(input).action);
}

test "deselect and filter reconcile the active frame in visible order" {
    try std.testing.expectEqual(Anchor.keep, sg_selection_anchor(8, 2, true));
    try std.testing.expectEqual(Anchor.first_selected, sg_selection_anchor(8, 2, false));
    try std.testing.expectEqual(Anchor.first_visible, sg_selection_anchor(8, 0, false));
    try std.testing.expectEqual(Anchor.none, sg_selection_anchor(0, 0, false));
}
