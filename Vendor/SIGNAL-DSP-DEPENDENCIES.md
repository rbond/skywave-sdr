# Signal Controls DSP dependencies

SpeexDSP 1.2.1: https://downloads.xiph.org/releases/speex/speexdsp-1.2.1.tar.gz

SHA-256: `8c777343e4a6399569c72abc38a95b24db56882c83dbdb6c6424a5f4aeb54d3d`.

`Vendor/speexdsp` contains unmodified upstream public/internal headers and the preprocessor, filterbank, FFT wrapper, smallft and MDF C translation units. MDF supplies the upstream residual-echo symbol; no echo state is attached or enabled by Skywave. The smallft implementation is the floating-point FFT backend used inside SpeexDSP. `SkywaveSDR/SignalDSP` has the five Xcode translation-unit wrappers with FLOATING_POINT, USE_SMALLFT and EXPORT definitions. The build needs no system-installed Speex library, package manager, network service or downloaded model. The public include path is configured on the Mac target only.

Skywave uses the denoiser with 480-sample, 48 kHz mono frames, then restores dual mono. AGC, VAD gating and dereverberation remain disabled. Audio high/low-pass and notch processing uses Apple Accelerate/vDSP; tone tracking and the I/Q pulse blanker are Skywave code. Speech cleanup is bypassed for digital decoder taps, scans and RF measurements. HD Radio, ADS-B and AIS retain their existing decoder profiles.

Full upstream BSD-style terms are in `speexdsp/COPYING`. The Mac app also bundles `SignalDSP/SpeexDSP-LICENSE.txt`, including translation-unit notices. The Behind the Signal inventory maps SpeexDSP, vDSP and the existing SDRplay/librtlsdr interfaces to these features.
