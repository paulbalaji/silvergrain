#ifndef SILVERGRAIN_SLIDER_H
#define SILVERGRAIN_SLIDER_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    bool exposure, contrast, highlights, shadows, whites, blacks;
    bool texture, clarity, dehaze, vibrance, saturation;
} sg_reset_fields;

// false selects Tone, true selects Presence.
sg_reset_fields sg_basic_reset_fields(bool presence, bool monochrome);

typedef struct { double aperture, iso, shutter; } sg_capture_exposure;

// Shutter in seconds. Writes the absolute Exposure slider value on success.
// Returns 1 for missing or invalid capture settings, 2 for out-of-range edits.
int32_t sg_match_exposure(sg_capture_exposure reference, double edit,
                          sg_capture_exposure target, double *out);

// Coordinates and sizes are points in the local control bounds, including
// the rail's end insets. Return 0 on success or 1 without writing on error.
typedef struct {
    double lower, upper, neutral;
    uint32_t digits;
} sg_slider_scale;

// direction is -1 or 1 to step, 0 to round a typed value, or SG_SLIDER_RESET.
enum { SG_SLIDER_RESET = 2 };
int32_t sg_slider_value(sg_slider_scale scale, double value, int32_t direction,
                        uint32_t coarse, uint32_t fine, double *out);

// Zero-initialise once. Preserve this state across events until sg_slider_end.
// On each update, write value to the binding only when write_value is set.
typedef struct {
    double position, last_x, units_per_point, value;
    uint32_t active, changed, write_value;
} sg_slider_drag;

int32_t sg_slider_update(sg_slider_scale scale, sg_slider_drag *drag, double value,
                         double start_x, double x, double width, uint32_t scrub, uint32_t fine);
enum { SG_SLIDER_IDLE = 0, SG_SLIDER_COMMIT = 1, SG_SLIDER_EDIT = 2 };
int32_t sg_slider_end(sg_slider_drag *drag, uint32_t scrub, uint32_t *action);

typedef struct { double x, y; } sg_slider_point;
typedef struct {
    double thumb_x, thumb_size, track_height, track_inset;
    sg_slider_point tip, right_shoulder, right_control, right_base;
    sg_slider_point left_base, left_control, left_shoulder;
    uint32_t tick_count;
} sg_slider_geometry;

typedef struct {
    double x, y, width, height;
} sg_slider_mark;

typedef struct {
    double gap, label_width, label_height, field_width, field_height, rail_height, trailing;
} sg_slider_metrics;

// Pass the Basic panel's inner width in points or zero for other panels.
sg_slider_metrics sg_slider_row(double basic_width);
int32_t sg_slider_layout(sg_slider_scale scale, double value, double width, sg_slider_geometry *out);
int32_t sg_slider_tick(double width, uint32_t index, sg_slider_mark *out);

// Borrow the immutable shader. The caller owns uniform_size bytes of output.
// Stops are RGBA floats, count in colours. Zero selects the greyscale rail.
const uint8_t *sg_slider_shader(size_t *length);
size_t sg_slider_uniform_size(void);
int32_t sg_slider_uniforms(sg_slider_scale scale, double value, double width, double height,
                          uint32_t highlighted, const float *rgba, size_t count,
                          uint8_t *out, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif
