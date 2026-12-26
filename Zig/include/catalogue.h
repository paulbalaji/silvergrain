#ifndef SILVERGRAIN_CATALOGUE_H
#define SILVERGRAIN_CATALOGUE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// One SQLite connection. Use from one thread at a time.
typedef struct sg_catalogue sg_catalogue;
// One running query. Close it before closing its catalogue.
typedef struct sg_catalogue_rows sg_catalogue_rows;

// Status results are 0 on success and -1 on failure unless stated otherwise.
// Strings passed in are NUL-terminated UTF-8 and are not retained.

// Always sets *out. On failure *out is either NULL (out of memory) or a handle
// good only for sg_catalogue_error and sg_catalogue_close; the caller must
// close it. create = false never creates a file and requires a writable project.
// Fails without writing if any photo has a rendering version above newest.
int32_t sg_catalogue_open(const char *path, bool project, bool create, int64_t newest,
                          sg_catalogue **out);
// Rolls back any active write and releases the connection. NULL is allowed.
void sg_catalogue_close(sg_catalogue *catalogue);

// Snapshot committed data from an open or closed source into a self-contained
// project. The caller reserves a fresh empty temporary file, owns its cleanup
// on failure and publishes it only on success. Neither path is created here.
int32_t sg_catalogue_backup(const char *source, bool project, const char *temporary);

// Describes the most recent failure. Valid until the next failure or close;
// rollback leaves it intact. Never NULL, including for a NULL catalogue.
const char *sg_catalogue_error(const sg_catalogue *catalogue);

// Return NULL on failure. The caller closes the rows exactly once.
sg_catalogue_rows *sg_catalogue_query_photos(sg_catalogue *catalogue);
sg_catalogue_rows *sg_catalogue_query_filters(sg_catalogue *catalogue);
sg_catalogue_rows *sg_catalogue_query_tracked_folders(sg_catalogue *catalogue);
// 1 = row, 0 = done, -1 = failure. The record is borrowed until the next call
// on these rows, and its length excludes the terminator.
int32_t sg_catalogue_next(sg_catalogue *catalogue, sg_catalogue_rows *rows,
                          const char **record, size_t *length);
// Compare the current photo row's stored key with the decoded record's ID.
bool sg_catalogue_photo_matches(sg_catalogue_rows *rows, const char *key);
void sg_catalogue_rows_close(sg_catalogue_rows *rows);

// Atomically replace only the tracked folders JSON array.
int32_t sg_catalogue_save_tracked_folders(sg_catalogue *catalogue, const char *record);

// Begin takes the write lock and rejects changes made by other connections.
// A failed begin or commit has already rolled back. After a failed put, or to
// abandon a write, call rollback; it does nothing when no write is active.
int32_t sg_catalogue_begin_photos(sg_catalogue *catalogue);
int32_t sg_catalogue_begin_relink(sg_catalogue *catalogue);
int32_t sg_catalogue_relink_photo(sg_catalogue *catalogue, const char *old_path,
                                  const char *new_path, const char *url);
// Optional final write after zero or more relink_photo calls. The caller
// still commits or rolls back the complete relink, including this record.
int32_t sg_catalogue_relink_folders(sg_catalogue *catalogue, const char *record);
int32_t sg_catalogue_begin_filters(sg_catalogue *catalogue);
int32_t sg_catalogue_put_photo(sg_catalogue *catalogue, const char *path,
                               const char *record);
int32_t sg_catalogue_put_filters(sg_catalogue *catalogue, const char *record);
int32_t sg_catalogue_commit(sg_catalogue *catalogue);
void sg_catalogue_rollback(sg_catalogue *catalogue);

#ifdef __cplusplus
}
#endif
#endif
