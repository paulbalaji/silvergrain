const std = @import("std");

const Status = enum(u8) {
    online = 0,
    matched = 1,
    ambiguous = 2,
    missing = 3,
    occupied = 4,
    unreadable = 5,
};

const Source = extern struct {
    group: usize,
    online: bool = false,
    unreadable: bool = false,
    status: Status = .missing,
};

const Group = extern struct {
    candidates: usize,
    claimants: usize = 0,
    occupied: bool = false,

    fn decision(self: Group) Status {
        if (self.candidates == 0) return .missing;
        if (self.candidates != 1 or self.claimants != 1) return .ambiguous;
        if (self.occupied) return .occupied;
        return .matched;
    }
};

// Count claims first so selection order never picks a winner. Only unavailable
// originals participate. Identical bytes at other online paths are harmless.
pub export fn sg_recovery_plan(sources: ?[*]Source, count: usize, groups: ?[*]Group, group_count: usize) bool {
    if (count == 0) return true;
    if (sources == null or groups == null or group_count == 0) return false;
    const rows = sources.?[0..count];
    const index = groups.?[0..group_count];
    for (index) |*group| group.claimants = 0;
    for (rows) |source| {
        if (source.group >= group_count) return false;
        if (!source.online and !source.unreadable) index[source.group].claimants += 1;
    }
    for (rows) |*source| {
        source.status = if (source.unreadable) .unreadable else if (source.online) .online else index[source.group].decision();
    }
    return true;
}

test "one free replacement survives online and unreadable copies of the same content" {
    var groups = [_]Group{.{ .candidates = 1 }};
    var rows = [_]Source{ .{ .group = 0, .online = true }, .{ .group = 0 }, .{ .group = 0, .unreadable = true } };
    try std.testing.expect(sg_recovery_plan(&rows, rows.len, &groups, groups.len));
    try std.testing.expectEqual(Status.online, rows[0].status);
    try std.testing.expectEqual(Status.matched, rows[1].status);
    try std.testing.expectEqual(Status.unreadable, rows[2].status);
    rows[0].online = false;
    try std.testing.expect(sg_recovery_plan(&rows, rows.len, &groups, groups.len));
    try std.testing.expectEqual(Status.ambiguous, rows[0].status);
    try std.testing.expectEqual(Status.ambiguous, rows[1].status);
}

test "occupied, duplicate and absent files cannot be proposed" {
    var groups = [_]Group{ .{ .candidates = 1, .occupied = true }, .{ .candidates = 2 }, .{ .candidates = 0 } };
    var rows = [_]Source{ .{ .group = 2 }, .{ .group = 1 }, .{ .group = 0 } };
    try std.testing.expect(sg_recovery_plan(&rows, rows.len, &groups, groups.len));
    try std.testing.expectEqual(Status.missing, rows[0].status);
    try std.testing.expectEqual(Status.ambiguous, rows[1].status);
    try std.testing.expectEqual(Status.occupied, rows[2].status);
}

test "empty recovery works and invalid group indices fail" {
    try std.testing.expect(sg_recovery_plan(null, 0, null, 0));
    var groups = [_]Group{.{ .candidates = 1 }};
    var rows = [_]Source{.{ .group = 1 }};
    try std.testing.expect(!sg_recovery_plan(&rows, rows.len, &groups, groups.len));
    try std.testing.expect(!sg_recovery_plan(null, 1, &groups, groups.len));
}
