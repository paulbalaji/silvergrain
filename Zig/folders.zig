const std = @import("std");
const mem = std.mem;

const Input = extern struct {
    offset: usize,
    length: usize,
    direct: usize,

    fn path(self: Input, bytes: []const u8) []const u8 {
        return bytes[self.offset..][0..self.length];
    }
};

const Node = extern struct {
    offset: usize,
    length: usize,
    direct: usize,
    total: usize,
    depth: usize,
    parent: isize,
    end: usize,
};

fn valid(path: []const u8) bool {
    if (path.len == 0 or path[0] != '/' or !std.unicode.utf8ValidateSlice(path)) return false;
    if (path.len == 1) return true;
    var iter = mem.splitScalar(u8, path[1..], '/');
    while (iter.next()) |part| {
        if (part.len == 0 or mem.eql(u8, part, ".") or mem.eql(u8, part, "..") or
            mem.findScalar(u8, part, 0) != null) return false;
    }
    return true;
}

pub export fn sg_folder_contains(root: [*:0]const u8, candidate: [*:0]const u8) bool {
    const folder = mem.span(root);
    const path = mem.span(candidate);
    return folder.len > 1 and path.len > folder.len and path[folder.len] == '/' and
        mem.startsWith(u8, path, folder) and valid(folder) and valid(path);
}

test "match whole folders without crossing siblings, volumes or dot components" {
    const root = "/Volumes/A/Shoot";
    try std.testing.expect(sg_folder_contains(root, root ++ "/Night/1.dng"));
    try std.testing.expect(!sg_folder_contains(root, root));
    try std.testing.expect(!sg_folder_contains(root, root ++ "out/1.dng"));
    try std.testing.expect(!sg_folder_contains(root, "/Volumes/B/Shoot/1.dng"));
    try std.testing.expect(!sg_folder_contains(root, root ++ "/../1.dng"));
    try std.testing.expect(!sg_folder_contains("/", "/1.dng"));
}

// Return the byte length of the deepest shared directory. A slash sorts
// before any filename byte, keeping e.g. /A/x next to /A and before /A-1.
fn common(a: []const u8, b: []const u8) ?usize {
    var shared: usize = 1;
    for (0..@min(a.len, b.len)) |i| {
        if (a[i] != b[i]) {
            if (b[i] == '/' or (a[i] != '/' and a[i] > b[i])) return null;
            return shared;
        }
        if (i > 0 and a[i] == '/') shared = i;
    }
    if (a.len >= b.len) return null;
    return if (b[a.len] == '/') a.len else shared;
}

fn childEnd(path: []const u8, parent: usize) usize {
    if (parent == path.len) return parent;
    return mem.findScalarPos(u8, path, if (parent == 1) 1 else parent + 1, '/') orelse path.len;
}

// Split home directories below /Users/<name> and volumes below /Volumes.
// A directly catalogued ancestor always wins, even for the filesystem root.
fn branch(path: []const u8) usize {
    if (mem.startsWith(u8, path, "/Volumes/")) return childEnd(path, "/Volumes".len);
    if (mem.startsWith(u8, path, "/Users/")) return childEnd(path, childEnd(path, "/Users".len));
    return childEnd(path, 1);
}

// Parent links in the output double as the stack. Close each subtree once,
// adding its total to the parent and recording its exclusive preorder limit.
const Tree = struct {
    nodes: ?[]Node,
    used: usize = 0,
    parent: isize = -1,

    fn close(self: *Tree, keep: usize) void {
        const nodes = self.nodes orelse return;
        while (self.parent >= 0) {
            const node = &nodes[@intCast(self.parent)];
            if (node.length <= keep) break;
            node.end = self.used;
            self.parent = node.parent;
            if (self.parent >= 0) nodes[@intCast(self.parent)].total += node.total;
        }
    }

    fn append(self: *Tree, dir: Input, length: usize) bool {
        if (self.used == std.math.maxInt(isize)) return false;
        if (self.nodes) |nodes| {
            if (self.used >= nodes.len) return false;
            const direct = if (dir.length == length) dir.direct else 0;
            nodes[self.used] = .{
                .offset = dir.offset,
                .length = length,
                .direct = direct,
                .total = direct,
                .depth = if (self.parent < 0) 0 else nodes[@intCast(self.parent)].depth + 1,
                .parent = self.parent,
                .end = 0,
            };
            self.parent = @intCast(self.used);
        }
        self.used += 1;
        return true;
    }
};

pub export fn sg_folder_tree(raw: ?[*]const u8, byte_count: usize, input: ?[*]const Input, count: usize, output: ?[*]Node, capacity: usize) isize {
    if (output == null and capacity != 0) return -1;
    if (count == 0) return 0;
    if (raw == null or input == null) return -1;
    const bytes = raw.?[0..byte_count];
    const dirs = input.?[0..count];
    var tree = Tree{ .nodes = if (output) |ptr| ptr[0..capacity] else null };
    var total: usize = 0;
    for (dirs, 0..) |dir, i| {
        if (dir.offset > byte_count or dir.length > byte_count - dir.offset) return -1;
        if (dir.direct > std.math.maxInt(isize) - total) return -1;
        total += dir.direct;
        if (!valid(dir.path(bytes))) return -1;
        if (i != 0 and common(dirs[i - 1].path(bytes), dir.path(bytes)) == null) return -1;
    }

    var start: usize = 0;
    while (start < dirs.len) {
        const first = dirs[start].path(bytes);
        const base = branch(first);
        var end = start + 1;
        while (end < dirs.len and common(first, dirs[end].path(bytes)).? >= base) end += 1;
        // Show the first branch point or direct ancestor. Keep the volume
        // name for orientation even when it contains a single deep shoot.
        const root = if (mem.startsWith(u8, first, "/Volumes/")) base else if (end == start + 1) first.len else common(first, dirs[end - 1].path(bytes)).?;
        if (!tree.append(dirs[start], root)) return -1;
        for (start..end) |i| {
            const path = dirs[i].path(bytes);
            var prefix = if (i == start) root else common(dirs[i - 1].path(bytes), path).?;
            tree.close(prefix);
            while (prefix < path.len) {
                prefix = childEnd(path, prefix);
                if (!tree.append(dirs[i], prefix)) return -1;
            }
        }
        tree.close(0);
        start = end;
    }
    return @intCast(tree.used);
}

const testing = std.testing;
const Entry = struct { []const u8, usize };
// Path, direct, subtree total, depth, parent, exclusive end.
const Expected = struct { []const u8, usize, usize, usize, isize, usize };

fn check(entries: []const Entry, expected: []const Expected) !void {
    var bytes: [1024]u8 = undefined;
    var dirs: [16]Input = undefined;
    var n: usize = 0;
    for (entries, 0..) |entry, i| {
        const path, const direct = entry;
        @memcpy(bytes[n..][0..path.len], path);
        dirs[i] = .{ .offset = n, .length = path.len, .direct = direct };
        n += path.len;
    }
    var nodes: [32]Node = undefined;
    const count: isize = @intCast(expected.len);
    try testing.expectEqual(count, sg_folder_tree(&bytes, n, &dirs, entries.len, null, 0));
    try testing.expectEqual(-1, sg_folder_tree(&bytes, n, &dirs, entries.len, &nodes, expected.len - 1));
    try testing.expectEqual(count, sg_folder_tree(&bytes, n, &dirs, entries.len, &nodes, expected.len));
    for (expected, nodes[0..expected.len]) |row, node| {
        const path, const direct, const total, const depth, const parent, const end = row;
        try testing.expectEqualStrings(path, bytes[node.offset..][0..node.length]);
        try testing.expectEqual(direct, node.direct);
        try testing.expectEqual(total, node.total);
        try testing.expectEqual(depth, node.depth);
        try testing.expectEqual(parent, node.parent);
        try testing.expectEqual(end, node.end);
    }
}

test "home branches suppress scaffolding and retain intermediate levels and direct counts" {
    try check(&.{
        .{ "/Users/test/Downloads/Frame", 1 },
        .{ "/Users/test/Pictures/2026/A/RAW", 3 },
        .{ "/Users/test/Pictures/2026/B", 2 },
        .{ "/Users/test/Pictures/2026/B/01", 1 },
        .{ "/Users/test/Pictures/2026/B-1", 5 },
    }, &.{
        .{ "/Users/test/Downloads/Frame", 1, 1, 0, -1, 1 },
        .{ "/Users/test/Pictures/2026", 0, 11, 0, -1, 7 },
        .{ "/Users/test/Pictures/2026/A", 0, 3, 1, 1, 4 },
        .{ "/Users/test/Pictures/2026/A/RAW", 3, 3, 2, 2, 4 },
        .{ "/Users/test/Pictures/2026/B", 2, 3, 1, 1, 6 },
        .{ "/Users/test/Pictures/2026/B/01", 1, 1, 2, 4, 6 },
        .{ "/Users/test/Pictures/2026/B-1", 5, 5, 1, 1, 7 },
    });
}

test "volume roots and UTF-8 paths remain distinct across sibling boundaries" {
    try check(&.{
        .{ "/Volumes/Archive/2025/東京", 10 },
        .{ "/Volumes/Archiver", 4 },
        .{ "/Été", 5 },
    }, &.{
        .{ "/Volumes/Archive", 0, 10, 0, -1, 3 },
        .{ "/Volumes/Archive/2025", 0, 10, 1, 0, 3 },
        .{ "/Volumes/Archive/2025/東京", 10, 10, 2, 1, 3 },
        .{ "/Volumes/Archiver", 4, 4, 0, -1, 4 },
        .{ "/Été", 5, 5, 0, -1, 5 },
    });
}

test "directly catalogued ancestors including root stay selectable" {
    try check(&.{ .{ "/", 1 }, .{ "/a/b", 2 }, .{ "/abc", 3 } }, &.{
        .{ "/", 1, 6, 0, -1, 4 },
        .{ "/a", 0, 2, 1, 0, 3 },
        .{ "/a/b", 2, 2, 2, 1, 3 },
        .{ "/abc", 3, 3, 1, 0, 4 },
    });
    try check(&.{ .{ "/Users/test", 7 }, .{ "/Users/test/RAW", 4 } }, &.{
        .{ "/Users/test", 7, 11, 0, -1, 2 },
        .{ "/Users/test/RAW", 4, 4, 1, 0, 2 },
    });
}

test "empty trees, invalid paths, byte spans, count overflow and order violations" {
    try testing.expectEqual(0, sg_folder_tree(null, 0, null, 0, null, 0));
    for ([_][]const u8{ "", "relative", "/a//b", "/x/", "/x/.", "/../x", "/x\x00", "/\xff" }) |path| {
        const dirs = [_]Input{.{ .offset = 0, .length = path.len, .direct = 1 }};
        try testing.expectEqual(-1, sg_folder_tree(path.ptr, path.len, &dirs, 1, null, 0));
    }
    const data = "/a-/a/b";
    var dirs = [_]Input{
        .{ .offset = 0, .length = 3, .direct = 1 },
        .{ .offset = 3, .length = 4, .direct = 1 },
    };
    try testing.expectEqual(-1, sg_folder_tree(data, data.len, &dirs, 2, null, 0));
    dirs[0].length = 2;
    try testing.expectEqual(-1, sg_folder_tree(data, data.len - 1, &dirs, 2, null, 0));
    dirs[0].direct = std.math.maxInt(isize);
    try testing.expectEqual(-1, sg_folder_tree(data, data.len, &dirs, 2, null, 0));
    dirs[0] = dirs[1];
    try testing.expectEqual(-1, sg_folder_tree(data, data.len, &dirs, 2, null, 0));
}
