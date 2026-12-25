const std = @import("std");
const shortcut = @import("shortcut.zig");
const layout = @import("layout.zig");

pub const Workspace = extern struct {
    thumbnail: f64 = layout.default_thumbnail,
    lights: u8 = 0,
    grid_style: u8 = 1,
    info: u8 = 0,
    develop: bool = false,
    loupe: bool = false,
    crop: bool = false,
    sampling: bool = false,
    clipping: bool = false,
    compare: bool = false,
    before: bool = false,
    auto_sync: bool = false,
    header: bool = true,
    sidebar: bool = true,
    inspector: bool = true,
    toolbar: bool = true,
    strip: bool = true,
    full: bool = false,
    zoom: bool = false,

    fn single(self: Workspace) bool {
        return self.develop or self.loupe;
    }

    fn open(self: *Workspace, module: shortcut.Action) void {
        self.full = false;
        if (module == .develop) {
            if (!self.develop) self.before = false;
            self.develop = true;
        } else {
            self.develop = false;
            self.loupe = module == .loupe;
            self.compare = false;
            self.before = false;
            sg_end_tools(self);
        }
    }
};

export fn sg_workspace_init() Workspace {
    return .{};
}

export fn sg_end_tools(s: *Workspace) void {
    s.crop = false;
    s.sampling = false;
}

// Buttons and keys feed the same reducer. No catalogue or platform callbacks
// occur while mutating the value, so the host observes one complete change.
export fn sg_workspace_send(s: *Workspace, cmd: shortcut.Command) bool {
    return send(s, cmd);
}

fn send(s: *Workspace, cmd: shortcut.Command) bool {
    switch (cmd.action) {
        .grid, .loupe, .develop => s.open(cmd.action),
        .grid_style => s.grid_style = (s.grid_style % 3 + 1) % 3,
        .info => s.info = (s.info % 3 + 1) % 3,
        .full => s.full = !s.full,
        .lights => s.lights = @intCast(@mod(@as(i16, s.lights) + cmd.value, 3)),
        .clipping => s.clipping = !s.clipping,
        .crop, .balance => {
            s.open(.develop);
            s.before = false;
            if (cmd.action == .crop) {
                s.inspector = true;
                s.crop = !s.crop;
                s.sampling = false;
            } else {
                s.sampling = !s.sampling;
                s.crop = false;
            }
        },
        .compare => {
            s.open(.develop);
            s.compare = !s.compare;
            s.before = false;
        },
        .before => {
            s.before = !s.before;
            s.sampling = false;
            s.compare = false;
        },
        .space, .zoom => {
            if (s.single()) {
                s.zoom = !s.zoom;
            } else {
                s.loupe = true;
                s.zoom = cmd.action == .zoom;
            }
        },
        .magnify => {
            if (!s.single() and cmd.value > 0) s.loupe = true;
            s.zoom = cmd.value > 0;
        },
        .panels => {
            const show = !(s.sidebar or s.inspector or (cmd.shift and (s.strip or s.header)));
            s.sidebar = show;
            s.inspector = show;
            if (cmd.shift) {
                s.strip = show;
                s.header = show;
            }
        },
        .escape => {
            if (!s.full and !s.zoom and !s.develop and !s.compare) s.loupe = false;
            s.full = false;
            s.compare = false;
            s.zoom = false;
            sg_end_tools(s);
        },
        .header => s.header = !s.header,
        .strip => s.strip = !s.strip,
        .sidebar => s.sidebar = !s.sidebar,
        .inspector => s.inspector = !s.inspector,
        .toolbar => s.toolbar = !s.toolbar,
        .resize => s.thumbnail = layout.resized(s.thumbnail, cmd.value),
        else => return false,
    }
    return true;
}

export fn sg_mark_selection(s: Workspace) bool {
    return !s.single() and !s.full;
}

const EditGroups = extern struct {
    profile: bool,
    white_balance: bool,
    tone: bool,
    presence: bool,
    curves: bool,
    mixer: bool,
    grading: bool,
    calibration: bool,
    detail: bool,
    lens: bool,
    transform: bool,
    effects: bool,
    crop: bool,
};

// Keep optical corrections and framing specific to each photo unless requested.
export fn sg_standard_edit_groups() EditGroups {
    return .{
        .profile = true,
        .white_balance = true,
        .tone = true,
        .presence = true,
        .curves = true,
        .mixer = true,
        .grading = true,
        .calibration = true,
        .detail = true,
        .lens = false,
        .transform = false,
        .effects = true,
        .crop = false,
    };
}

export fn sg_sync_selection(s: Workspace, active_selected: bool) bool {
    return s.auto_sync and active_selected;
}

const canvas_whites = [_]f64{ 1.0, 0.75, 0.54, 0.35, 0.18, 0.0 };

export fn sg_canvas_shade(preference: i32) i32 {
    return if (preference < 0 or preference >= canvas_whites.len) 2 else preference;
}

export fn sg_canvas_white(state: Workspace, preference: i32) f64 {
    if (state.lights == 1) return 0.09;
    if (state.lights > 1 or state.full) return 0.0;
    if (!state.single()) return 0.074;
    return canvas_whites[@intCast(sg_canvas_shade(preference))];
}

export fn sg_next_rating(rating: i32, step: i32) i32 {
    return std.math.clamp(rating +| step, 0, 5);
}

export fn sg_rotate(turns: i32, step: i32) i32 {
    return @intCast(@mod(@as(i64, turns) + step, 4));
}

export fn sg_neighbor(index: isize, count: isize, delta: isize) isize {
    if (index < 0 or index >= count) return -1;
    const next = index +| delta;
    return if (next < 0 or next >= count) -1 else next;
}

test "one reducer handles button and keyboard module changes" {
    var state = sg_workspace_init();
    try std.testing.expect(send(&state, shortcut.resolve('r', .{})));
    try std.testing.expect(state.develop and state.inspector and state.crop);
    try std.testing.expect(send(&state, .{ .action = .balance }));
    try std.testing.expect(!state.crop and state.sampling);
    try std.testing.expect(send(&state, .{ .action = .grid }));
    try std.testing.expect(sg_mark_selection(state) and !state.sampling);
    try std.testing.expect(send(&state, .{ .action = .full }));
    try std.testing.expect(!sg_mark_selection(state));
    try std.testing.expect(!send(&state, .{ .action = .paste }));
}

test "white balance samples only the edited frame" {
    var state = sg_workspace_init();
    try std.testing.expect(send(&state, shortcut.resolve('w', .{})));
    try std.testing.expect(state.develop and state.sampling);
    try std.testing.expect(send(&state, shortcut.resolve('\\', .{ .develop = true, .single = true })));
    try std.testing.expect(state.before and !state.sampling);
    try std.testing.expect(send(&state, shortcut.resolve('w', .{ .develop = true, .single = true })));
    try std.testing.expect(!state.before and state.sampling);
}

test "panel visibility and photo navigation remain bounded" {
    var state = sg_workspace_init();
    _ = send(&state, .{ .action = .panels, .shift = true });
    try std.testing.expect(!state.sidebar and !state.inspector and !state.strip and !state.header);
    _ = send(&state, .{ .action = .panels });
    try std.testing.expect(state.sidebar and state.inspector and !state.strip);
    try std.testing.expect(sg_neighbor(0, 2, -1) == -1 and sg_neighbor(0, 2, 1) == 1);
    try std.testing.expect(sg_neighbor(1, 2, std.math.maxInt(isize)) == -1);
    try std.testing.expect(sg_next_rating(5, 1) == 5 and sg_rotate(0, -1) == 3);
    state.auto_sync = true;
    try std.testing.expect(!sg_sync_selection(state, false) and sg_sync_selection(state, true));
}

test "canvas shades apply to Develop and Loupe and invalid preferences use medium gray" {
    for ([_]f64{ 1.0, 0.75, 0.54, 0.35, 0.18, 0.0 }, 0..) |white, index| {
        const preference: i32 = @intCast(index);
        try std.testing.expectEqual(preference, sg_canvas_shade(preference));
        try std.testing.expectEqual(white, sg_canvas_white(.{ .develop = true }, preference));
        try std.testing.expectEqual(white, sg_canvas_white(.{ .loupe = true }, preference));
        try std.testing.expectEqual(0.074, sg_canvas_white(.{}, preference));
    }
    for ([_]i32{ std.math.minInt(i32), -1, 6, std.math.maxInt(i32) }) |invalid| {
        try std.testing.expectEqual(2, sg_canvas_shade(invalid));
        try std.testing.expectEqual(0.54, sg_canvas_white(.{ .develop = true }, invalid));
    }
}

test "dimmed lights take precedence over full screen and lights out stays black" {
    try std.testing.expectEqual(0.09, sg_canvas_white(.{ .lights = 1 }, 0));
    try std.testing.expectEqual(0.09, sg_canvas_white(.{ .lights = 1, .full = true }, 5));
    try std.testing.expectEqual(0.0, sg_canvas_white(.{ .develop = true, .lights = 2 }, 0));
    try std.testing.expectEqual(0.0, sg_canvas_white(.{ .loupe = true, .full = true }, 0));
    try std.testing.expectEqual(0.0, sg_canvas_white(.{ .full = true }, 0));
}
