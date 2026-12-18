// Exercise the real bridge with in-process API callbacks; never loads or opens a radio.
#include "../../SkywaveSDR/SDRplayBridge.c"
#include <assert.h>
#include <stdio.h>

#ifdef SDRPLAY_API_VERSION
static int updates, starts, fail_update;
static sdrplay_api_ReasonForUpdateT expected_gain_update;
static sdrplay_api_DeviceParamsT *test_params;
static sdrplay_api_ErrT test_update(HANDLE dev, sdrplay_api_TunerSelectT tuner,
                                  sdrplay_api_ReasonForUpdateT reason, sdrplay_api_ReasonForUpdateExtension1T extension) {
    (void)dev; (void)tuner; (void)extension;
    if (expected_gain_update) {
        assert(reason == expected_gain_update);
    } else {
        assert(reason & sdrplay_api_Update_Tuner_BwType);
        assert(reason & sdrplay_api_Update_Rsp2_RfNotchControl);
        assert(reason & sdrplay_api_Update_Ctrl_DCoffsetIQimbalance);
    }
    updates++;
    return fail_update ? sdrplay_api_InvalidParam : sdrplay_api_Success;
}
static sdrplay_api_ErrT test_init(HANDLE dev, sdrplay_api_CallbackFnsT *callbacks, void *context) {
    (void)dev; (void)callbacks; (void)context;
    starts++;
    if (starts == 1) {
        assert(test_params->rxChannelA->tunerParams.bwType == sdrplay_api_BW_0_300);
        assert(test_params->rxChannelA->rsp2TunerParams.rfNotchEnable == 1);
        assert(test_params->rxChannelA->ctrlParams.dcOffset.DCenable == 0);
        assert(test_params->rxChannelA->ctrlParams.dcOffset.IQenable == 0);
    } else if (starts == 2) {
        assert(test_params->rxChannelA->tunerParams.bwType == sdrplay_api_BW_0_600);
        assert(test_params->rxChannelA->rsp2TunerParams.rfNotchEnable == 0);
        assert(test_params->rxChannelA->ctrlParams.dcOffset.DCenable == 1);
        assert(test_params->rxChannelA->ctrlParams.dcOffset.IQenable == 1);
    } else {
        assert(starts == 3 && test_params->rxChannelA->tunerParams.bwType == sdrplay_api_BW_5_000);
        assert(test_params->rxChannelA->ctrlParams.adsbMode == sdrplay_api_ADSB_NO_DECIMATION_LOWPASS);
    }
    return sdrplay_api_Success;
}
int main(void) {
    sdrplay_api_DevParamsT device = {0};
    sdrplay_api_RxChannelParamsT channel = {0};
    sdrplay_api_DeviceParamsT params = {.devParams = &device, .rxChannelA = &channel};
    SkyRSP *receiver = calloc(1, sizeof(*receiver));
    assert(receiver);
    receiver->params = &params; test_params = &params;
    pthread_mutex_init(&receiver->lock, NULL); pthread_cond_init(&receiver->ready, NULL);
    api.Update = test_update; api.Init = test_init;
    assert(sky_rsp_set_filters(receiver, 1, 300000, 0, 0) == 0 && updates == 0);
    assert(sky_rsp_start(receiver, 7100000, 2048000, 0, 1) == 0 && starts == 1);
    assert(sky_rsp_set_filters(receiver, 0, 600000, 1, 1) == 0 && updates == 1);
    fail_update = 1;
    assert(sky_rsp_set_filters(receiver, 1, 200000, 0, 0) != 0 && updates == 2);
    assert(channel.tunerParams.bwType == sdrplay_api_BW_0_600);
    assert(channel.rsp2TunerParams.rfNotchEnable == 0 && channel.ctrlParams.dcOffset.DCenable == 1);
    assert(receiver->filter_bandwidth == sdrplay_api_BW_0_600);
    fail_update = 0;
    assert(sky_rsp_set_filters(receiver, 0, 0, 1, 1) == 0 && receiver->filter_bandwidth == 0);
    receiver->streaming = 0;
    assert(sky_rsp_set_filters(receiver, 0, 0, 1, 1) == 0 && updates == 3);
    assert(sky_rsp_start(receiver, 99500000, 2976750, 0, 2) == 0 && starts == 2);
    assert(sky_rsp_set_filters(receiver, 0, 123, 1, 1) != 0 && updates == 3);
    puts("PASS: SDRplay pre-Init filters, live update reasons, failed-update rollback, Automatic bandwidth and preserved decoder capture profile");
    receiver->streaming = 0;
    receiver->default_gain.LNAstate = 1;
    receiver->default_gain.gRdB = 40;
    assert(sky_rsp_start_aircraft(receiver, 1090000000, 2000000, 1) == 0 && starts == 3);
    expected_gain_update = sdrplay_api_Update_Tuner_Gr | sdrplay_api_Update_Ctrl_Agc;
    assert(sky_rsp_set_gain(receiver, 5, 0, 47) == 0 && updates == 4);
    assert(channel.ctrlParams.agc.enable == sdrplay_api_AGC_DISABLE);
    assert(channel.tunerParams.gain.LNAstate == 5 && channel.tunerParams.gain.gRdB == 47);
    expected_gain_update = sdrplay_api_Update_Tuner_Gr;
    assert(sky_rsp_set_gain(receiver, 2, 0, 44) == 0 && updates == 5);
    expected_gain_update = sdrplay_api_Update_Tuner_Gr | sdrplay_api_Update_Ctrl_Agc;
    fail_update = 1;
    assert(sky_rsp_set_gain(receiver, -1, 1, 40) != 0 && updates == 6);
    assert(channel.ctrlParams.agc.enable == sdrplay_api_AGC_DISABLE);
    assert(channel.tunerParams.gain.LNAstate == 2 && channel.tunerParams.gain.gRdB == 44);
    fail_update = 0;
    assert(sky_rsp_set_gain(receiver, -1, 1, 40) == 0 && updates == 7);
    assert(channel.ctrlParams.agc.enable == sdrplay_api_AGC_50HZ);
    assert(channel.tunerParams.gain.LNAstate == 1 && channel.tunerParams.gain.gRdB == 40);
    assert(starts == 3 && receiver->streaming && channel.tunerParams.rfFreq.rfHz == 1090000000);
    assert(channel.tunerParams.bwType == sdrplay_api_BW_5_000 && channel.ctrlParams.decimation.decimationFactor == 4);
    pthread_cond_destroy(&receiver->ready); pthread_mutex_destroy(&receiver->lock);
    free(receiver->wide_ring); free(receiver);
    puts("PASS: live ADS-B gain updates, rollback and reset preserve the SDRplay aircraft stream and capture profile");
}
#else
int main(void) { puts("SKIP: SDRplay bridge checks require the installed SDK headers"); }
#endif
