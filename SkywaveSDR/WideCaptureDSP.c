#include "WideCaptureDSP.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#endif

enum { rsp_rate = 10000000, rtl_rate = 2560000, hd_rate = 1488375, fm_rate = 2048000 };
enum { max_taps = 96, phases = 256, block = 1024 };

struct SkyWideCapture {
    uint32_t input_rate, output_rate, credit;
    int taps;
    int16_t buffer[2 * (max_taps - 1 + block)];
    int16_t kernel[phases + 1][max_taps];
};

SkyWideCapture *sky_wide_capture_create(uint32_t input_rate, uint32_t output_rate) {
    if (input_rate != rsp_rate && input_rate != rtl_rate) return NULL;
    if (output_rate != hd_rate && output_rate != fm_rate) return NULL;
    SkyWideCapture *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->input_rate = input_rate;
    s->output_rate = output_rate;
    const int taps = input_rate == rsp_rate ? max_taps : 48;
    s->taps = taps;

    // Fractional-delay Blackman-windowed sinc. Preserve the HD sidebands
    // through ±200 kHz and suppress aliases by the respective output Nyquist.
    const double cutoff_hz = input_rate == rsp_rate ? (output_rate == hd_rate ? 450000 : 700000)
                                                   : (output_rate == hd_rate ? 560000 : 820000);
    const double cutoff = cutoff_hz / input_rate;
    const double pi = 3.141592653589793;
    for (int p = 0; p <= phases; ++p) {
        double weights[max_taps], sum = 0;
        for (int k = 0; k < taps; ++k) {
            double x = k - taps / 2 + (double)p / (double)phases;
            double angle = 2 * pi * x / taps;
            double window = 0.42 + 0.5 * cos(angle) + 0.08 * cos(2 * angle);
            double sinc = x == 0 ? 2 * cutoff : sin(2 * pi * cutoff * x) / (pi * x);
            weights[k] = window * sinc;
            sum += weights[k];
        }
        // Unit DC gain in Q15. Bound the worst-case dot product so even
        // a clipped input cannot overflow a signed 32-bit accumulator.
        int norm = 0, correction = 32768;
        for (int k = 0; k < taps; ++k) {
            int value = (int)lround(weights[k] * 32768 / sum);
            s->kernel[p][k] = (int16_t)value;
            correction -= value;
            norm += abs(value);
        }
        if (norm + abs(correction) >= 65536) { free(s); return NULL; }
        s->kernel[p][taps / 2] += correction;
    }
    return s;
}

void sky_wide_capture_destroy(SkyWideCapture *converter) {
    free(converter);
}

// Same signed-16 to offset-8 scaling as the narrow SDRplay stream, with
// saturation for FIR overshoot. Shift out 15 fractional bits and 8 low bits.
static inline uint8_t quantize(int32_t value) {
    int sample = (value >> 23) + 128;
    return (uint8_t)(sample < 0 ? 0 : sample > 255 ? 255 : sample);
}

static inline void convolve(const int16_t *src, const int16_t *coeff, int taps, uint8_t *out) {
#if defined(__aarch64__)
    int32x4_t i = vdupq_n_s32(0), q = vdupq_n_s32(0);
    for (int k = 0; k < taps; k += 8) {
        int16x8_t h = vld1q_s16(coeff + k);
        int16x8x2_t pair = vld2q_s16(src + 2 * k);
        i = vmlal_s16(i, vget_low_s16(pair.val[0]), vget_low_s16(h));
        q = vmlal_s16(q, vget_low_s16(pair.val[1]), vget_low_s16(h));
        i = vmlal_high_s16(i, pair.val[0], h);
        q = vmlal_high_s16(q, pair.val[1], h);
    }
    out[0] = quantize(vaddvq_s32(i));
    out[1] = quantize(vaddvq_s32(q));
#else
    int32_t i = 0, q = 0;
    for (int k = 0; k < taps; ++k) {
        i += coeff[k] * src[2 * k];
        q += coeff[k] * src[2 * k + 1];
    }
    out[0] = quantize(i);
    out[1] = quantize(q);
#endif
}

static size_t process(SkyWideCapture *s, const int16_t *iq, const uint8_t *u8,
                      size_t count, uint8_t *out, size_t capacity) {
    if (!out || count > (UINT64_MAX - s->input_rate) / s->output_rate) return 0;
    uint64_t scaled = (uint64_t)count * s->output_rate + s->credit;
    if (scaled / s->input_rate > capacity) return 0;

    const size_t history = 2 * (size_t)(s->taps - 1);
    int16_t *src = s->buffer + history;
    size_t produced = 0;
    while (count) {
        uint32_t n = count < block ? (uint32_t)count : block;
        if (u8) {
            // Expand around the midpoint between 127 and 128.
            for (uint32_t k = 0; k < 2 * n; ++k) src[k] = (int16_t)(u8[k] * 256 - 32640);
            u8 += 2 * n;
        } else {
            memcpy(src, iq, 2 * n * sizeof(*iq));
            iq += 2 * n;
        }
        // Integer clock across calls. Only the FIR interpolation is rounded
        // to the nearest phase. Each kernel ends on the first input at or
        // after the output instant. One block fits a 32-bit clock.
        uint32_t end = n * s->output_rate;
        for (uint32_t next = s->input_rate - s->credit; next <= end; next += s->input_rate) {
            uint32_t last = (next - 1) / s->output_rate;
            uint32_t delay = (last + 1) * s->output_rate - next;
            uint32_t p = (delay * phases + s->output_rate / 2) / s->output_rate;
            convolve(s->buffer + 2 * last, s->kernel[p], s->taps, out + 2 * produced);
            ++produced;
        }
        s->credit = (s->credit + end) % s->input_rate;
        memmove(s->buffer, s->buffer + 2 * n, history * sizeof(*src));
        count -= n;
    }
    return produced;
}

size_t sky_wide_capture_process(SkyWideCapture *s, const int16_t *iq,
                           size_t count, uint8_t *out, size_t capacity) {
    if (!s || !iq || s->input_rate != rsp_rate) return 0;
    return process(s, iq, NULL, count, out, capacity);
}

size_t sky_wide_capture_process_u8(SkyWideCapture *s, const uint8_t *iq,
                              size_t count, uint8_t *out, size_t capacity) {
    if (!s || !iq || s->input_rate != rtl_rate) return 0;
    return process(s, NULL, iq, count, out, capacity);
}
