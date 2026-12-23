// SQLite storage behind Sources/Grain/Catalogue.swift. Records are opaque JSON here.
const std = @import("std");
const c = @import("sqlite");

const application_id = 0x5347524E; // SGRN
const photos_schema = "CREATE TABLE IF NOT EXISTS photos(path TEXT PRIMARY KEY, record TEXT NOT NULL)";
const filters_schema = "CREATE TABLE IF NOT EXISTS saved_filters(id INTEGER PRIMARY KEY, record TEXT NOT NULL)";
const project_schema = std.fmt.comptimePrint("PRAGMA application_id = {d}; {s}", .{ application_id, photos_schema });
const open_failure = "Cannot open the Silvergrain catalogue.";

const Error = error{Catalogue};
const Rows = c.sqlite3_stmt;

const Catalogue = struct {
    db: ?*c.sqlite3 = null,
    writer: ?*c.sqlite3_stmt = null,
    version: c_int = 0,
    writing: bool = false,
    message: [*c]const u8 = "",
    owned: [*c]u8 = null,

    fn fail(self: *Catalogue, text: [*:0]const u8) Error {
        c.sqlite3_free(@ptrCast(self.owned));
        self.owned = null;
        self.message = text;
        return error.Catalogue;
    }

    // Copies SQLite's text before cleanup on the same connection can replace it.
    fn sqliteFail(self: *Catalogue) Error {
        const text = c.sqlite3_mprintf("%s", c.sqlite3_errmsg(self.db));
        if (text == null) return self.fail("out of memory");
        c.sqlite3_free(@ptrCast(self.owned));
        self.owned = text;
        self.message = text;
        return error.Catalogue;
    }

    fn exec(self: *Catalogue, sql: [*:0]const u8) Error!void {
        if (c.sqlite3_exec(self.db, sql, null, null, null) != c.SQLITE_OK) return self.sqliteFail();
    }

    fn prepare(self: *Catalogue, sql: [*:0]const u8) Error!*c.sqlite3_stmt {
        var statement: ?*c.sqlite3_stmt = null;
        if (c.sqlite3_prepare_v2(self.db, sql, -1, &statement, null) != c.SQLITE_OK) return self.sqliteFail();
        return statement orelse return self.sqliteFail();
    }

    fn dataVersion(self: *Catalogue) Error!c_int {
        const query = try self.prepare("PRAGMA data_version");
        defer _ = c.sqlite3_finalize(query);
        if (c.sqlite3_step(query) != c.SQLITE_ROW) return self.fail("Cannot read catalogue version.");
        return c.sqlite3_column_int(query, 0);
    }

    // Rejects anything but a writable project before the first statement that could modify it.
    fn validate(self: *Catalogue) Error!void {
        const query = try self.prepare("PRAGMA application_id");
        defer _ = c.sqlite3_finalize(query);
        if (c.sqlite3_step(query) != c.SQLITE_ROW or c.sqlite3_column_int(query, 0) != application_id or
            c.sqlite3_db_readonly(self.db, "main") != 0) return self.fail("Choose a writable Silvergrain project.");
        _ = c.sqlite3_finalize(try self.prepare("SELECT path, record FROM photos LIMIT 0"));
    }

    fn connect(self: *Catalogue, path: [*:0]const u8, project: bool, create: bool) Error!void {
        const creation: c_int = if (create) c.SQLITE_OPEN_CREATE else 0;
        const flags = @as(c_int, c.SQLITE_OPEN_READWRITE) | creation;
        if (c.sqlite3_open_v2(path, &self.db, flags, null) != c.SQLITE_OK) return self.fail(open_failure);
        if (create) {
            try self.exec(if (project) project_schema else photos_schema);
        } else {
            try self.validate();
        }
        try self.exec(filters_schema);
        self.version = try self.dataVersion();
    }

    fn begin(self: *Catalogue, sql: [*:0]const u8) Error!void {
        try self.exec("BEGIN IMMEDIATE");
        self.writing = true;
        errdefer self.rollback();
        // Only commits from *other* connections advance this connection's data_version.
        const version = try self.dataVersion();
        if (version != self.version) return self.fail("The catalogue changed elsewhere. Reopen it before saving.");
        self.writer = try self.prepare(sql);
    }

    fn put(self: *Catalogue, values: []const [*:0]const u8) Error!void {
        const statement = self.writer orelse return self.fail("No catalogue write is active.");
        // Values are bound without copying, so unbind them before the caller's buffers expire.
        defer {
            _ = c.sqlite3_reset(statement);
            _ = c.sqlite3_clear_bindings(statement);
        }
        for (values, 1..) |value, i| {
            if (c.sqlite3_bind_text64(statement, @intCast(i), value, std.mem.len(value), null, c.SQLITE_UTF8) != c.SQLITE_OK)
                return self.sqliteFail();
        }
        if (c.sqlite3_step(statement) != c.SQLITE_DONE) return self.sqliteFail();
    }

    fn finishWriter(self: *Catalogue) void {
        _ = c.sqlite3_finalize(self.writer);
        self.writer = null;
    }

    fn commit(self: *Catalogue) Error!void {
        self.finishWriter();
        errdefer self.rollback();
        try self.exec("COMMIT");
        self.writing = false;
    }

    // Leaves message alone: it describes the failure that caused the rollback.
    fn rollback(self: *Catalogue) void {
        self.finishWriter();
        if (self.writing) _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
        self.writing = false;
    }

    fn next(self: *Catalogue, rows: *Rows, record: *[*c]const u8, length: *usize) Error!bool {
        switch (c.sqlite3_step(rows)) {
            c.SQLITE_DONE => return false,
            c.SQLITE_ROW => {
                const text = c.sqlite3_column_text(rows, 0);
                if (text == null) return self.sqliteFail();
                record.* = text;
                length.* = @intCast(c.sqlite3_column_bytes(rows, 0));
                return true;
            },
            else => return self.sqliteFail(),
        }
    }
};

fn status(result: Error!void) i32 {
    result catch return -1;
    return 0;
}

pub export fn sg_catalogue_open(path: [*:0]const u8, project: bool, create: bool, out: *?*Catalogue) i32 {
    out.* = null;
    // SQLite's allocator keeps this module independent of how libc is linked.
    const memory = c.sqlite3_malloc64(@sizeOf(Catalogue)) orelse return -1;
    const self: *Catalogue = @ptrCast(@alignCast(memory));
    self.* = .{};
    out.* = self;
    return status(self.connect(path, project, create));
}

pub export fn sg_catalogue_close(catalogue: ?*Catalogue) void {
    const self = catalogue orelse return;
    self.rollback();
    _ = c.sqlite3_close(self.db);
    c.sqlite3_free(@ptrCast(self.owned));
    c.sqlite3_free(@ptrCast(self));
}

pub export fn sg_catalogue_error(catalogue: ?*const Catalogue) [*c]const u8 {
    const self = catalogue orelse return open_failure;
    return self.message;
}

pub export fn sg_catalogue_query_photos(self: *Catalogue) ?*Rows {
    return self.prepare("SELECT record FROM photos ORDER BY rowid") catch null;
}

pub export fn sg_catalogue_query_filters(self: *Catalogue) ?*Rows {
    return self.prepare("SELECT record FROM saved_filters WHERE id = 1") catch null;
}

pub export fn sg_catalogue_next(self: *Catalogue, rows: *Rows, record: *[*c]const u8, length: *usize) i32 {
    const found = self.next(rows, record, length) catch return -1;
    return if (found) 1 else 0;
}

pub export fn sg_catalogue_rows_close(rows: ?*Rows) void {
    _ = c.sqlite3_finalize(rows);
}

pub export fn sg_catalogue_begin_photos(self: *Catalogue) i32 {
    return status(self.begin(
        \\INSERT INTO photos(path,record) VALUES(?,?)
        \\ON CONFLICT(path) DO UPDATE SET record=excluded.record
    ));
}

// Never upsert a move. A collision or a missing source invalidates the entire
// group of versions. Updating in place also preserves the original import order.
pub export fn sg_catalogue_begin_relink(self: *Catalogue) i32 {
    // Replace only the file URL, including when a newer build has stored
    // extra keys the current Swift model does not decode.
    return status(self.begin(
        \\UPDATE OR ABORT photos SET path=?, record=json_replace(record,'$.url',?)
        \\WHERE path=? AND json_type(record,'$.url')='text'
    ));
}

pub export fn sg_catalogue_relink_photo(self: *Catalogue, old: [*:0]const u8, new: [*:0]const u8, url: [*:0]const u8) i32 {
    self.put(&.{ new, url, old }) catch return -1;
    if (c.sqlite3_changes(self.db) != 1) return status(self.fail("The original is no longer in this catalogue."));
    return 0;
}

pub export fn sg_catalogue_begin_filters(self: *Catalogue) i32 {
    return status(self.begin("INSERT OR REPLACE INTO saved_filters(id,record) VALUES(1,?)"));
}

pub export fn sg_catalogue_put_photo(self: *Catalogue, path: [*:0]const u8, record: [*:0]const u8) i32 {
    return status(self.put(&.{ path, record }));
}

pub export fn sg_catalogue_put_filters(self: *Catalogue, record: [*:0]const u8) i32 {
    return status(self.put(&.{record}));
}

pub export fn sg_catalogue_commit(self: *Catalogue) i32 {
    return status(self.commit());
}

pub export fn sg_catalogue_rollback(self: *Catalogue) void {
    self.rollback();
}

const testing = std.testing;

fn testOpen(path: [*:0]const u8, project: bool, create: bool) !*Catalogue {
    var handle: ?*Catalogue = null;
    if (sg_catalogue_open(path, project, create, &handle) != 0) {
        sg_catalogue_close(handle);
        return error.OpenFailed;
    }
    return handle.?;
}

fn testPath(tmp: *std.testing.TmpDir, name: []const u8) ![:0]u8 {
    var root: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &root);
    return std.fs.path.joinZ(testing.allocator, &.{ root[0..length], name });
}

fn expectRecords(rows: ?*Rows, self: *Catalogue, expected: []const []const u8) !void {
    const query = rows orelse return error.QueryFailed;
    defer sg_catalogue_rows_close(query);
    var record: [*c]const u8 = null;
    var length: usize = 0;
    for (expected) |value| {
        try testing.expectEqual(1, sg_catalogue_next(self, query, &record, &length));
        try testing.expectEqualStrings(value, record[0..length]);
    }
    try testing.expectEqual(0, sg_catalogue_next(self, query, &record, &length));
}

fn expectMessage(expected: []const u8, self: ?*Catalogue) !void {
    try testing.expectEqualStrings(expected, std.mem.span(sg_catalogue_error(self)));
}

test "records round trip in insertion order and updates keep their place" {
    const self = try testOpen(":memory:", false, true);
    defer sg_catalogue_close(self);
    try expectRecords(sg_catalogue_query_filters(self), self, &.{});
    try testing.expectEqual(0, sg_catalogue_begin_photos(self));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/b", "one"));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/a", "two"));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/b", "caf\u{e9}"));
    try testing.expectEqual(0, sg_catalogue_commit(self));
    try expectRecords(sg_catalogue_query_photos(self), self, &.{ "caf\u{e9}", "two" });
    for ([_][*:0]const u8{ "[]", "[1]" }) |value| {
        try testing.expectEqual(0, sg_catalogue_begin_filters(self));
        try testing.expectEqual(0, sg_catalogue_put_filters(self, value));
        try testing.expectEqual(0, sg_catalogue_commit(self));
    }
    try expectRecords(sg_catalogue_query_filters(self), self, &.{"[1]"});
}

test "relink rejects stale keys and conflicts without losing versions or changing order" {
    const self = try testOpen(":memory:", false, true);
    defer sg_catalogue_close(self);
    try testing.expectEqual(0, sg_catalogue_begin_photos(self));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/a", "{\"url\":\"master\",\"extra\":1}"));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/b", "{\"url\":\"other\",\"extra\":1}"));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "v:/a", "{\"url\":\"copy\",\"extra\":1}"));
    try testing.expectEqual(0, sg_catalogue_commit(self));
    try testing.expectEqual(0, sg_catalogue_begin_relink(self));
    try testing.expectEqual(-1, sg_catalogue_relink_photo(self, "/gone", "/new", "missing"));
    sg_catalogue_rollback(self);
    try testing.expectEqual(0, sg_catalogue_begin_relink(self));
    try testing.expectEqual(0, sg_catalogue_relink_photo(self, "/a", "/new", "moved"));
    try testing.expectEqual(-1, sg_catalogue_relink_photo(self, "v:/a", "/b", "conflict"));
    sg_catalogue_rollback(self);
    try expectRecords(sg_catalogue_query_photos(self), self, &.{ "{\"url\":\"master\",\"extra\":1}", "{\"url\":\"other\",\"extra\":1}", "{\"url\":\"copy\",\"extra\":1}" });
    try testing.expectEqual(0, sg_catalogue_begin_relink(self));
    try testing.expectEqual(0, sg_catalogue_relink_photo(self, "/a", "/new", "moved"));
    try testing.expectEqual(0, sg_catalogue_relink_photo(self, "v:/a", "v:/new", "edited"));
    try testing.expectEqual(0, sg_catalogue_commit(self));
    try expectRecords(sg_catalogue_query_photos(self), self, &.{ "{\"url\":\"moved\",\"extra\":1}", "{\"url\":\"other\",\"extra\":1}", "{\"url\":\"edited\",\"extra\":1}" });
}

test "rollback discards the write, keeps the message and allows another write" {
    const self = try testOpen(":memory:", false, true);
    defer sg_catalogue_close(self);
    try testing.expectEqual(-1, sg_catalogue_put_photo(self, "/a", "one"));
    try testing.expectEqual(0, sg_catalogue_begin_photos(self));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/a", "one"));
    // The photo statement has no record bound, which the schema rejects.
    try testing.expectEqual(-1, sg_catalogue_put_filters(self, "/b"));
    sg_catalogue_rollback(self);
    sg_catalogue_rollback(self);
    try expectMessage("NOT NULL constraint failed: photos.record", self);
    try expectRecords(sg_catalogue_query_photos(self), self, &.{});
    try testing.expectEqual(0, sg_catalogue_begin_photos(self));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/a", "two"));
    try testing.expectEqual(0, sg_catalogue_commit(self));
    try expectRecords(sg_catalogue_query_photos(self), self, &.{"two"});
}

test "a commit from another connection blocks later writes" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try testPath(&tmp, "shared");
    defer testing.allocator.free(path);
    const first = try testOpen(path, true, true);
    defer sg_catalogue_close(first);
    const second = try testOpen(path, true, false);
    defer sg_catalogue_close(second);
    // A connection's own commits never block it.
    for ([_][*:0]const u8{ "one", "two" }) |value| {
        try testing.expectEqual(0, sg_catalogue_begin_photos(second));
        try testing.expectEqual(0, sg_catalogue_put_photo(second, "/a", value));
        try testing.expectEqual(0, sg_catalogue_commit(second));
    }
    try testing.expectEqual(-1, sg_catalogue_begin_photos(first));
    try expectMessage("The catalogue changed elsewhere. Reopen it before saving.", first);
    // The rejected write released its lock.
    try testing.expectEqual(0, sg_catalogue_begin_filters(second));
    sg_catalogue_rollback(second);
    try expectRecords(sg_catalogue_query_photos(first), first, &.{"two"});
}

test "opening a project never creates or modifies another file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const missing = try testPath(&tmp, "missing");
    defer testing.allocator.free(missing);
    var handle: ?*Catalogue = null;
    try testing.expectEqual(-1, sg_catalogue_open(missing, true, false, &handle));
    try expectMessage(open_failure, handle);
    sg_catalogue_close(handle);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "missing", .{}));

    const foreign = try testPath(&tmp, "foreign");
    defer testing.allocator.free(foreign);
    var db: ?*c.sqlite3 = null;
    defer _ = c.sqlite3_close(db);
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(foreign.ptr, &db));
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, photos_schema, null, null, null));
    try testing.expectEqual(-1, sg_catalogue_open(foreign, true, false, &handle));
    try expectMessage("Choose a writable Silvergrain project.", handle);
    sg_catalogue_close(handle);
    try testing.expectEqual(c.SQLITE_ERROR, c.sqlite3_exec(db, "SELECT 1 FROM saved_filters", null, null, null));
}
