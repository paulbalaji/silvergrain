#ifndef SILVERGRAIN_CAPTURE_H
#define SILVERGRAIN_CAPTURE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Inputs are UTF-8 byte spans without terminators. Times are EXIF camera
// wall clocks (YYYY:MM:DD HH:MM:SS). Returned timestamps are exactly 19 bytes.
#define SG_CAPTURE_SKIP 0
#define SG_CAPTURE_RESTORE 1
#define SG_CAPTURE_SHIFT 2
typedef struct {
    int32_t action;
    uint8_t timestamp[19]; // valid only for SG_CAPTURE_SHIFT
} sg_capture_result;

bool sg_capture_align(const uint8_t *reference, size_t reference_len,
                      const uint8_t *target, size_t target_len, int64_t *seconds);
sg_capture_result sg_capture_adjust(const uint8_t *original, size_t original_len,
                                    const uint8_t *displayed, size_t displayed_len,
                                    bool reset, int64_t seconds);

#ifdef __cplusplus
}
#endif
#endif
