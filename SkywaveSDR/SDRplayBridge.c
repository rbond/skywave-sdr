#include "SDRplayBridge.h"

#if __has_include(<sdrplay_api.h>)
#include <sdrplay_api.h>
#elif __has_include("/usr/local/include/sdrplay_api.h")
#include "/usr/local/include/sdrplay_api.h"
#endif

#ifdef SDRPLAY_API_VERSION
#include <dlfcn.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#define RING_BYTES (1u << 19)
#define TV_RING_BYTES (1u << 25)

static struct {
    void *library;
    unsigned clients;
    pthread_mutex_t lock;
    sdrplay_api_Open_t Open;
    sdrplay_api_Close_t Close;
    sdrplay_api_ApiVersion_t ApiVersion;
    sdrplay_api_LockDeviceApi_t LockDeviceApi;
    sdrplay_api_UnlockDeviceApi_t UnlockDeviceApi;
    sdrplay_api_GetDevices_t GetDevices;
    sdrplay_api_SelectDevice_t SelectDevice;
    sdrplay_api_ReleaseDevice_t ReleaseDevice;
    sdrplay_api_GetDeviceParams_t GetDeviceParams;
    sdrplay_api_Init_t Init;
    sdrplay_api_Uninit_t Uninit;
    sdrplay_api_Update_t Update;
} api = {.lock = PTHREAD_MUTEX_INITIALIZER};

struct SkyRSP {
    sdrplay_api_DeviceT device;
    sdrplay_api_DeviceParamsT *params;
    pthread_mutex_t lock;
    pthread_cond_t ready;
    uint8_t narrow_ring[RING_BYTES];
    uint8_t *wide_ring;
    uint8_t *ring;
    unsigned ring_bytes;
    unsigned sample_bytes;
    unsigned head, count;
    int terminal;
    int selected;
    int streaming;
    bool wide_capture;
    int overload;
    sdrplay_api_Bw_MHzT profile_bandwidth;
    sdrplay_api_Bw_MHzT filter_bandwidth;
    sdrplay_api_GainT default_gain;
    sdrplay_api_CallbackFnsT callbacks;
};

static int load_library(void) {
    api.library = dlopen("/usr/local/lib/libsdrplay_api.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!api.library) return SKY_RSP_NO_DRIVER;
#define LOAD(name) \
    do { api.name = (sdrplay_api_##name##_t)dlsym(api.library, "sdrplay_api_" #name); \
         if (!api.name) goto incompatible; } while (0)
    LOAD(Open); LOAD(Close); LOAD(ApiVersion); LOAD(LockDeviceApi); LOAD(UnlockDeviceApi);
    LOAD(GetDevices); LOAD(SelectDevice); LOAD(ReleaseDevice); LOAD(GetDeviceParams);
    LOAD(Init); LOAD(Uninit); LOAD(Update);
#undef LOAD
    return 0;

incompatible:
    dlclose(api.library);
    api.library = NULL;
    return SKY_RSP_VERSION;
}

static int acquire_api(void) {
    pthread_mutex_lock(&api.lock);
    int result = api.library ? 0 : load_library();
    if (!result && !api.clients) {
        result = api.Open();
        if (!result) {
            float version = 0;
            result = api.ApiVersion(&version);
            if (!result && fabsf(version - SDRPLAY_API_VERSION) > 0.001f) result = SKY_RSP_VERSION;
            if (result) api.Close();
        }
    }
    if (!result) api.clients++;
    pthread_mutex_unlock(&api.lock);
    return result;
}

static void release_api(void) {
    pthread_mutex_lock(&api.lock);
    if (--api.clients == 0) api.Close();
    pthread_mutex_unlock(&api.lock);
}

int sky_rsp_discover(SkyRSPDevice *devices, unsigned capacity, unsigned *count) {
    *count = 0;
    int result = acquire_api();
    if (result) return result;
    sdrplay_api_DeviceT found[SDRPLAY_MAX_DEVICES] = {0};
    unsigned total = 0;
    pthread_mutex_lock(&api.lock);
    result = api.LockDeviceApi();
    if (!result) {
        result = api.GetDevices(found, &total, SDRPLAY_MAX_DEVICES);
        api.UnlockDeviceApi();
    }
    pthread_mutex_unlock(&api.lock);
    if (!result) {
        for (unsigned index = 0; index < total && *count < capacity; index++) {
            if (found[index].hwVer != SDRPLAY_RSP2_ID) continue;
            SkyRSPDevice *device = &devices[(*count)++];
            strlcpy(device->serial, found[index].SerNo, sizeof(device->serial));
            device->available = found[index].valid != 0;
        }
    }
    release_api();
    return result;
}

int sky_rsp_open(const char *serial, SkyRSP **receiver) {
    *receiver = NULL;
    int result = acquire_api();
    if (result) return result;
    SkyRSP *connection = calloc(1, sizeof(*connection));
    if (!connection) { release_api(); return SKY_RSP_MEMORY; }
    pthread_mutex_init(&connection->lock, NULL);
    pthread_cond_init(&connection->ready, NULL);
    pthread_mutex_lock(&api.lock);
    result = api.LockDeviceApi();
    if (!result) {
        sdrplay_api_DeviceT found[SDRPLAY_MAX_DEVICES] = {0};
        unsigned count = 0;
        result = api.GetDevices(found, &count, SDRPLAY_MAX_DEVICES);
        if (!result) {
            result = SKY_RSP_UNAVAILABLE;
            for (unsigned index = 0; index < count; index++) {
                if (found[index].hwVer != SDRPLAY_RSP2_ID || !found[index].valid ||
                    strcmp(found[index].SerNo, serial) != 0) continue;
                connection->device = found[index];
                result = api.SelectDevice(&connection->device);
                connection->selected = result == 0;
                break;
            }
        }
        api.UnlockDeviceApi();
    }
    pthread_mutex_unlock(&api.lock);
    if (!result) result = api.GetDeviceParams(connection->device.dev, &connection->params);
    if (!result && (!connection->params || !connection->params->devParams || !connection->params->rxChannelA)) {
        result = SKY_RSP_UNAVAILABLE;
    }
    if (result) {
        sky_rsp_close(connection);
        return result;
    }
    connection->default_gain = connection->params->rxChannelA->tunerParams.gain;
    *receiver = connection;
    return 0;
}

static void stream_callback(short *i, short *q, sdrplay_api_StreamCbParamsT *params,
                            unsigned samples, unsigned reset, void *context) {
    SkyRSP *receiver = context;
    (void)params;
    pthread_mutex_lock(&receiver->lock);
    if (!receiver->terminal && i && q) {
        unsigned sample_bytes = receiver->sample_bytes;
        unsigned mask = receiver->ring_bytes - 1;
        if (samples > (receiver->ring_bytes - receiver->count) / sample_bytes && sample_bytes == 4) {
            receiver->terminal = SKY_RSP_OVERRUN;
            pthread_cond_signal(&receiver->ready);
            pthread_mutex_unlock(&receiver->lock);
            return;
        }
        if (reset || samples > (receiver->ring_bytes - receiver->count) / sample_bytes) receiver->head = receiver->count = 0;
        if (samples > receiver->ring_bytes / sample_bytes) samples = receiver->ring_bytes / sample_bytes;
        unsigned tail = (receiver->head + receiver->count) & mask;
        for (unsigned n = 0; n < samples; n++) {
            if (sample_bytes == 4) {
                memcpy(receiver->ring + tail, i + n, sizeof(int16_t));
                memcpy(receiver->ring + tail + 2, q + n, sizeof(int16_t));
            } else {
                receiver->ring[tail] = (uint8_t)(((int)i[n] + 32768) >> 8);
                receiver->ring[tail + 1] = (uint8_t)(((int)q[n] + 32768) >> 8);
            }
            tail = (tail + sample_bytes) & mask;
        }
        receiver->count += samples * sample_bytes;
        pthread_cond_signal(&receiver->ready);
    }
    pthread_mutex_unlock(&receiver->lock);
}

static void event_callback(sdrplay_api_EventT event, sdrplay_api_TunerSelectT tuner,
                           sdrplay_api_EventParamsT *params, void *context) {
    SkyRSP *receiver = context;
    if (event == sdrplay_api_PowerOverloadChange) {
        pthread_mutex_lock(&receiver->lock);
        receiver->overload = params && params->powerOverloadParams.powerOverloadChangeType == sdrplay_api_Overload_Detected;
        pthread_mutex_unlock(&receiver->lock);
        api.Update(receiver->device.dev, tuner, sdrplay_api_Update_Ctrl_OverloadMsgAck, sdrplay_api_Update_Ext1_None);
    } else if (event == sdrplay_api_DeviceRemoved || event == sdrplay_api_DeviceFailure) {
        pthread_mutex_lock(&receiver->lock);
        receiver->terminal = SKY_RSP_REMOVED;
        pthread_cond_signal(&receiver->ready);
        pthread_mutex_unlock(&receiver->lock);
    }
}

static int start_stream(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna,
                        unsigned decimation, sdrplay_api_Bw_MHzT bandwidth, unsigned sample_bytes, int bias_t,
                        bool aircraft) {
    int wideband = sample_bytes == 4 && (decimation == 1 || aircraft);
    pthread_mutex_lock(&receiver->lock);
    receiver->head = receiver->count = 0;
    receiver->overload = 0;
    int terminal = receiver->terminal;
    pthread_mutex_unlock(&receiver->lock);
    if (terminal) return terminal;
    if (wideband && !receiver->wide_ring) {
        receiver->wide_ring = malloc(TV_RING_BYTES);
        if (!receiver->wide_ring) return SKY_RSP_MEMORY;
    }
    receiver->ring = wideband ? receiver->wide_ring : receiver->narrow_ring;
    receiver->ring_bytes = wideband ? TV_RING_BYTES : RING_BYTES;
    receiver->sample_bytes = sample_bytes;

    sdrplay_api_RxChannelParamsT *channel = receiver->params->rxChannelA;
    receiver->params->devParams->fsFreq.fsHz = sample_rate;
    channel->tunerParams.rfFreq.rfHz = frequency;
    channel->tunerParams.ifType = sdrplay_api_IF_Zero;
    receiver->profile_bandwidth = bandwidth;
    channel->tunerParams.bwType = receiver->filter_bandwidth ? receiver->filter_bandwidth : bandwidth;
    channel->tunerParams.gain.LNAstate = receiver->default_gain.LNAstate;
    channel->tunerParams.gain.gRdB = receiver->default_gain.gRdB;
    channel->ctrlParams.decimation.enable = decimation > 1;
    channel->ctrlParams.decimation.decimationFactor = decimation;
    channel->ctrlParams.decimation.wideBandSignal = 0;
    channel->ctrlParams.adsbMode = aircraft ? sdrplay_api_ADSB_NO_DECIMATION_LOWPASS : sdrplay_api_ADSB_DECIMATION;
    channel->ctrlParams.agc.enable = sdrplay_api_AGC_50HZ;
    channel->rsp2TunerParams.antennaSel = antenna == 1 ? sdrplay_api_Rsp2_ANTENNA_B : sdrplay_api_Rsp2_ANTENNA_A;
    channel->rsp2TunerParams.amPortSel = antenna == 2 ? sdrplay_api_Rsp2_AMPORT_1 : sdrplay_api_Rsp2_AMPORT_2;
    channel->rsp2TunerParams.biasTEnable = bias_t && antenna == 1;

    receiver->callbacks = (sdrplay_api_CallbackFnsT){.StreamACbFn = stream_callback, .EventCbFn = event_callback};
    int result = api.Init(receiver->device.dev, &receiver->callbacks, receiver);
    receiver->streaming = result == 0;
    return result;
}

int sky_rsp_start(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna, unsigned decimation) {
    sdrplay_api_Bw_MHzT bandwidth = sdrplay_api_BW_1_536;
    if (decimation == 2) bandwidth = sdrplay_api_BW_0_600;
    if (decimation == 16) bandwidth = sdrplay_api_BW_0_200;
    return start_stream(receiver, frequency, sample_rate, antenna, decimation, bandwidth, 2, 0, false);
}

int sky_rsp_start_wide_capture(SkyRSP *receiver, uint32_t frequency, int antenna) {
    // The outer MHz on either side of the sampled spectrum is in the
    // transition band of the widest RSP2 IF filter. Keep the native I/Q.
    int result = start_stream(receiver, frequency, 10000000, antenna, 1, sdrplay_api_BW_8_000, 4, 0, false);
    receiver->wide_capture = result == 0;
    return result;
}

int sky_rsp_start_aircraft(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna) {
    // SDRplay's zero-IF ADS-B profile samples at 8 MS/s and decimates by four.
    const unsigned decimation = 4;
    return start_stream(receiver, frequency, sample_rate * decimation, antenna, decimation,
                        sdrplay_api_BW_5_000, 4, 0, true);
}

int sky_rsp_start_tv(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna) {
    return start_stream(receiver, frequency, sample_rate, antenna, 1, sdrplay_api_BW_8_000, 4, 0, false);
}

int sky_rsp_start_sensors(SkyRSP *receiver, uint32_t frequency, int antenna) {
    // The SDRplay API filters and decimates 2 MS/s to the decoder's 250 kS/s input.
    return start_stream(receiver, frequency, 2000000, antenna, 8, sdrplay_api_BW_0_200, 4, 0, false);
}

int sky_rsp_start_gps(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna, int bias_t) {
    sdrplay_api_Bw_MHzT bandwidth = sdrplay_api_BW_1_536;
    if (sample_rate >= 10000000) bandwidth = sdrplay_api_BW_8_000;
    else if (sample_rate >= 6000000) bandwidth = sdrplay_api_BW_5_000;
    return start_stream(receiver, frequency, sample_rate, antenna, 1, bandwidth, 4, bias_t, false);
}

int sky_rsp_start_balloon(SkyRSP *receiver, uint32_t frequency, int antenna) {
    return start_stream(receiver, frequency, 2304000, antenna, 16, sdrplay_api_BW_0_200, 4, 0, false);
}

int sky_rsp_set_gain(SkyRSP *receiver, int lna_state, int automatic_if, int if_reduction) {
    sdrplay_api_RxChannelParamsT *channel = receiver->params->rxChannelA;
    sdrplay_api_GainT *gain = &channel->tunerParams.gain;
    const sdrplay_api_GainT previous = *gain;
    const sdrplay_api_AgcControlT previous_agc = channel->ctrlParams.agc.enable;
    gain->LNAstate = lna_state < 0 ? receiver->default_gain.LNAstate : (unsigned char)lna_state;
    gain->gRdB = automatic_if ? receiver->default_gain.gRdB : if_reduction;
    channel->ctrlParams.agc.enable = automatic_if ? sdrplay_api_AGC_50HZ : sdrplay_api_AGC_DISABLE;
    sdrplay_api_ReasonForUpdateT changes = sdrplay_api_Update_Tuner_Gr;
    if (previous_agc != channel->ctrlParams.agc.enable) changes |= sdrplay_api_Update_Ctrl_Agc;
    int result = api.Update(receiver->device.dev, receiver->device.tuner, changes, sdrplay_api_Update_Ext1_None);
    if (result) {
        gain->LNAstate = previous.LNAstate;
        gain->gRdB = previous.gRdB;
        channel->ctrlParams.agc.enable = previous_agc;
    }
    return result;
}

int sky_rsp_set_filters(SkyRSP *receiver, int notch, uint32_t bandwidth, int dc, int iq) {
    sdrplay_api_RxChannelParamsT *channel = receiver->params->rxChannelA;
    sdrplay_api_Bw_MHzT bw = receiver->profile_bandwidth;
    switch (bandwidth) {
        case 0: break;
        case 200000: bw = sdrplay_api_BW_0_200; break;
        case 300000: bw = sdrplay_api_BW_0_300; break;
        case 600000: bw = sdrplay_api_BW_0_600; break;
        case 1536000: bw = sdrplay_api_BW_1_536; break;
        default: return sdrplay_api_InvalidParam;
    }
    sdrplay_api_Bw_MHzT previous_bw = channel->tunerParams.bwType;
    sdrplay_api_DcOffsetT previous_dc = channel->ctrlParams.dcOffset;
    unsigned char previous_notch = channel->rsp2TunerParams.rfNotchEnable;
    channel->tunerParams.bwType = bw;
    channel->ctrlParams.dcOffset.DCenable = !!dc;
    channel->ctrlParams.dcOffset.IQenable = !!iq;
    channel->rsp2TunerParams.rfNotchEnable = !!notch;
    // Before Init these are plain parameter edits. This prevents a previous
    // tuning's notch/correction settings from leaking into the next capture.
    int result = receiver->streaming ? api.Update(receiver->device.dev, receiver->device.tuner,
        sdrplay_api_Update_Tuner_BwType | sdrplay_api_Update_Ctrl_DCoffsetIQimbalance | sdrplay_api_Update_Rsp2_RfNotchControl,
        sdrplay_api_Update_Ext1_None) : 0;
    if (result) {
        channel->tunerParams.bwType = previous_bw;
        channel->ctrlParams.dcOffset = previous_dc;
        channel->rsp2TunerParams.rfNotchEnable = previous_notch;
    } else {
        receiver->filter_bandwidth = bandwidth ? bw : 0;
    }
    return result;
}

int sky_rsp_overload(SkyRSP *receiver) {
    pthread_mutex_lock(&receiver->lock);
    int overload = receiver->overload;
    pthread_mutex_unlock(&receiver->lock);
    return overload;
}

int sky_rsp_read(SkyRSP *receiver, uint8_t *buffer, unsigned bytes) {
    pthread_mutex_lock(&receiver->lock);
    while (receiver->count < bytes && !receiver->terminal) {
        struct timespec timeout = {.tv_sec = 3};
        if (pthread_cond_timedwait_relative_np(&receiver->ready, &receiver->lock, &timeout) == ETIMEDOUT) {
            receiver->terminal = SKY_RSP_TIMEOUT;
        }
    }
    int result = receiver->terminal;
    if (!result) {
        unsigned first = receiver->ring_bytes - receiver->head;
        if (first > bytes) first = bytes;
        memcpy(buffer, receiver->ring + receiver->head, first);
        memcpy(buffer + first, receiver->ring, bytes - first);
        receiver->head = (receiver->head + bytes) & (receiver->ring_bytes - 1);
        receiver->count -= bytes;
    }
    pthread_mutex_unlock(&receiver->lock);
    return result;
}

void sky_rsp_cancel(SkyRSP *receiver) {
    pthread_mutex_lock(&receiver->lock);
    if (!receiver->terminal) receiver->terminal = SKY_RSP_CANCELLED;
    pthread_cond_signal(&receiver->ready);
    pthread_mutex_unlock(&receiver->lock);
}

void sky_rsp_finish(SkyRSP *receiver) {
    if (receiver->streaming) {
        sdrplay_api_Rsp2TunerParamsT *tuner = &receiver->params->rxChannelA->rsp2TunerParams;
        if (tuner->biasTEnable) {
            tuner->biasTEnable = 0;
            api.Update(receiver->device.dev, receiver->device.tuner, sdrplay_api_Update_Rsp2_BiasTControl,
                       sdrplay_api_Update_Ext1_None);
        }
        api.Uninit(receiver->device.dev);
        receiver->streaming = 0;
        if (receiver->wide_capture) {
            // Let the same lease retry at normal speed after a wide stream
            // stalls. Preserve cancellation, removal and device failure.
            receiver->wide_capture = false;
            pthread_mutex_lock(&receiver->lock);
            if (receiver->terminal == SKY_RSP_OVERRUN || receiver->terminal == SKY_RSP_TIMEOUT)
                receiver->terminal = 0;
            pthread_mutex_unlock(&receiver->lock);
        }
    }
}

void sky_rsp_close(SkyRSP *receiver) {
    sky_rsp_finish(receiver);
    pthread_mutex_lock(&api.lock);
    if (receiver->selected && api.LockDeviceApi() == 0) {
        api.ReleaseDevice(&receiver->device);
        api.UnlockDeviceApi();
    }
    pthread_mutex_unlock(&api.lock);
    release_api();
    pthread_cond_destroy(&receiver->ready);
    pthread_mutex_destroy(&receiver->lock);
    free(receiver->wide_ring);
    free(receiver);
}

#else
int sky_rsp_discover(SkyRSPDevice *devices, unsigned capacity, unsigned *count) {
    (void)devices; (void)capacity; *count = 0; return SKY_RSP_NO_SDK;
}
int sky_rsp_open(const char *serial, SkyRSP **receiver) { (void)serial; *receiver = 0; return SKY_RSP_NO_SDK; }
int sky_rsp_start_wide_capture(SkyRSP *receiver, uint32_t frequency, int antenna) {
    (void)receiver; (void)frequency; (void)antenna; return SKY_RSP_NO_SDK;
}
int sky_rsp_start_aircraft(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna) {
    (void)receiver; (void)frequency; (void)sample_rate; (void)antenna; return SKY_RSP_NO_SDK;
}
int sky_rsp_start_tv(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna) {
    (void)receiver; (void)frequency; (void)sample_rate; (void)antenna; return SKY_RSP_NO_SDK;
}
int sky_rsp_start_sensors(SkyRSP *receiver, uint32_t frequency, int antenna) {
    (void)receiver; (void)frequency; (void)antenna; return SKY_RSP_NO_SDK;
}
int sky_rsp_start_gps(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna, int bias_t) {
    (void)receiver; (void)frequency; (void)sample_rate; (void)antenna; (void)bias_t; return SKY_RSP_NO_SDK;
}
int sky_rsp_start_balloon(SkyRSP *receiver, uint32_t frequency, int antenna) {
    (void)receiver; (void)frequency; (void)antenna; return SKY_RSP_NO_SDK;
}
int sky_rsp_start(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna, unsigned decimation) {
    (void)receiver; (void)frequency; (void)sample_rate; (void)antenna; (void)decimation; return SKY_RSP_NO_SDK;
}
int sky_rsp_read(SkyRSP *receiver, uint8_t *buffer, unsigned bytes) {
    (void)receiver; (void)buffer; (void)bytes; return SKY_RSP_NO_SDK;
}
int sky_rsp_set_gain(SkyRSP *receiver, int lna_state, int automatic_if, int if_reduction) {
    (void)receiver; (void)lna_state; (void)automatic_if; (void)if_reduction; return SKY_RSP_NO_SDK;
}
int sky_rsp_set_filters(SkyRSP *receiver, int notch, uint32_t bandwidth, int dc, int iq) {
    (void)receiver; (void)notch; (void)bandwidth; (void)dc; (void)iq; return SKY_RSP_NO_SDK;
}
int sky_rsp_overload(SkyRSP *receiver) { (void)receiver; return 0; }
void sky_rsp_cancel(SkyRSP *receiver) { (void)receiver; }
void sky_rsp_finish(SkyRSP *receiver) { (void)receiver; }
void sky_rsp_close(SkyRSP *receiver) { (void)receiver; }
#endif
