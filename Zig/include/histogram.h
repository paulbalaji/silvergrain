#ifndef SILVERGRAIN_HISTOGRAM_H
#define SILVERGRAIN_HISTOGRAM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Tightly packed RGBA8, alpha ignored. Writes 256 counts per channel, R then G then B.
// Buffers must not overlap. Returns 0 on success or 1 without writing on invalid input.
int32_t sg_histogram(const uint8_t *rgba, size_t byte_count, uint32_t *bins, size_t bin_count);

#ifdef __cplusplus
}
#endif
#endif
