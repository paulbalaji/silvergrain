#ifndef SILVERGRAIN_FOLDERS_H
#define SILVERGRAIN_FOLDERS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    size_t offset, length, direct;
} sg_folder_input;

typedef struct {
    size_t offset, length, direct, total, depth;
    ptrdiff_t parent; // -1 for a visible root
    size_t end;       // exclusive preorder subtree limit
} sg_folder_node;

// Both paths must be absolute. Only strict descendants of a non-root folder qualify.
bool sg_folder_contains(const char *folder, const char *path);

// Path slices refer to the caller's UTF-8 bytes, including output prefixes.
// Supply unique absolute paths in component order ('/' sorts before all other
// bytes), without trailing separators except for "/". No buffers may overlap.
// Pass NULL output with zero capacity to measure. Returns node count or -1.
ptrdiff_t sg_folder_tree(const uint8_t *bytes, size_t byte_count,
                         const sg_folder_input *dirs, size_t count,
                         sg_folder_node *nodes, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif
