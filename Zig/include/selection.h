#ifndef SILVERGRAIN_SELECTION_H
#define SILVERGRAIN_SELECTION_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// IDs remain in the host. Only Shift-click needs indices in visible order.
// Use -1 for a missing index. Extend denotes keyboard range extension.
typedef struct {
    intptr_t visible_count, selected_count, anchor, target;
    bool shift, command, extend, selected;
} sg_selection_input;

typedef enum sg_selection_action : uint8_t {
    SG_SELECT_IGNORE = 0,
    SG_SELECT_ONLY = 1,
    SG_SELECT_RANGE = 2,
    SG_SELECT_ADD = 3,
    SG_SELECT_REMOVE = 4
} sg_selection_action;

typedef struct {
    intptr_t lower, upper; // Half-open visible range, only for SG_SELECT_RANGE.
    sg_selection_action action;
} sg_selection_plan;

typedef enum sg_anchor : uint8_t {
    SG_ANCHOR_NONE = 0,
    SG_ANCHOR_KEEP = 1,
    SG_ANCHOR_FIRST_SELECTED = 2,
    SG_ANCHOR_FIRST_VISIBLE = 3
} sg_anchor;

sg_selection_plan sg_select(sg_selection_input input);
sg_anchor sg_selection_anchor(intptr_t visible_count, intptr_t selected_count, bool active_selected);

#ifdef __cplusplus
}
#endif
#endif
