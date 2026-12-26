//! The part of SQLite's stable C interface that the catalogue uses.
//! Declared by hand, since translating the SDK's header takes longer than compiling the engine.
pub const sqlite3 = opaque {};
pub const sqlite3_stmt = opaque {};
pub const sqlite3_backup = opaque {};

pub const SQLITE_OK = 0;
pub const SQLITE_ERROR = 1;
pub const SQLITE_ROW = 100;
pub const SQLITE_DONE = 101;
pub const SQLITE_UTF8 = 1;
pub const SQLITE_OPEN_READONLY = 0x00000001;
pub const SQLITE_OPEN_READWRITE = 0x00000002;
pub const SQLITE_OPEN_CREATE = 0x00000004;
pub const SQLITE_OPEN_NOFOLLOW = 0x01000000;

pub extern fn sqlite3_open(path: [*:0]const u8, db: *?*sqlite3) c_int;
pub extern fn sqlite3_open_v2(path: [*:0]const u8, db: *?*sqlite3, flags: c_int, vfs: ?[*:0]const u8) c_int;
pub extern fn sqlite3_close(db: ?*sqlite3) c_int;
pub extern fn sqlite3_busy_timeout(db: ?*sqlite3, ms: c_int) c_int;
pub extern fn sqlite3_sleep(ms: c_int) c_int;
pub extern fn sqlite3_errmsg(db: ?*sqlite3) [*:0]const u8;
pub extern fn sqlite3_db_readonly(db: ?*sqlite3, name: ?[*:0]const u8) c_int;
pub extern fn sqlite3_get_autocommit(db: ?*sqlite3) c_int;
pub extern fn sqlite3_changes(db: ?*sqlite3) c_int;
pub extern fn sqlite3_exec(
    db: ?*sqlite3,
    sql: [*:0]const u8,
    callback: ?*const fn (?*anyopaque, c_int, [*c][*c]u8, [*c][*c]u8) callconv(.c) c_int,
    context: ?*anyopaque,
    message: ?*?[*:0]u8,
) c_int;

pub extern fn sqlite3_prepare_v2(db: ?*sqlite3, sql: [*:0]const u8, len: c_int, statement: *?*sqlite3_stmt, tail: ?*?[*:0]const u8) c_int;
pub extern fn sqlite3_step(statement: ?*sqlite3_stmt) c_int;
pub extern fn sqlite3_reset(statement: ?*sqlite3_stmt) c_int;
pub extern fn sqlite3_clear_bindings(statement: ?*sqlite3_stmt) c_int;
pub extern fn sqlite3_finalize(statement: ?*sqlite3_stmt) c_int;
pub extern fn sqlite3_bind_int64(statement: ?*sqlite3_stmt, index: c_int, value: i64) c_int;
pub extern fn sqlite3_bind_text64(statement: ?*sqlite3_stmt, index: c_int, text: ?[*]const u8, len: u64, release: ?*const fn (?*anyopaque) callconv(.c) void, encoding: u8) c_int;
pub extern fn sqlite3_column_int(statement: ?*sqlite3_stmt, column: c_int) c_int;
pub extern fn sqlite3_column_text(statement: ?*sqlite3_stmt, column: c_int) [*c]const u8;
pub extern fn sqlite3_column_bytes(statement: ?*sqlite3_stmt, column: c_int) c_int;

pub extern fn sqlite3_backup_init(to: ?*sqlite3, to_name: [*:0]const u8, from: ?*sqlite3, from_name: [*:0]const u8) ?*sqlite3_backup;
pub extern fn sqlite3_backup_step(backup: ?*sqlite3_backup, pages: c_int) c_int;
pub extern fn sqlite3_backup_finish(backup: ?*sqlite3_backup) c_int;

pub extern fn sqlite3_malloc64(len: u64) ?*anyopaque;
pub extern fn sqlite3_free(memory: ?*anyopaque) void;
pub extern fn sqlite3_mprintf(format: [*:0]const u8, ...) [*c]u8;
