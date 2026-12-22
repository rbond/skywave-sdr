import SwiftUI

/// Retain the original bins so a series of fractional-bin steps never accumulates
/// rounding error. Only a change in capture center needs to realign the old rows.
struct ReceiverPreviewWaterfall {
    static let depth = 80
    private var frames: [ReceiverSignalPreview] = []
    private(set) var rows: [[Float]] = []

    mutating func append(_ signal: ReceiverSignalPreview) {
        guard signal.sampleRate > 0, !signal.bins.isEmpty else { return }
        if let last = frames.first {
            if last.sampleRate != signal.sampleRate || last.bins.count != signal.bins.count {
                self = Self()
            } else if last.centerFrequency != signal.centerFrequency {
                if let center = signal.centerFrequency, let previous = last.centerFrequency,
                   abs(Double(center) - Double(previous)) < Double(signal.sampleRate) {
                    rows = frames.map { Self.alignedBins($0, at: center) }
                } else {
                    self = Self()
                }
            }
        }
        frames.insert(signal, at: 0)
        rows.insert(signal.bins, at: 0)
        if frames.count > Self.depth { frames.removeLast(); rows.removeLast() }
    }

    private static func alignedBins(_ row: ReceiverSignalPreview, at center: UInt32) -> [Float] {
        guard let original = row.centerFrequency else { return [] }
        let delta = Double(center) - Double(original)
        let shift = Int((delta * Double(row.bins.count) / Double(row.sampleRate)).rounded())
        guard abs(shift) < row.bins.count else { return [] }
        if shift == 0 { return row.bins }
        return row.bins.indices.map { index in
            let source = index + shift
            return row.bins.indices.contains(source) ? row.bins[source] : -120
        }
    }
}

/// A view of an existing stream. It owns no tuner, USB handle or mutable radio controls.
struct ReceiverReadOnlySignalView: View {
    let signal: ReceiverSignalPreview?
    let centerFrequency: UInt32?
    let live: Bool
    var available = true
    var audioSpectrum = false
    var dialFrequency: UInt32? = nil
    @State private var range = SpectrumLevelRange.automatic
    @State private var expanded = true
    @State private var smoothing = SpectrumSmoothing.raw
    @State private var trace = ReceiverSpectrumTrace()
    @State private var waterfall = ReceiverPreviewWaterfall()

    private struct FrameKey: Equatable {
        let frame: Int?
        let center: UInt32?
        let rate: UInt32?
    }

    private var tuningPosition: Double? {
        guard let dialFrequency, let centerFrequency, let signal, signal.sampleRate > 0 else { return nil }
        let x = 0.5 + (Double(dialFrequency) - Double(centerFrequency)) / Double(signal.sampleRate)
        return (0...1).contains(x) ? x : nil
    }

    var body: some View {
        VStack(spacing: 8) {
            SpectrumToolbar(title: audioSpectrum ? "USB AF · Spectrum & Waterfall" : live ? "Live Spectrum & Waterfall" : "Spectrum & Waterfall", expanded: $expanded,
                            spectrumRange: $range, spectrumSmoothing: $smoothing) { EmptyView() }
            if expanded {
                if signal?.bins.isEmpty == false {
                    SpectrumView(bins: trace.bins, tuningPosition: tuningPosition,
                                 levels: range.limits(noiseFloor: trace.noiseFloor, peak: trace.bins.max()))
                        .frame(minHeight: 90, maxHeight: .infinity)
                    frequencyScale
                    WaterfallView(rows: waterfall.rows, historyDepth: ReceiverPreviewWaterfall.depth)
                        .frame(minHeight: 90, maxHeight: .infinity)
                    frequencyScale
                } else {
                    ContentUnavailableView(available ? "Waiting for spectrum samples" : "Spectrum not reported by this source", systemImage: "waveform",
                        description: Text("This view uses samples from the owning receiver session."))
                        .frame(minHeight: 180)
                }
            }
        }
        .onChange(of: FrameKey(frame: signal?.frame, center: centerFrequency, rate: signal?.sampleRate), initial: true) { old, new in
            if old.center != new.center || old.rate != new.rate {
                trace = ReceiverSpectrumTrace()
                if signal?.centerFrequency == nil { waterfall = ReceiverPreviewWaterfall() }
            }
            guard let signal, !signal.bins.isEmpty else { return }
            trace.update(signal.bins, smoothing: smoothing)
            if live { waterfall.append(signal) }
        }
        .onChange(of: smoothing) { _, _ in
            trace = ReceiverSpectrumTrace()
            if let signal { trace.update(signal.bins, smoothing: smoothing) }
        }
    }

    private var frequencyScale: some View {
        GeometryReader { geometry in
            ForEach(0..<5) { index in
                let edge = index == 0 || index == 4
                Group {
                    if audioSpectrum, let signal {
                        Text(String(format: "%.0f kHz", Double(index) * Double(signal.sampleRate) / 8_000))
                    } else if let centerFrequency, let signal {
                        let frequency = Double(centerFrequency) + Double(index - 2) * Double(signal.sampleRate) / 4
                        Text(String(format: "%.3f MHz", max(0, frequency) / 1_000_000))
                    }
                }
                .fixedSize()
                .frame(width: edge ? geometry.size.width : nil, alignment: index == 0 ? .leading : .trailing)
                .position(x: geometry.size.width * (edge ? 0.5 : CGFloat(index) / 4), y: geometry.size.height / 2)
            }
        }.frame(height: 14).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}
