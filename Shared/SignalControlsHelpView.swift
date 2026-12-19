import SwiftUI

struct SignalControlsHelpView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioMapDetail) private var studio

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: studio ? 10 : 18) {
                    Text("Signal controls shape what reaches your ears. Some adjust the receiver before samples reach Skywave; others process the signal or audio on your Mac.")
                    topic("Receiver gain", "LNA or tuner gain controls amplification near the antenna input. More gain can help weak reception, but too much overloads the receiver and creates distortion or unwanted signals. SDRplay LNA state 0 gives maximum RF gain; higher states reduce it. IF gain reduction works the other way around too: more reduction means less gain. Automatic IF gain lets the SDRplay API adjust IF gain for you. The iPhone’s Receiver Gain section adjusts the same saved settings as the Mac, including RTL-SDR Automatic/manual tuner gain and SDRplay LNA state, Automatic IF gain and 20–59 dB manual IF reduction. Gain is shared by everyone using that receiver and remains available in HD Radio. Older Mac versions show an update hint instead.")
                    topic("Channel filter · Skywave software", "This is the software filter around the tuned radio channel, before audio playback. Narrow it to exclude nearby stations; widen it if the wanted signal sounds muffled or distorted. Its useful range depends on the mode. Skywave creates the FIR filter coefficients and applies them in its native demodulators. Use Mode Default restores the normal width.")
                    topic("Squelch", "Choose Adaptive to quiet gaps between transmissions as background noise changes. Start with Margin at 6 dB. Manual sets a threshold above nearby spectrum noise. Raise either setting if static breaks through, or lower it if speech cuts out. Use Off (the default) to find weak signals. Squelch affects analog playback on Mac and iPhone. Signal Discovery keeps listening.")
                    topic("Noise reduction · SpeexDSP", "SpeexDSP is an open-source signal-processing library from Xiph.Org. Its denoiser estimates background noise and reduces steady hiss in voice audio. Skywave supplies the streaming integration and Low, Medium and High controls. Strong suppression can make weak voices sound watery or remove useful detail. It is offered for AM, SSB and narrow FM listening, with a small buffering delay. It is not a speech recognizer or a cloud service.")
                    topic("Noise blanker · Skywave software", "Skywave’s native I/Q pulse detector blanks brief samples before the listening demodulator. It targets clicks and electrical impulses rather than steady hiss. Threshold is how far above the estimated background a pulse must rise: lower values act more often. Pulse duration controls how long a detected pulse is blanked. Excessive blanking can distort strong wanted signals. It is available for analog listening, not HD Radio, ADS-B or AIS decoding.")
                    topic("Automatic notch · Skywave + Apple vDSP", "Skywave looks for a narrow tone that persists across several analysis frames, then tracks and attenuates it. Apple’s Accelerate/vDSP supplies the FFT and biquad processing; Skywave supplies the detector, tracking and filter settings. Depth controls the amount of tone suppression. This is useful for steady whistles on AM/SSB and voice channels, but can suppress a wanted tone or sustained note too. It is not intended for music or digital signals.")
                    topic("Manual notch · Skywave + Apple vDSP", "Choose the frequency of a whistle and the width of the small audio band to reject. Skywave calculates standard notch-filter coefficients; Apple vDSP executes the filter. A wider notch removes more nearby audio. This audio notch is different from the SDRplay hardware broadcast notch.")
                    topic("Audio high-pass and low-pass · Apple vDSP", "High-pass removes low-frequency rumble; low-pass removes high-frequency hiss and detail. Skywave configures standard biquad filters executed by Apple vDSP. Voice Preset uses a 300 Hz high-pass and 3,200 Hz low-pass. Full Audio turns these two filters off. These controls affect sound after demodulation; they do not change the RF channel width.")
                    topic("MW/FM broadcast notch · SDRplay hardware", "The RSP2 and RSP2pro have one combined hardware notch for medium-wave AM and FM broadcast signals on antenna inputs A and B. It can reduce strong broadcast interference while listening elsewhere. It does not apply to the Hi-Z input. Skywave automatically bypasses it when tuning within the protected broadcast ranges so it does not suppress the station you want. It does not remove arbitrary whistles; use an audio notch for those.")
                    topic("Hardware bandwidth and preselection", "SDRplay has hardware IF bandwidth filters. Supported RTL-SDR tuners have adjustable tuner bandwidth through the open-source librtlsdr driver; the driver may choose the nearest available hardware width. Automatic follows Skywave’s capture profile. The choices account for the software channel and Skywave’s tuning offset. These controls remain unavailable until an RTL tuner is identified. SDRplay’s RF preselection filters already follow tuning automatically, so there is no independent switch for each band. Fixed decoder modes retain their required capture profiles.")
                    topic("DC-offset and I/Q correction · SDRplay API software", "These are SDRplay’s vendor-supplied processing corrections, rather than physical RF filters. They correct the center-frequency DC artifact and imbalance between the I and Q sample paths. They normally stay enabled. Skywave exposes them as advanced controls through the existing SDRplay API.")
                    topic("Mac, iPhone and decoder behavior", "Noise cleanup and hardware settings are saved for each receiver; channel width is saved for each mode. Everyone listening to the same physical receiver shares its processing, including Mac playback and live audio sent to iPhone. The iPhone sends controls to the Mac; it does not run another copy of the denoiser. Speech cleanup is bypassed for decoder audio taps, scans and RF measurements. The spectrum continues to display original I/Q samples. Noise reduction, blanking and notches start off, hardware bandwidth starts on Automatic, and vendor corrections start enabled. Reset Filters restores those defaults without changing gain or squelch.")
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Projects and documentation").font(.headline)
                        Link("SpeexDSP · Xiph.Org", destination: URL(string: "https://github.com/xiph/speexdsp")!)
                        Link("Apple Accelerate / vDSP", destination: URL(string: "https://developer.apple.com/documentation/accelerate/vdsp")!)
                        Link("SDRplay API", destination: URL(string: "https://www.sdrplay.com/api/")!)
                        Link("librtlsdr", destination: URL(string: "https://github.com/osmocom/rtl-sdr")!)
                        Text("SpeexDSP 1.2.1 is bundled under its BSD-style license. Full notices are included with the Mac app. Behind the Signal lists Skywave’s radio software and how it is used.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .studioDetailPanel(studio, padding: 12)
                }
                .padding(20).frame(maxWidth: 680, alignment: .leading).frame(maxWidth: .infinity)
            }
            .studioDetailPage("About Signal Controls", symbol: "slider.horizontal.3",
                              subtitle: "Receiver gain, channel filters and audio processing")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 640, height: 680)
        #endif
    }

    private func topic(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioDetailPanel(studio, padding: 12)
    }
}
