#ifndef SILVERGRAIN_DELIVERY_H
#define SILVERGRAIN_DELIVERY_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Decimal start + zero-based index, optionally padded to at least four digits.
// Returns 1...19 bytes without a terminator, or zero without writing if the
// sequence is outside 1...INT64_MAX or the buffer is missing or too small.
size_t sg_delivery_sequence(int64_t start, size_t index, bool padded,
                            uint8_t *output, size_t capacity);

// Decimal kilobytes. Zero signals nonpositive input or overflow.
int64_t sg_delivery_bytes(int64_t kilobytes);

// Whether the Lightroom-matched renderer keeps every edit and agrees with
// the lens switch, if this photo has one. Ignore crop and rotation in edited.
bool sg_delivery_match(bool edited, bool adjustable, bool lens, bool corrects);

typedef struct {
    uint8_t low, high, current;
} sg_jpeg_search;

// Try the exact ceiling (0.10...1), then binary search lower whole percentages.
// Call next with the measured result of each encode. Retain the last fitting
// buffer. At most eight probes. Zero means invalid input or no more probes.
double sg_jpeg_begin(sg_jpeg_search *search, double ceiling);
double sg_jpeg_next(sg_jpeg_search *search, bool fits);

#ifdef __cplusplus
}
#endif
#endif
