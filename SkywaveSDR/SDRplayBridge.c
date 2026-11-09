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
#include <stdlib.h>
#include <string.h>

#define RING_BYTES (1u << 19)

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
    uint8_t ring[RING_BYTES];
    unsigned head, count;
    int terminal;
    int selected;
    int streaming;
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
    *receiver = connection;
    return 0;
}

static void stream_callback(short *i, short *q, sdrplay_api_StreamCbParamsT *params,
                            unsigned samples, unsigned reset, void *context) {
    SkyRSP *receiver = context;
    (void)params;
    pthread_mutex_lock(&receiver->lock);
    if (!receiver->terminal && i && q) {
        if (reset || samples > (RING_BYTES - receiver->count) / 2) receiver->head = receiver->count = 0;
        if (samples > RING_BYTES / 2) samples = RING_BYTES / 2;
        unsigned tail = (receiver->head + receiver->count) & (RING_BYTES - 1);
        for (unsigned n = 0; n < samples; n++) {
            receiver->ring[tail] = (uint8_t)(((int)i[n] + 32768) >> 8);
            receiver->ring[tail + 1] = (uint8_t)(((int)q[n] + 32768) >> 8);
            tail = (tail + 2) & (RING_BYTES - 1);
        }
        receiver->count += samples * 2;
        pthread_cond_signal(&receiver->ready);
    }
    pthread_mutex_unlock(&receiver->lock);
}

static void event_callback(sdrplay_api_EventT event, sdrplay_api_TunerSelectT tuner,
                           sdrplay_api_EventParamsT *params, void *context) {
    SkyRSP *receiver = context;
    (void)params;
    if (event == sdrplay_api_PowerOverloadChange) {
        api.Update(receiver->device.dev, tuner, sdrplay_api_Update_Ctrl_OverloadMsgAck, sdrplay_api_Update_Ext1_None);
    } else if (event == sdrplay_api_DeviceRemoved || event == sdrplay_api_DeviceFailure) {
        pthread_mutex_lock(&receiver->lock);
        receiver->terminal = SKY_RSP_REMOVED;
        pthread_cond_signal(&receiver->ready);
        pthread_mutex_unlock(&receiver->lock);
    }
}

int sky_rsp_start(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna, unsigned decimation) {
    pthread_mutex_lock(&receiver->lock);
    receiver->head = receiver->count = 0;
    int terminal = receiver->terminal;
    pthread_mutex_unlock(&receiver->lock);
    if (terminal) return terminal;

    sdrplay_api_RxChannelParamsT *channel = receiver->params->rxChannelA;
    receiver->params->devParams->fsFreq.fsHz = sample_rate;
    channel->tunerParams.rfFreq.rfHz = frequency;
    channel->tunerParams.ifType = sdrplay_api_IF_Zero;
    channel->tunerParams.bwType = decimation == 2 ? sdrplay_api_BW_0_600 : sdrplay_api_BW_1_536;
    channel->ctrlParams.decimation.enable = decimation > 1;
    channel->ctrlParams.decimation.decimationFactor = decimation;
    channel->ctrlParams.decimation.wideBandSignal = 0;
    channel->ctrlParams.agc.enable = sdrplay_api_AGC_50HZ;
    channel->rsp2TunerParams.antennaSel = antenna == 1 ? sdrplay_api_Rsp2_ANTENNA_B : sdrplay_api_Rsp2_ANTENNA_A;
    channel->rsp2TunerParams.amPortSel = antenna == 2 ? sdrplay_api_Rsp2_AMPORT_1 : sdrplay_api_Rsp2_AMPORT_2;
    channel->rsp2TunerParams.biasTEnable = 0;

    receiver->callbacks = (sdrplay_api_CallbackFnsT){.StreamACbFn = stream_callback, .EventCbFn = event_callback};
    int result = api.Init(receiver->device.dev, &receiver->callbacks, receiver);
    receiver->streaming = result == 0;
    return result;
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
        unsigned first = RING_BYTES - receiver->head;
        if (first > bytes) first = bytes;
        memcpy(buffer, receiver->ring + receiver->head, first);
        memcpy(buffer + first, receiver->ring, bytes - first);
        receiver->head = (receiver->head + bytes) & (RING_BYTES - 1);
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
        api.Uninit(receiver->device.dev);
        receiver->streaming = 0;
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
    free(receiver);
}

#else
int sky_rsp_discover(SkyRSPDevice *devices, unsigned capacity, unsigned *count) {
    (void)devices; (void)capacity; *count = 0; return SKY_RSP_NO_SDK;
}
int sky_rsp_open(const char *serial, SkyRSP **receiver) { (void)serial; *receiver = 0; return SKY_RSP_NO_SDK; }
int sky_rsp_start(SkyRSP *receiver, uint32_t frequency, uint32_t sample_rate, int antenna, unsigned decimation) {
    (void)receiver; (void)frequency; (void)sample_rate; (void)antenna; (void)decimation; return SKY_RSP_NO_SDK;
}
int sky_rsp_read(SkyRSP *receiver, uint8_t *buffer, unsigned bytes) {
    (void)receiver; (void)buffer; (void)bytes; return SKY_RSP_NO_SDK;
}
void sky_rsp_cancel(SkyRSP *receiver) { (void)receiver; }
void sky_rsp_finish(SkyRSP *receiver) { (void)receiver; }
void sky_rsp_close(SkyRSP *receiver) { (void)receiver; }
#endif
