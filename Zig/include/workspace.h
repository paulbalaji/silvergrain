#ifndef SILVERGRAIN_WORKSPACE_H
#define SILVERGRAIN_WORKSPACE_H
#include "shortcut.h"

#ifdef __cplusplus
extern "C" {
#endif

// One value per project, owned by the host. No retained pointers.
typedef struct {
    double thumbnail;
    uint8_t lights, grid_style, info;
    bool develop, loupe, crop, sampling, clipping, compare, before, auto_sync;
    bool header, sidebar, inspector, toolbar, strip, full, zoom;
} sg_workspace;

sg_workspace sg_workspace_init(void);
// True means the engine consumed the action. Other commands require a host effect.
bool sg_workspace_send(sg_workspace *workspace, sg_command command);
void sg_end_tools(sg_workspace *workspace);
bool sg_mark_selection(sg_workspace workspace);
typedef struct {
    bool profile, white_balance, tone, presence, curves, mixer, grading, calibration;
    bool detail, lens, transform, effects, crop;
} sg_edit_groups;
sg_edit_groups sg_standard_edit_groups(void);
bool sg_sync_selection(sg_workspace workspace, bool active_selected);
// White through black (0...5). Invalid preferences use medium grey (2).
int32_t sg_canvas_shade(int32_t preference);
double sg_canvas_white(sg_workspace state, int32_t preference);
int32_t sg_next_rating(int32_t rating, int32_t step);
int32_t sg_rotate(int32_t turns, int32_t step);
intptr_t sg_neighbor(intptr_t index, intptr_t count, intptr_t delta);
#ifdef __cplusplus
}
#endif
#endif
