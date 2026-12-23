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

#ifdef __cplusplus
}
#endif
#endif
