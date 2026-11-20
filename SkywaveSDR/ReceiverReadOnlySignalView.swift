import SwiftUI

/// A view of an existing stream. It owns no tuner, USB handle or mutable radio controls.
struct ReceiverReadOnlySignalView: View {
    let signal: ReceiverSignalPreview?
    let centerFrequency: UInt32?
    let live: Bool
    var available = true
    var audioSpectrum = false
    @State private var range = SpectrumLevelRange.automatic
    @State private var expanded = true
    @State private var smoothing = SpectrumSmoothing.raw
    @State private var trace = ReceiverSpectrumTrace()
    @State private var rows: [[Float]] = []

    var body: some View {
        VStack(spacing: 8) {
            SpectrumToolbar(title: audioSpectrum ? "USB AF · Spectrum & Waterfall" : live ? "Live Spectrum & Waterfall" : "Spectrum & Waterfall", expanded: $expanded,
                            spectrumRange: $range, spectrumSmoothing: $smoothing) { EmptyView() }
            if expanded {
                if signal?.bins.isEmpty == false {
                    SpectrumView(bins: trace.bins, levels: range.limits(noiseFloor: trace.noiseFloor, peak: trace.bins.max()))
                        .frame(minHeight: 90, maxHeight: .infinity)
                    frequencyScale
                    WaterfallView(rows: rows).frame(minHeight: 90, maxHeight: .infinity)
                    frequencyScale
                } else {
                    ContentUnavailableView(available ? "Waiting for spectrum samples" : "Spectrum not reported by this source", systemImage: "waveform",
                        description: Text("This view uses samples from the owning receiver session."))
                        .frame(minHeight: 180)
                }
            }
        }
        .onChange(of: signal?.frame, initial: true) { _, _ in update() }
        .onChange(of: smoothing) { _, _ in trace = ReceiverSpectrumTrace(); update() }
        .onChange(of: centerFrequency) { _, _ in rows = []; trace = ReceiverSpectrumTrace(); update() }
        .onChange(of: signal?.sampleRate) { _, _ in rows = []; trace = ReceiverSpectrumTrace(); update() }
    }

    private var frequencyScale: some View {
        HStack {
            ForEach(0..<5) { index in
                if index > 0 { Spacer(minLength: 0) }
                if audioSpectrum, let signal {
                    Text(String(format: "%.0f kHz", Double(index) * Double(signal.sampleRate) / 8_000))
                } else if let centerFrequency, let signal {
                    let frequency = Double(centerFrequency) + Double(index - 2) * Double(signal.sampleRate) / 4
                    Text(String(format: "%.3f MHz", max(0, frequency) / 1_000_000))
                }
            }
        }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }

    private func update() {
        guard let signal, !signal.bins.isEmpty else { return }
        trace.update(signal.bins, smoothing: smoothing)
        if live { rows.insert(signal.bins, at: 0); if rows.count > 80 { rows.removeLast(rows.count - 80) } }
    }
}
