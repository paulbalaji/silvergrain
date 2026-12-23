#ifndef SILVERGRAIN_CURVE_H
#define SILVERGRAIN_CURVE_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    double x;
    double y;
} sg_curve_point;

// Synchronous calls, no allocation and no retained pointers. Caller owns
// aligned, non-overlapping buffers. Counts are in elements. Knots must be
// finite. 0 = success, 1 = invalid arguments with the output untouched.

// Shape-preserving cubic Hermite sample. An empty curve is a step from 0 to 1
// for input above 0, and points may be NULL only when count is 0.
int32_t sg_curve_sample(const sg_curve_point *points, size_t count,
                        double input, double *result);

// Five curves stored back to back in points: regions, composite, red, green,
// blue. counts holds their lengths and must sum to point_count. A regions
// length of 0 skips that stage. Output is 1024 interleaved RGB samples.
int32_t sg_curve_lut(const sg_curve_point *points, size_t point_count,
                     const size_t *counts, size_t curve_count,
                     float *out, size_t out_count);

#ifdef __cplusplus
}
#endif
#endif
