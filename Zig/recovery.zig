const std = @import("std");

const Discovery = enum(u8) { skip, settle, compare, add, move };

// Existing paths belong to the original audit, even if their bytes changed.
pub export fn sg_discovery_file(known: bool, placeholder: bool, empty: bool, stable: bool, known_format: bool) Discovery {
    if (known or placeholder or empty) return .skip;
    if (!stable) return .settle;
    return if (known_format) .compare else .add;
}

// The new file already matches this master's expected digest and format.
// A second copy beside an online original is an independent import choice.
pub export fn sg_discovery_source(missing: bool, placeholder: bool, same_digest: bool) Discovery {
    if (placeholder) return .skip;
    return if (missing or !same_digest) .move else .add;
}

test "discovery waits for stable local bytes and separates recovery from additions" {
    try std.testing.expectEqual(Discovery.skip, sg_discovery_file(true, false, false, true, true));
    try std.testing.expectEqual(Discovery.skip, sg_discovery_file(false, true, false, true, true));
    try std.testing.expectEqual(Discovery.skip, sg_discovery_file(false, false, true, true, true));
    try std.testing.expectEqual(Discovery.settle, sg_discovery_file(false, false, false, false, true));
    try std.testing.expectEqual(Discovery.compare, sg_discovery_file(false, false, false, true, true));
    try std.testing.expectEqual(Discovery.add, sg_discovery_file(false, false, false, true, false));
    try std.testing.expectEqual(Discovery.move, sg_discovery_source(true, false, false));
    try std.testing.expectEqual(Discovery.move, sg_discovery_source(false, false, false));
    try std.testing.expectEqual(Discovery.add, sg_discovery_source(false, false, true));
    try std.testing.expectEqual(Discovery.skip, sg_discovery_source(false, true, false));
}

const OriginalAction = enum(u8) { offline = 0, hash = 1, available = 2, changed = 3 };

// Never hydrate a cloud placeholder just to display a badge. A full check
// bypasses both positive and negative stamp hits for resident originals.
pub export fn sg_check_original(placeholder: bool, force: bool, cached: bool, matches: bool) OriginalAction {
    if (placeholder) return .offline;
    if (force or !cached) return .hash;
    return if (matches) .available else .changed;
}

test "original status respects placeholders, changed contents and forced verification" {
    try std.testing.expectEqual(OriginalAction.offline, sg_check_original(true, true, true, true));
    try std.testing.expectEqual(OriginalAction.hash, sg_check_original(false, false, false, false));
    for ([_]bool{ true, false }) |matches| {
        try std.testing.expectEqual(OriginalAction.hash, sg_check_original(false, true, true, matches));
    }
    try std.testing.expectEqual(OriginalAction.available, sg_check_original(false, false, true, true));
    try std.testing.expectEqual(OriginalAction.changed, sg_check_original(false, false, true, false));
}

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

// Only the first successful review opts in by default. A retry must never
// turn an unchecked, new or changed proposal into an approved move.
pub export fn sg_recovery_checked(initial: bool, verified: bool, was_checked: bool, same_digest: bool, same_destination: bool) bool {
    return verified and (initial or (was_checked and same_digest and same_destination));
}

test "review checks verified moves once and carries forward only unchanged approvals" {
    try std.testing.expect(sg_recovery_checked(true, true, false, false, false));
    try std.testing.expect(!sg_recovery_checked(true, false, false, false, false));
    try std.testing.expect(sg_recovery_checked(false, true, true, true, true));
    try std.testing.expect(!sg_recovery_checked(false, false, true, true, true));
    try std.testing.expect(!sg_recovery_checked(false, true, false, true, true));
    try std.testing.expect(!sg_recovery_checked(false, true, true, false, true));
    try std.testing.expect(!sg_recovery_checked(false, true, true, true, false));
    try std.testing.expect(!sg_recovery_checked(false, true, false, false, false));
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
