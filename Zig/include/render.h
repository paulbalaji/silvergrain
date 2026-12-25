#ifndef SILVERGRAIN_RENDER_H
#define SILVERGRAIN_RENDER_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Pure render decisions. No allocation and no retained pointers.
// 0 = success, 1 = invalid arguments, leaving the output untouched.
// Flags are 0 or 1. Extents are standardized: non-negative width and height.

typedef struct {
    double x;
    double y;
    double width;
    double height;
} sg_render_rect;

typedef struct {
    double left;
    double top;
    double right;
    double bottom;
} sg_render_bounds;

// Optional tint and vibrance carry a has_ flag; the value is ignored without it.
typedef struct {
    int64_t turns;
    double exposure;
    double contrast;
    double saturation;
    double warmth;
    double tint;
    double vibrance;
    uint32_t has_tint;
    uint32_t has_vibrance;
    uint32_t has_finishing;
    uint32_t geometry_only;
    uint32_t monochrome;
} sg_render_settings;

// Run in this order: orientation, finishing geometry, crop, exposure, temperature,
// vibrance, colour controls, basic, curves, colour, finishing, fit.
typedef struct {
    uint32_t quarter_turns; // clockwise, 0 through 3
    uint32_t apply_exposure;
    uint32_t apply_temperature;
    uint32_t apply_vibrance;
    uint32_t apply_controls;
    uint32_t apply_finishing;
    double exposure;
    double neutral_temperature;
    double neutral_tint;
    double target_temperature;
    double target_tint;
    double vibrance;
    double contrast;
    double saturation;
} sg_render_steps;

typedef struct {
    double translate_x;
    double translate_y;
    double scale; // 1 unless resize is set
    uint32_t resize;
    uint32_t reserved; // always 0
} sg_render_fit;

int32_t sg_render_plan(const sg_render_settings *settings, sg_render_steps *result);

// Normalized top-left sensor corners to straightened, display-oriented bounds.
// Width and height are sensor pixels. Supported EXIF orientations are 1, 3, 6 and 8.
int32_t sg_render_framing(const sg_render_bounds *sensor, double degrees, int64_t width,
                          int64_t height, int64_t orientation, sg_render_bounds *result);

// Zero-angle crop in oriented source pixels, before final sizing.
sg_render_rect sg_render_framed_region(sg_render_bounds box, double width, double height, int64_t orientation);

// Straightened display dimensions in pixels before rounding.
sg_render_rect sg_render_framed_size(double width, double height);

// extent follows orientation and finishing geometry. center_y is measured downward.
int32_t sg_render_crop(const sg_render_rect *extent, double ratio, double center_x,
                       double center_y, sg_render_rect *result);

// Normalized position from a drag translation in display points. Travel is
// image length minus guide length on the same axis, positive right or down.
double sg_crop_position(double start, double delta, double travel);

// Long edges in pixels before decode, after decode and after cropping, before final fit.
typedef struct {
    double smooth;
    double rough;
    double gain;
} sg_grain;
sg_grain sg_render_grain(double native_edge, double decoded_edge, double crop_edge, double size, double mix);

// extent follows every filter. edge <= 0 keeps the full size.
bool sg_raw_preview_padding(double native_width, double native_height);
bool sg_raw_preview_interior(sg_render_rect *extent, uint32_t orientation);
int32_t sg_render_fit_edge(const sg_render_rect *extent, int64_t edge, sg_render_fit *result);

// Output pixels for the final extent, after translation and any resize.
int32_t sg_render_output(double width, double height, sg_render_rect *result);

#ifdef __cplusplus
}
#endif
#endif
