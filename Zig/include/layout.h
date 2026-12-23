#ifndef SILVERGRAIN_LAYOUT_H
#define SILVERGRAIN_LAYOUT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// All dimensions are in window points. Layout calls return values by copy,
// have no side effects and take 0/1 flags. No retained objects or pointers.
typedef struct { double width, height; } sg_extent;
typedef struct {
    sg_extent minimum, initial;
    double thumbnail_min, thumbnail_max, thumbnail_default;
} sg_layout_defaults;

typedef struct {
    double left, right, canvas, gap, navigator, header;
    double toolbar_height, toolbar_spacing, thumbnail_rail, status_height;
    double strip, strip_gap, strip_inset;
    sg_extent strip_cell;
    uint32_t compact_toolbar;
} sg_workspace_metrics;

typedef struct {
    double cell, height, gap, inset;
    uint32_t columns;
} sg_grid_metrics;

typedef struct {
    double gap;
    uint32_t stacked;
} sg_comparison_metrics;

typedef struct {
    double histogram, toolbox, footer;
    double leading, trailing, panel_inset;
    double wheel, single_wheel, curve_inset, detail_inset, detail_magnified;
} sg_inspector_metrics;

sg_layout_defaults sg_layout_config(void);
sg_extent sg_initial_size(double available_width, double available_height);
sg_workspace_metrics sg_workspace_layout(double width, double height, uint32_t left, uint32_t right);
sg_grid_metrics sg_grid_layout(double width, double preferred, double viewport_height, uint8_t style);
double sg_resize_thumbnail(double preferred, int32_t direction);
sg_comparison_metrics sg_comparison_layout(double width, double height,
                                           double image_width, double image_height,
                                           int32_t quarter_turns);
sg_extent sg_zoomed_size(double width, double height);
sg_inspector_metrics sg_inspector_layout(double width, double height, uint32_t cropping,
                                         double measured_panel_width);

#ifdef __cplusplus
}
#endif
#endif
