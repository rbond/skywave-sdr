#include "WideCaptureDSP.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

enum { rsp = 10000000, rtl = 2560000, fm = 2048000, hd = 1488375, count = 400003 };
static int16_t signed_iq[2 * count];
static uint8_t rtl_iq[2 * count], whole[2 * count], split[2 * count];

static size_t convert(SkyWideCapture *s, uint32_t rate, size_t offset, size_t n,
                      uint8_t *out, size_t capacity) {
    if (rate == rtl) return sky_wide_capture_process_u8(s, rtl_iq + 2 * offset, n, out, capacity);
    return sky_wide_capture_process(s, signed_iq + 2 * offset, n, out, capacity);
}

static void check_chunks(uint32_t rate, uint32_t target) {
    uint32_t random = 123;
    for (size_t i = 0; i < 2 * count; ++i) {
        random = 1664525 * random + 1013904223;
        signed_iq[i] = (int16_t)((int32_t)(random >> 16) - 32768);
        rtl_iq[i] = (uint8_t)(random >> 24);
    }
    SkyWideCapture *s = sky_wide_capture_create(rate, target);
    assert(s);
    size_t total = (uint64_t)count * target / rate;
    assert(convert(s, rate, 0, count, whole, total) == total);
    sky_wide_capture_destroy(s);

    s = sky_wide_capture_create(rate, target);
    assert(s);
    // Capacity failure and wrong input type must not advance the stream.
    assert(convert(s, rate, 0, count, split, total - 1) == 0);
    assert(convert(s, rate == rtl ? rsp : rtl, 0, count, split, count) == 0);
    static const size_t sizes[] = {1, 1, 1, 2, 5, 17, 47, 48, 95, 96, 97, 1023, 1024, 1025, 65536};
    size_t written = 0;
    for (size_t offset = 0, j = 0; offset < count; ++j) {
        size_t n = sizes[j % (sizeof(sizes) / sizeof(sizes[0]))];
        if (n > count - offset) n = count - offset;
        size_t expected = (offset + n) * target / rate;
        split[2 * expected] = 99;
        written += convert(s, rate, offset, n, split + 2 * written, expected - written);
        assert(written == expected && split[2 * expected] == 99);
        offset += n;
    }
    assert(written == total && !memcmp(whole, split, 2 * total));
    sky_wide_capture_destroy(s);
}

static void check_tone(uint32_t rate, uint32_t target, double hz, int pass) {
    const size_t n = 85023;
    const double tau = 6.283185307179586, amplitude = pass ? 24 : 96;
    for (size_t k = 0; k < n; ++k) {
        double angle = tau * hz * k / rate;
        double i = amplitude * cos(angle), q = amplitude * sin(angle);
        if (pass) {
            // A second, stronger signal is visible on the wide display but
            // should not reach the decoder. 4.8 MHz separates 94.9 and 99.7.
            double neighbor = copysign(rate == rsp ? 4800000 : 1200000, hz);
            double other = tau * neighbor * k / rate;
            i += 96 * cos(other);
            q += 96 * sin(other);
        }
        signed_iq[2 * k] = (int16_t)lround(i * 256);
        signed_iq[2 * k + 1] = (int16_t)lround(q * 256);
        rtl_iq[2 * k] = (uint8_t)lround(127.5 + i);
        rtl_iq[2 * k + 1] = (uint8_t)lround(127.5 + q);
    }
    SkyWideCapture *s = sky_wide_capture_create(rate, target);
    assert(s);
    size_t m = convert(s, rate, 0, n, whole, n);
    assert(m == n * target / rate);
    sky_wide_capture_destroy(s);
    // Demodulating the output at the expected signed frequency should leave
    // a constant phasor (up to the quantization noise of 8-bit IQ).
    double i = 0, q = 0, power = 0;
    for (size_t k = 64; k < m; ++k) {
        double angle = tau * hz * k / target;
        double a = whole[2 * k] - 127.5, b = whole[2 * k + 1] - 127.5;
        i += a * cos(angle) + b * sin(angle);
        q += b * cos(angle) - a * sin(angle);
        power += a * a + b * b;
    }
    double gain = hypot(i, q) / (m - 64);
    power /= m - 64;
    if (pass) {
        assert(fabs(gain - amplitude) < 0.5);
        assert(power - gain * gain < 1);
    } else {
        assert(power < 1);
    }
}

static void check_rate(uint32_t rate, uint32_t target) {
    SkyWideCapture *s = sky_wide_capture_create(rate, target);
    assert(s);
    // Exercise two seconds at software speed, including a short last block.
    size_t total = 0;
    clock_t start = clock();
    for (size_t remaining = 2 * rate; remaining; ) {
        size_t n = remaining > 65536 ? 65536 : remaining;
        total += convert(s, rate, 0, n, whole, n);
        remaining -= n;
    }
    double seconds = (double)(clock() - start) / CLOCKS_PER_SEC;
    assert(total == 2 * target);
    sky_wide_capture_destroy(s);
    printf("%u → %u IQ/s, %.3f CPU seconds per second of signal\n", rate, target, seconds / 2);
}

int main(void) {
    assert(!sky_wide_capture_create(0, fm) && !sky_wide_capture_create(rsp, 0));
    uint32_t rates[] = {rsp, rtl}, targets[] = {fm, hd};
    for (int a = 0; a < 2; ++a) {
        for (int b = 0; b < 2; ++b) {
            uint32_t rate = rates[a], target = targets[b];
            check_chunks(rate, target);
            for (int sign = -1; sign <= 1; sign += 2) {
                check_tone(rate, target, sign * 56789, 1);
                check_tone(rate, target, sign * 200000, 1);
                check_tone(rate, target, sign * (target * 0.51), 0);
                check_tone(rate, target, sign * (rate == rsp ? 4800000 : 1200000), 0);
                if (rate == rsp) check_tone(rate, target, sign * (target + 100000.0), 0);
            }
            check_rate(rate, target);
        }
    }
    puts("Wide Capture DSP checks passed");
}
