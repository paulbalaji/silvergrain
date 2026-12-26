// SQLite storage behind Sources/Grain/Catalogue.swift. Records are opaque JSON
// here, except for the file URL and $.rendering. An older build replaces the
// whole record when it saves a photo and drops keys it does not know. It never
// touches the rendering column, so that copy is the one to trust.
const std = @import("std");
const c = @import("sqlite.zig");

const application_id = 0x5347524E; // SGRN
const photos_schema = "CREATE TABLE IF NOT EXISTS photos(path TEXT PRIMARY KEY, record TEXT NOT NULL, rendering TEXT)";
const filters_schema = "CREATE TABLE IF NOT EXISTS saved_filters(id INTEGER PRIMARY KEY, record TEXT NOT NULL)";
const metadata_schema = "CREATE TABLE IF NOT EXISTS catalogue_metadata(key TEXT PRIMARY KEY, record TEXT NOT NULL)";
const settings_schema = filters_schema ++ ";" ++ metadata_schema;
const save_folders =
    \\INSERT INTO catalogue_metadata(key,record) VALUES('tracked_folders',?)
    \\ON CONFLICT(key) DO UPDATE SET record=excluded.record
;
const project_schema = std.fmt.comptimePrint("PRAGMA application_id = {d}; {s}", .{ application_id, photos_schema });
const newer_failure = "A newer version of Silvergrain updated this catalogue. Open it with that version.";
const open_failure = "Cannot open the Silvergrain catalogue.";

const Error = error{Catalogue};
const Rows = c.sqlite3_stmt;

const Catalogue = struct {
    db: ?*c.sqlite3 = null,
    writer: ?*c.sqlite3_stmt = null,
    version: c_int = 0,
    newest: i64,
    writing: enum { none, normal, relink } = .none,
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

    fn hasRendering(self: *Catalogue) Error!bool {
        const query = try self.prepare("SELECT 1 FROM pragma_table_info('photos') WHERE name='rendering'");
        defer _ = c.sqlite3_finalize(query);
        return switch (c.sqlite3_step(query)) {
            c.SQLITE_ROW => true,
            c.SQLITE_DONE => false,
            else => self.sqliteFail(),
        };
    }

    // Changes the table definition only. No photo record is rewritten.
    fn addRendering(self: *Catalogue) Error!void {
        if (try self.hasRendering()) return;
        if (c.sqlite3_db_readonly(self.db, "main") != 0)
            return self.fail("This catalogue is read-only. Make it writable to open it.");
        try self.exec("BEGIN IMMEDIATE");
        self.writing = .normal;
        errdefer self.rollback();
        // Another instance may have added it while this one waited for the lock.
        if (!try self.hasRendering()) try self.exec("ALTER TABLE photos ADD COLUMN rendering TEXT");
        try self.commit();
    }

    // A newer build can save edits that this one would drop. Leave its catalogue alone.
    fn refuseNewer(self: *Catalogue) Error!void {
        if (!try self.hasRendering()) return;
        const query = try self.prepare("SELECT 1 FROM photos WHERE json_extract(rendering,'$.version') > ? LIMIT 1");
        defer _ = c.sqlite3_finalize(query);
        if (c.sqlite3_bind_int64(query, 1, self.newest) != c.SQLITE_OK) return self.sqliteFail();
        switch (c.sqlite3_step(query)) {
            c.SQLITE_ROW => return self.fail(newer_failure),
            c.SQLITE_DONE => {},
            else => return self.sqliteFail(),
        }
    }

    fn connect(self: *Catalogue, path: [*:0]const u8, project: bool, create: bool) Error!void {
        const creation: c_int = if (create) c.SQLITE_OPEN_CREATE else 0;
        const flags = @as(c_int, c.SQLITE_OPEN_READWRITE) | creation;
        if (c.sqlite3_open_v2(path, &self.db, flags, null) != c.SQLITE_OK) return self.fail(open_failure);
        // Two instances can open the same catalogue at once. Saves still fail straight away.
        _ = c.sqlite3_busy_timeout(self.db, 5000);
        defer _ = c.sqlite3_busy_timeout(self.db, 0);
        if (!create) try self.validate();
        // Before anything below can write.
        try self.refuseNewer();
        if (create) try self.exec(if (project) project_schema else photos_schema);
        try self.exec(settings_schema);
        try self.addRendering();
        self.version = try self.dataVersion();
    }

    fn begin(self: *Catalogue, sql: [*:0]const u8) Error!void {
        try self.exec("BEGIN IMMEDIATE");
        self.writing = .normal;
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

    fn relinkFolders(self: *Catalogue, record: [*:0]const u8) Error!void {
        if (self.writing != .relink or c.sqlite3_get_autocommit(self.db) != 0)
            return self.fail("No folder relink is active.");
        errdefer self.rollback();
        // Switch statements under the existing write lock. A root may have
        // no photos, so the photo statement may never have been stepped.
        self.finishWriter();
        self.writing = .normal;
        self.writer = try self.prepare(save_folders);
        defer self.finishWriter();
        try self.put(&.{record});
        if (c.sqlite3_changes(self.db) != 1) return self.fail("Could not update the tracked folders.");
    }

    fn commit(self: *Catalogue) Error!void {
        self.finishWriter();
        errdefer self.rollback();
        try self.exec("COMMIT");
        self.writing = .none;
    }

    // Leaves message alone: it describes the failure that caused the rollback.
    fn rollback(self: *Catalogue) void {
        self.finishWriter();
        if (self.writing != .none) _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
        self.writing = .none;
    }

    fn next(self: *Catalogue, rows: *Rows, record: *[*c]const u8, length: *usize) Error!bool {
        switch (c.sqlite3_step(rows)) {
            c.SQLITE_DONE => return false,
            c.SQLITE_ROW => {
                // Only the photo query has this column.
                if (c.sqlite3_column_int(rows, 2) != 0) return self.fail(newer_failure);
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

pub export fn sg_catalogue_open(path: [*:0]const u8, project: bool, create: bool, newest: i64, out: *?*Catalogue) i32 {
    out.* = null;
    // SQLite's allocator keeps this module independent of how libc is linked.
    const memory = c.sqlite3_malloc64(@sizeOf(Catalogue)) orelse return -1;
    const self: *Catalogue = @ptrCast(@alignCast(memory));
    self.* = .{ .newest = newest };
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

fn scalarEquals(db: ?*c.sqlite3, sql: [*:0]const u8, expected: []const u8) bool {
    var statement: ?*Rows = null;
    if (c.sqlite3_prepare_v2(db, sql, -1, &statement, null) != c.SQLITE_OK) return false;
    defer _ = c.sqlite3_finalize(statement);
    if (c.sqlite3_step(statement) != c.SQLITE_ROW) return false;
    const text = c.sqlite3_column_text(statement, 0);
    return text != null and std.mem.eql(u8, std.mem.span(text), expected) and c.sqlite3_step(statement) == c.SQLITE_DONE;
}

pub export fn sg_catalogue_backup(source: ?[*:0]const u8, project: bool, temporary: ?[*:0]const u8) i32 {
    const path = source orelse return -1;
    const temp = temporary orelse return -1;
    if (path[0] == 0 or temp[0] == 0) return -1;
    // Swift exclusively reserves this file. SQLite reports one-byte files as empty.
    var info: std.c.Stat = undefined;
    if (std.c.stat(temp, &info) != 0 or !std.c.S.ISREG(info.mode) or info.size != 0) return -1;
    var src: ?*c.sqlite3 = null;
    defer _ = c.sqlite3_close(src);
    if (c.sqlite3_open_v2(path, &src, c.SQLITE_OPEN_READONLY, null) != c.SQLITE_OK) return -1;
    // Pin the same committed snapshot for schema validation and the copy.
    if (c.sqlite3_exec(src, "BEGIN; SELECT rowid FROM photos LIMIT 0", null, null, null) != c.SQLITE_OK or
        !scalarEquals(src, "PRAGMA application_id", if (project) std.fmt.comptimePrint("{d}", .{application_id}) else "0") or
        !scalarEquals(src,
            \\SELECT EXISTS(SELECT 1 FROM pragma_table_info('photos') WHERE name='path' AND type='TEXT' AND pk=1)
            \\   AND EXISTS(SELECT 1 FROM pragma_table_info('photos') WHERE name='record' AND type='TEXT' AND pk=0)
            \\   AND NOT EXISTS(SELECT 1 FROM pragma_table_info('photos') WHERE pk>1)
            \\   AND (NOT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='saved_filters')
            \\       OR (EXISTS(SELECT 1 FROM pragma_table_info('saved_filters') WHERE name='id' AND type='INTEGER' AND pk=1)
            \\       AND EXISTS(SELECT 1 FROM pragma_table_info('saved_filters') WHERE name='record' AND type='TEXT' AND pk=0)
            \\       AND NOT EXISTS(SELECT 1 FROM pragma_table_info('saved_filters') WHERE pk>1)))
            \\   AND (NOT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='catalogue_metadata')
            \\       OR (EXISTS(SELECT 1 FROM pragma_table_info('catalogue_metadata') WHERE name='key' AND type='TEXT' AND pk=1)
            \\       AND EXISTS(SELECT 1 FROM pragma_table_info('catalogue_metadata') WHERE name='record' AND type='TEXT' AND pk=0)
            \\       AND NOT EXISTS(SELECT 1 FROM pragma_table_info('catalogue_metadata') WHERE pk>1)))
        , "1")) return -1;

    var dst: ?*c.sqlite3 = null;
    defer _ = c.sqlite3_close(dst);
    if (c.sqlite3_open_v2(temp, &dst, c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_NOFOLLOW, null) != c.SQLITE_OK) return -1;
    const backup = c.sqlite3_backup_init(dst, "main", src, "main") orelse return -1;
    const step = c.sqlite3_backup_step(backup, -1);
    if (c.sqlite3_backup_finish(backup) != c.SQLITE_OK or step != c.SQLITE_DONE) return -1;
    // Release the source read lock before verifying the copy.
    if (c.sqlite3_exec(src, "COMMIT", null, null, null) != c.SQLITE_OK) return -1;

    // A WAL source must still yield one movable file. Only the copy gets a
    // project identifier and any settings tables missing in older catalogues.
    if (!scalarEquals(dst, "PRAGMA journal_mode=DELETE", "delete") or
        c.sqlite3_exec(dst, project_schema ++ ";" ++ settings_schema, null, null, null) != c.SQLITE_OK or
        !scalarEquals(dst, "PRAGMA integrity_check", "ok")) return -1;
    return 0;
}

pub export fn sg_catalogue_error(catalogue: ?*const Catalogue) [*c]const u8 {
    const self = catalogue orelse return open_failure;
    return self.message;
}

pub export fn sg_catalogue_query_photos(self: *Catalogue) ?*Rows {
    // A newer build can update the catalogue after it opens here. One statement
    // sees one snapshot, so check the version again with the photos.
    const rows = self.prepare(
        \\SELECT CASE WHEN rendering IS NULL THEN record
        \\  ELSE json_set(record,'$.rendering',json(rendering)) END, path,
        \\  (SELECT max(json_extract(rendering,'$.version')) FROM photos) > ?
        \\FROM photos ORDER BY rowid
    ) catch return null;
    _ = c.sqlite3_bind_int64(rows, 1, self.newest);
    return rows;
}

pub export fn sg_catalogue_photo_matches(rows: *Rows, key: [*:0]const u8) bool {
    const path = c.sqlite3_column_text(rows, 1);
    if (path == null) return false;
    const n: usize = @intCast(c.sqlite3_column_bytes(rows, 1));
    return std.mem.eql(u8, path[0..n], std.mem.span(key));
}

pub export fn sg_catalogue_query_filters(self: *Catalogue) ?*Rows {
    return self.prepare("SELECT record FROM saved_filters WHERE id = 1") catch null;
}

pub export fn sg_catalogue_query_tracked_folders(self: *Catalogue) ?*Rows {
    return self.prepare("SELECT record FROM catalogue_metadata WHERE key='tracked_folders'") catch null;
}

pub export fn sg_catalogue_save_tracked_folders(self: *Catalogue, record: [*:0]const u8) i32 {
    self.begin(save_folders) catch return -1;
    defer self.rollback();
    self.put(&.{record}) catch return -1;
    return status(self.commit());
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
        \\INSERT INTO photos(path,record,rendering) VALUES(?1,?2,json_extract(?2,'$.rendering'))
        \\ON CONFLICT(path) DO UPDATE SET record=excluded.record, rendering=excluded.rendering
    ));
}

// Never upsert a move. A collision or a missing source invalidates the entire
// group of versions. Updating in place also preserves the original import order.
pub export fn sg_catalogue_begin_relink(self: *Catalogue) i32 {
    // Replace only the file URL, including when a newer build has stored
    // extra keys the current Swift model does not decode.
    self.begin(
        \\UPDATE OR ABORT photos SET path=?, record=json_replace(record,'$.url',?)
        \\WHERE path=? AND json_type(record,'$.url')='text'
    ) catch return -1;
    self.writing = .relink;
    return 0;
}

pub export fn sg_catalogue_relink_photo(self: *Catalogue, old: [*:0]const u8, new: [*:0]const u8, url: [*:0]const u8) i32 {
    self.put(&.{ new, url, old }) catch return -1;
    if (c.sqlite3_changes(self.db) != 1) return status(self.fail("The original is no longer in this catalogue."));
    return 0;
}

pub export fn sg_catalogue_relink_folders(self: *Catalogue, record: [*:0]const u8) i32 {
    return status(self.relinkFolders(record));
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
    if (sg_catalogue_open(path, project, create, 2, &handle) != 0) {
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
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/b", "\"one\""));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/a", "\"two\""));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/b", "\"caf\u{e9}\""));
    try testing.expectEqual(0, sg_catalogue_commit(self));
    try expectRecords(sg_catalogue_query_photos(self), self, &.{ "\"caf\u{e9}\"", "\"two\"" });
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
    try self.exec("INSERT INTO catalogue_metadata VALUES('future','keep')");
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
    const folders = "[\"file:///new/\",\"file:///b/\"]";
    try testing.expectEqual(0, sg_catalogue_relink_folders(self, folders));
    try testing.expectEqual(0, sg_catalogue_commit(self));
    try expectRecords(sg_catalogue_query_tracked_folders(self), self, &.{folders});
    try testing.expect(scalarEquals(self.db, "SELECT record FROM catalogue_metadata WHERE key='future'", "keep"));
    try expectRecords(sg_catalogue_query_photos(self), self, &.{ "{\"url\":\"moved\",\"extra\":1}", "{\"url\":\"other\",\"extra\":1}", "{\"url\":\"edited\",\"extra\":1}" });
}

test "tracked folders require a relink and can move without photos" {
    const self = try testOpen(":memory:", false, true);
    defer sg_catalogue_close(self);
    const folders = "[\"file:///new/\"]";
    try testing.expectEqual(-1, sg_catalogue_relink_folders(self, folders));
    try testing.expectEqual(0, sg_catalogue_begin_photos(self));
    try testing.expectEqual(-1, sg_catalogue_relink_folders(self, folders));
    sg_catalogue_rollback(self);
    try expectRecords(sg_catalogue_query_tracked_folders(self), self, &.{});
    try testing.expectEqual(0, sg_catalogue_begin_relink(self));
    try testing.expectEqual(0, sg_catalogue_relink_folders(self, folders));
    try testing.expectEqual(0, sg_catalogue_commit(self));
    try testing.expectEqual(-1, sg_catalogue_relink_folders(self, "[]"));
    try expectRecords(sg_catalogue_query_tracked_folders(self), self, &.{folders});
    try expectRecords(sg_catalogue_query_photos(self), self, &.{});
}

test "cancelled and failed folder writes roll back the photo moves too" {
    const self = try testOpen(":memory:", false, true);
    defer sg_catalogue_close(self);
    const before = "[\"file:///old/\"]";
    const after = "[\"file:///new/\"]";
    try testing.expectEqual(0, sg_catalogue_save_tracked_folders(self, before));
    try self.exec("INSERT INTO photos(path,record) VALUES('/old/a','{\"url\":\"old\"}')");
    for ([_]bool{ false, true }) |reject| {
        if (reject) try self.exec(
            \\CREATE TRIGGER reject_update BEFORE UPDATE ON catalogue_metadata
            \\BEGIN SELECT RAISE(ABORT,'metadata rejected'); END
        );
        try testing.expectEqual(0, sg_catalogue_begin_relink(self));
        try testing.expectEqual(0, sg_catalogue_relink_photo(self, "/old/a", "/new/a", "new"));
        if (reject) {
            try testing.expectEqual(-1, sg_catalogue_relink_folders(self, after));
            try expectMessage("metadata rejected", self);
            try testing.expect(c.sqlite3_get_autocommit(self.db) != 0);
        } else {
            try testing.expectEqual(0, sg_catalogue_relink_folders(self, after));
            try testing.expect(c.sqlite3_get_autocommit(self.db) == 0);
        }
        sg_catalogue_rollback(self);
        try expectRecords(sg_catalogue_query_tracked_folders(self), self, &.{before});
        try expectRecords(sg_catalogue_query_photos(self), self, &.{"{\"url\":\"old\"}"});
        try testing.expect(scalarEquals(self.db, "SELECT path FROM photos", "/old/a"));
    }
}

test "rollback discards the write, keeps the message and allows another write" {
    const self = try testOpen(":memory:", false, true);
    defer sg_catalogue_close(self);
    try testing.expectEqual(-1, sg_catalogue_put_photo(self, "/a", "\"one\""));
    try testing.expectEqual(0, sg_catalogue_begin_photos(self));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/a", "\"one\""));
    // The photo statement has no record bound, which the schema rejects.
    try testing.expectEqual(-1, sg_catalogue_put_filters(self, "/b"));
    sg_catalogue_rollback(self);
    sg_catalogue_rollback(self);
    try expectMessage("NOT NULL constraint failed: photos.record", self);
    try expectRecords(sg_catalogue_query_photos(self), self, &.{});
    try testing.expectEqual(0, sg_catalogue_begin_photos(self));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/a", "\"two\""));
    try testing.expectEqual(0, sg_catalogue_commit(self));
    try expectRecords(sg_catalogue_query_photos(self), self, &.{"\"two\""});
}

test "backup snapshots committed WAL rows, preserves unknown data and opens as a project" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const source = try testPath(&tmp, "source");
    defer testing.allocator.free(source);
    const copy = try testPath(&tmp, "copy");
    defer testing.allocator.free(copy);
    const live = try testOpen(source, true, true);
    defer sg_catalogue_close(live);
    try live.exec(
        \\PRAGMA journal_mode=WAL;
        \\INSERT INTO photos(path,record) VALUES('/offline','{"extra":true}');
        \\INSERT INTO saved_filters VALUES(1,'[1]');
        \\INSERT INTO catalogue_metadata VALUES('future','other');
        \\CREATE TABLE future(data BLOB);
        \\INSERT INTO future VALUES(x'1234');
    );
    live.version = try live.dataVersion(); // Switching journal mode changes data_version.
    const folders = "[\"file:///offline/\"]";
    try testing.expectEqual(0, sg_catalogue_save_tracked_folders(live, folders));
    try testing.expectEqual(0, sg_catalogue_begin_photos(live));
    try testing.expectEqual(0, sg_catalogue_put_photo(live, "/offline", "\"unfinished\""));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "copy", .data = "" });
    try testing.expectEqual(0, sg_catalogue_backup(source, true, copy));
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "copy-wal", .{}));
    const restored = try testOpen(copy, true, false);
    defer sg_catalogue_close(restored);
    try expectRecords(sg_catalogue_query_photos(restored), restored, &.{"{\"extra\":true}"});
    try expectRecords(sg_catalogue_query_filters(restored), restored, &.{"[1]"});
    try expectRecords(sg_catalogue_query_tracked_folders(restored), restored, &.{folders});
    try testing.expect(scalarEquals(restored.db, "SELECT record FROM catalogue_metadata WHERE key='future'", "other"));
    try testing.expect(scalarEquals(restored.db, "SELECT hex(data) FROM future", "1234"));
    try testing.expect(scalarEquals(restored.db, "PRAGMA journal_mode", "delete"));
    try testing.expectEqual(0, sg_catalogue_commit(live));
    try expectRecords(sg_catalogue_query_photos(live), live, &.{"\"unfinished\""});
    try testing.expectEqual(-1, sg_catalogue_backup(source, true, copy));
    try expectRecords(sg_catalogue_query_photos(restored), restored, &.{"{\"extra\":true}"});
}

test "backup upgrades only the copy of a default catalogue without settings tables" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const source = try testPath(&tmp, "source");
    defer testing.allocator.free(source);
    const copy = try testPath(&tmp, "copy");
    defer testing.allocator.free(copy);
    const live = try testOpen(source, false, true);
    defer sg_catalogue_close(live);
    try live.exec("DROP TABLE saved_filters; DROP TABLE catalogue_metadata; INSERT INTO photos(path,record) VALUES('/b','\"two\"'),('/a','\"one\"')");
    try testing.expectEqual(-1, sg_catalogue_backup(source, false, copy));
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "copy", .{}));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "copy", .data = "x" });
    try testing.expectEqual(-1, sg_catalogue_backup(source, false, copy));
    try testing.expectEqual(1, (try tmp.dir.statFile(testing.io, "copy", .{})).size);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "copy", .data = "" });
    try testing.expectEqual(-1, sg_catalogue_backup(source, true, copy));
    try testing.expectEqual(0, sg_catalogue_backup(source, false, copy));
    try testing.expect(scalarEquals(live.db, "PRAGMA application_id", "0"));
    try testing.expect(scalarEquals(live.db, "SELECT count(*) FROM sqlite_schema WHERE name IN ('saved_filters','catalogue_metadata')", "0"));
    const restored = try testOpen(copy, true, false);
    defer sg_catalogue_close(restored);
    try expectRecords(sg_catalogue_query_photos(restored), restored, &.{ "\"two\"", "\"one\"" });
    try expectRecords(sg_catalogue_query_filters(restored), restored, &.{});
    try expectRecords(sg_catalogue_query_tracked_folders(restored), restored, &.{});
}

test "backup refuses missing, foreign, malformed and integrity-failing sources" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const source = try testPath(&tmp, "source");
    defer testing.allocator.free(source);
    const copy = try testPath(&tmp, "copy");
    defer testing.allocator.free(copy);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "copy", .data = "" });
    try testing.expectEqual(-1, sg_catalogue_backup(source, true, copy));
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "source", .{}));
    const live = try testOpen(source, true, true);
    defer sg_catalogue_close(live);
    try live.exec("PRAGMA application_id=42");
    try testing.expectEqual(-1, sg_catalogue_backup(source, true, copy));
    try testing.expectEqual(-1, sg_catalogue_backup(source, false, copy));
    try live.exec(project_schema ++ "; DROP TABLE photos; CREATE TABLE photos(path TEXT, record TEXT)");
    try testing.expectEqual(-1, sg_catalogue_backup(source, true, copy));
    try live.exec("DROP TABLE photos;" ++ photos_schema ++ "; DROP TABLE saved_filters; CREATE TABLE saved_filters(bad TEXT)");
    try testing.expectEqual(-1, sg_catalogue_backup(source, true, copy));
    try testing.expectEqual(0, (try tmp.dir.statFile(testing.io, "copy", .{})).size);
    try live.exec("DROP TABLE saved_filters; DROP TABLE catalogue_metadata; CREATE TABLE catalogue_metadata(key TEXT, record TEXT)");
    try testing.expectEqual(-1, sg_catalogue_backup(source, true, copy));
    try live.exec("DROP TABLE catalogue_metadata; CREATE TABLE invalid(x CHECK(x>0)); PRAGMA ignore_check_constraints=ON; INSERT INTO invalid VALUES(-1)");
    try testing.expectEqual(-1, sg_catalogue_backup(source, true, copy));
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
    for ([_][*:0]const u8{ "\"one\"", "\"two\"" }) |value| {
        try testing.expectEqual(0, sg_catalogue_begin_photos(second));
        try testing.expectEqual(0, sg_catalogue_put_photo(second, "/a", value));
        try testing.expectEqual(0, sg_catalogue_commit(second));
    }
    try testing.expectEqual(-1, sg_catalogue_begin_photos(first));
    try expectMessage("The catalogue changed elsewhere. Reopen it before saving.", first);
    try testing.expectEqual(-1, sg_catalogue_save_tracked_folders(first, "[]"));
    try testing.expectEqual(-1, sg_catalogue_begin_relink(first));
    try testing.expectEqual(-1, sg_catalogue_relink_folders(first, "[]"));
    try expectRecords(sg_catalogue_query_tracked_folders(first), first, &.{});
    // The rejected write released its lock.
    try testing.expectEqual(0, sg_catalogue_begin_filters(second));
    sg_catalogue_rollback(second);
    try expectRecords(sg_catalogue_query_photos(first), first, &.{"\"two\""});
}

test "opening a project never creates or modifies another file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const missing = try testPath(&tmp, "missing");
    defer testing.allocator.free(missing);
    var handle: ?*Catalogue = null;
    try testing.expectEqual(-1, sg_catalogue_open(missing, true, false, 2, &handle));
    try expectMessage(open_failure, handle);
    sg_catalogue_close(handle);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "missing", .{}));

    const foreign = try testPath(&tmp, "foreign");
    defer testing.allocator.free(foreign);
    var db: ?*c.sqlite3 = null;
    defer _ = c.sqlite3_close(db);
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(foreign.ptr, &db));
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, photos_schema, null, null, null));
    try testing.expectEqual(-1, sg_catalogue_open(foreign, true, false, 2, &handle));
    try expectMessage("Choose a writable Silvergrain project.", handle);
    sg_catalogue_close(handle);
    try testing.expectEqual(c.SQLITE_ERROR, c.sqlite3_exec(db, "SELECT 1 FROM saved_filters", null, null, null));
}

test "an older build saves a photo without losing its rendering version or earlier edits" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try testPath(&tmp, "older");
    defer testing.allocator.free(path);
    // Both statements are what builds before the rendering column run.
    const older_schema = "PRAGMA application_id=1397183054; CREATE TABLE photos(path TEXT PRIMARY KEY, record TEXT NOT NULL);";
    const older_save = "INSERT INTO photos(path,record) VALUES('/b','{\"rating\":5}') ON CONFLICT(path) DO UPDATE SET record=excluded.record";
    const untouched = "{ \"z\":1.50, \"a\":1e1 }";
    var db: ?*c.sqlite3 = null;
    defer _ = c.sqlite3_close(db);
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(path.ptr, &db));
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, older_schema ++ "INSERT INTO photos VALUES('/a','" ++ untouched ++ "')", null, null, null));

    const rendering = "\"rendering\":{\"version\":2,\"earlier\":{\"version\":1,\"edits\":{\"exposure\":0.5,\"crop\":\"1:1\"}}}";
    const newer = "{\"rating\":1," ++ rendering ++ "}";
    {
        const self = try testOpen(path, true, false);
        defer sg_catalogue_close(self);
        try testing.expect(scalarEquals(self.db, "SELECT record FROM photos WHERE rendering IS NULL", untouched));
        try expectRecords(sg_catalogue_query_photos(self), self, &.{untouched});
        try testing.expectEqual(0, sg_catalogue_begin_photos(self));
        try testing.expectEqual(0, sg_catalogue_put_photo(self, "/b", newer));
        try testing.expectEqual(0, sg_catalogue_commit(self));
        try expectRecords(sg_catalogue_query_photos(self), self, &.{ untouched, newer });
    }
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, older_save, null, null, null));
    const self = try testOpen(path, true, false);
    defer sg_catalogue_close(self);
    try expectRecords(sg_catalogue_query_photos(self), self, &.{ untouched, "{\"rating\":5," ++ rendering ++ "}" });
    // A newer build updates another photo while this one has the catalogue open.
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, "INSERT INTO photos VALUES('/c','{}','{\"version\":3}')", null, null, null));
    const rows = sg_catalogue_query_photos(self).?;
    var record: [*c]const u8 = null;
    var length: usize = 0;
    try testing.expectEqual(-1, sg_catalogue_next(self, rows, &record, &length));
    sg_catalogue_rows_close(rows);
    try expectMessage(newer_failure, self);
}

test "saving a record without a version clears the saved copy" {
    const self = try testOpen(":memory:", false, true);
    defer sg_catalogue_close(self);
    try testing.expectEqual(0, sg_catalogue_begin_photos(self));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/b", "{\"rendering\":{\"version\":2}}"));
    try testing.expectEqual(0, sg_catalogue_put_photo(self, "/b", "{}"));
    try testing.expectEqual(0, sg_catalogue_commit(self));
    try expectRecords(sg_catalogue_query_photos(self), self, &.{"{}"});
}

test "two instances can open an older catalogue at once" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try testPath(&tmp, "shared");
    defer testing.allocator.free(path);
    var db: ?*c.sqlite3 = null;
    defer _ = c.sqlite3_close(db);
    const older = "PRAGMA application_id=1397183054; CREATE TABLE photos(path TEXT PRIMARY KEY, record TEXT NOT NULL);" ++ settings_schema;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(path.ptr, &db));
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, older, null, null, null));

    // The app waits here too, since the commit can meet the second one reading.
    _ = c.sqlite3_busy_timeout(db, 5000);
    // The first instance is still adding the column when the second one looks for it.
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, "BEGIN IMMEDIATE; ALTER TABLE photos ADD COLUMN rendering TEXT", null, null, null));
    var second: ?*Catalogue = null;
    var result: i32 = -1;
    const opening = try std.Thread.spawn(.{}, struct {
        fn open(file: [*:0]const u8, handle: *?*Catalogue, out: *i32) void {
            out.* = sg_catalogue_open(file, true, false, 2, handle);
        }
    }.open, .{ path.ptr, &second, &result });
    _ = c.sqlite3_sleep(200);
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, "COMMIT", null, null, null));
    opening.join();
    defer sg_catalogue_close(second);
    try testing.expectEqual(0, result);
    try testing.expectEqual(0, sg_catalogue_begin_photos(second.?));
}

test "a read-only catalogue without the version column says so" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try testPath(&tmp, "locked");
    defer testing.allocator.free(path);
    var db: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(path.ptr, &db));
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, "CREATE TABLE photos(path TEXT PRIMARY KEY, record TEXT NOT NULL);" ++ settings_schema, null, null, null));
    _ = c.sqlite3_close(db);
    try testing.expectEqual(0, std.c.chmod(path.ptr, 0o400));
    var handle: ?*Catalogue = null;
    try testing.expectEqual(-1, sg_catalogue_open(path, false, true, 2, &handle));
    defer sg_catalogue_close(handle);
    try expectMessage("This catalogue is read-only. Make it writable to open it.", handle);
}
