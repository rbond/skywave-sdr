#ifndef SKYWAVE_SDRPLAY_BRIDGE_H
#define SKYWAVE_SDRPLAY_BRIDGE_H

#include <stdint.h>

typedef struct SkyRSP SkyRSP;
typedef struct {
    char serial[64];
    int available;
} SkyRSPDevice;

enum {
    SKY_RSP_NO_SDK = -1,
    SKY_RSP_NO_DRIVER = -2,
    SKY_RSP_VERSION = -3,
    SKY_RSP_UNAVAILABLE = -4,
    SKY_RSP_TIMEOUT = -5,
    SKY_RSP_REMOVED = -6,
    SKY_RSP_CANCELLED = -7,
    SKY_RSP_MEMORY = -8,
    SKY_RSP_OVERRUN = -9
};

int sky_rsp_discover(SkyRSPDevice *devices, unsigned capacity, unsigned *count);
int sky_rsp_open(const char *serial, SkyRSP **receiver);
int sky_rsp_start(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna, unsigned decimation);
int sky_rsp_start_wide_capture(SkyRSP *receiver, uint32_t frequency, int antenna);
int sky_rsp_start_aircraft(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna);
int sky_rsp_start_tv(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna);
int sky_rsp_start_sensors(SkyRSP *receiver, uint32_t frequency, int antenna);
int sky_rsp_start_gps(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna, int bias_t);
int sky_rsp_start_balloon(SkyRSP *receiver, uint32_t frequency, int antenna);
int sky_rsp_read(SkyRSP *receiver, uint8_t *buffer, unsigned bytes);
int sky_rsp_set_gain(SkyRSP *receiver, int lna_state, int automatic_if, int if_reduction);
int sky_rsp_set_filters(SkyRSP *receiver, int notch, uint32_t bandwidth, int dc, int iq);
int sky_rsp_overload(SkyRSP *receiver);
void sky_rsp_cancel(SkyRSP *receiver);
void sky_rsp_finish(SkyRSP *receiver);
void sky_rsp_close(SkyRSP *receiver);

#endif
