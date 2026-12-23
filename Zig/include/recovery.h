#ifndef SILVERGRAIN_RECOVERY_H
#define SILVERGRAIN_RECOVERY_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum sg_recovery_status : uint8_t {
    SG_RECOVERY_ONLINE = 0,
    SG_RECOVERY_MATCHED = 1,
    SG_RECOVERY_AMBIGUOUS = 2,
    SG_RECOVERY_MISSING = 3,
    SG_RECOVERY_OCCUPIED = 4,
    SG_RECOVERY_UNREADABLE = 5
} sg_recovery_status;

// Decide how to handle an existing regular file during a background audit.
typedef enum sg_original_action : uint8_t {
    SG_ORIGINAL_OFFLINE = 0,
    SG_ORIGINAL_HASH = 1,
    SG_ORIGINAL_AVAILABLE = 2,
    SG_ORIGINAL_CHANGED = 3
} sg_original_action;

sg_original_action sg_check_original(bool placeholder, bool force, bool cached, bool matches);

typedef enum sg_discovery_action : uint8_t {
    SG_DISCOVERY_SKIP = 0,
    SG_DISCOVERY_SETTLE = 1,
    SG_DISCOVERY_COMPARE = 2,
    SG_DISCOVERY_ADD = 3,
    SG_DISCOVERY_MOVE = 4
} sg_discovery_action;

sg_discovery_action sg_discovery_file(bool known, bool placeholder, bool empty, bool stable, bool known_format);
sg_discovery_action sg_discovery_source(bool missing, bool placeholder, bool same_digest);

// One row per selected original path. Group by expected digest and format.
typedef struct {
    size_t group;
    bool online, unreadable;
    sg_recovery_status status; // output
} sg_recovery_source;

typedef struct {
    size_t candidates, claimants; // claimants is scratch space
    bool occupied;
} sg_recovery_group;

bool sg_recovery_plan(sg_recovery_source *sources, size_t count,
                      sg_recovery_group *groups, size_t group_count);

// Compare with the previous successful review of this source URL. If there
// was no verified proposal for it, both comparisons must be false.
bool sg_recovery_checked(bool initial, bool verified, bool was_checked,
                         bool same_digest, bool same_destination);

#ifdef __cplusplus
}
#endif
#endif
