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

#ifdef __cplusplus
}
#endif
#endif
