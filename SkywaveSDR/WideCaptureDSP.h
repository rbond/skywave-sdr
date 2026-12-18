#ifndef SKYWAVE_WIDE_CAPTURE_DSP_H
#define SKYWAVE_WIDE_CAPTURE_DSP_H

#include <stddef.h>
#include <stdint.h>

typedef struct SkyWideCapture SkyWideCapture;

// One converter per stream, recreated on each retune. Input is SDRplay
// (10 MS/s signed 16-bit) or RTL (2.56 MS/s unsigned 8-bit). Output is
// unsigned 8-bit at 2,048,000 (analog) or 1,488,375 (HD) complex samples/s.
SkyWideCapture *sky_wide_capture_create(uint32_t input_rate, uint32_t output_rate);
void sky_wide_capture_destroy(SkyWideCapture *converter);

// Both buffers are interleaved I,Q. All counts (including the return value)
// are IQ pairs. Capacity of ceil(input_complex_count * output_rate / input_rate)
// always suffices. Insufficient capacity returns 0 without consuming input.
size_t sky_wide_capture_process(SkyWideCapture *converter, const int16_t *iq,
                           size_t input_complex_count, uint8_t *out, size_t capacity_complex);
size_t sky_wide_capture_process_u8(SkyWideCapture *converter, const uint8_t *iq,
                              size_t input_complex_count, uint8_t *out, size_t capacity_complex);

#endif
