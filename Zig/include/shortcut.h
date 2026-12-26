#ifndef SILVERGRAIN_SHORTCUT_H
#define SILVERGRAIN_SHORTCUT_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Keep these stable across the Swift bridge and the workspace reducer.
typedef enum sg_action : uint8_t {
    SG_ACTION_NONE = 0,
    SG_ACTION_GRID = 1,
    SG_ACTION_LOUPE = 2,
    SG_ACTION_DEVELOP = 3,
    SG_ACTION_GRID_STYLE = 4,
    SG_ACTION_INFO = 5,
    SG_ACTION_FULL = 6,
    SG_ACTION_LIGHTS = 7,
    SG_ACTION_CLIPPING = 8,
    SG_ACTION_CROP = 9,
    SG_ACTION_BALANCE = 10,
    SG_ACTION_MONO = 11,
    SG_ACTION_COMPARE = 12,
    SG_ACTION_ZOOM = 13,
    SG_ACTION_BEFORE = 14,
    SG_ACTION_NAVIGATE = 15,
    SG_ACTION_SPACE = 16,
    SG_ACTION_PANELS = 17,
    SG_ACTION_ESCAPE = 18,
    SG_ACTION_HEADER = 19,
    SG_ACTION_STRIP = 20,
    SG_ACTION_SIDEBAR = 21,
    SG_ACTION_INSPECTOR = 22,
    SG_ACTION_TOOLBAR = 23,
    SG_ACTION_RATE = 24,
    SG_ACTION_FLAG = 25,
    SG_ACTION_STAR = 26,
    SG_ACTION_ROTATE = 27,
    SG_ACTION_SELECT_ALL = 28,
    SG_ACTION_COPY = 29,
    SG_ACTION_PASTE = 30,
    SG_ACTION_RESET = 31,
    SG_ACTION_INGEST = 32,
    SG_ACTION_EXPORT_FILE = 33,
    SG_ACTION_AUTO = 34,
    SG_ACTION_REVEAL = 35,
    SG_ACTION_RESIZE = 36,
    SG_ACTION_MAGNIFY = 37,
    SG_ACTION_ADJUST = 38,
    SG_ACTION_SYNC_SETTINGS = 39,
    SG_ACTION_PASTE_PREVIOUS = 40,
    SG_ACTION_AUTO_SYNC = 41,
    SG_ACTION_SYNC_IMMEDIATE = 42,
    SG_ACTION_MATCH_TOTAL_EXPOSURES = 43,
    SG_ACTION_SWAP_CROP_ASPECT = 44,
    SG_ACTION_ACCEPT_CROP = 45
} sg_action;

typedef struct {
    sg_action action;
    int8_t value; // Direction, rating, or flag (-1 reject, 0 clear, 1 pick).
    bool shift;   // Extend, advance, all panels, auto white balance, or coarse.
    bool option;  // Fine adjustment.
} sg_command;

typedef struct {
    bool command, shift, option, control;
    bool develop, single, cropping, typing;
} sg_shortcut_input;

// Key is a single layout-normalised Unicode scalar, including AppKit special keys.
sg_command sg_shortcut(uint32_t key, sg_shortcut_input input);
bool sg_shortcut_repeats(sg_action action);

#ifdef __cplusplus
}
#endif
#endif
