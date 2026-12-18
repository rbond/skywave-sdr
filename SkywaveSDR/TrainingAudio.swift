import Foundation

/// A listening preview from a second, digital channel in the same receiver
/// span. The selected decoder is a listening aid, never a training target.
struct TrainingAudio: Sendable {
    let mode: ReceiverMode
    let frequency: UInt32
    let center: UInt32
    let observedHz: Double

    static let inputRate: UInt32 = 2_048_000
    static let byteLimit = Int(inputRate) * 2 * 3

    init?(_ signal: WaterfallSignal) {
        let state = signal.source
        let mode = state.mode
        guard state.inputRate == Self.inputRate, !state.replaying,
              !signal.ended, signal.binCount > 0, signal.bins.contains(signal.peak),
              signal.bins.lowerBound > 0, signal.bins.upperBound < signal.binCount,
              !signal.onDial, signal.observedHz > 0,
              let center = UInt32(exactly: Double(state.tunedFrequency) + Double(state.tunerOffset)),
              let width = mode.defaultDeskBandwidth(at: state.tunedFrequency) else { return nil }

        // The center of a voice sideband is not its suppressed carrier.
        // Place the detection halfway inside the decoder's voice passband.
        var target = signal.observedHz
        if let side = mode.sideband {
            let passband = side.passband(width: width)
            target -= Double(passband.lowerBound + passband.upperBound) / 2
        }
        let step = Double(FMDemodulator.mixerStepHz)
        let offset = ((target - Double(center)) / step).rounded() * step
        // Leave enough room for the entire channel without wrapping an edge.
        guard let frequency = UInt32(exactly: Double(center) + offset), frequency > 0,
              let bandwidth = mode.defaultDeskBandwidth(at: frequency) else { return nil }
        let passband = mode.sideband?.passband(width: bandwidth) ?? (-bandwidth / 2)...(bandwidth / 2)
        let halfRate = Double(Self.inputRate) / 2
        guard offset + Double(passband.lowerBound) > -halfRate,
              offset + Double(passband.upperBound) < halfRate else { return nil }
        self.mode = mode
        self.center = center
        self.frequency = frequency
        self.observedHz = signal.observedHz
    }

    /// Run only after detaching the tap. A single decoder retains its filters
    /// and mixer phase across blocks. No second hardware stream is opened.
    func decode(_ bytes: Data, cancelled: () -> Bool) -> [Float] {
        guard (Int(Self.inputRate)...Self.byteLimit).contains(bytes.count),
              bytes.count.isMultiple(of: 2) else { return [] } // At least half a second.
        var decoder = FMDemodulator(mode: mode, frequency: frequency,
                                    channelOffsetHz: Int(frequency) - Int(center))
        decoder.forceMono = true
        var samples = [Float]()
        samples.reserveCapacity(Int(mode.audioRate) * 2 * 3)
        let size = 131_072
        for start in stride(from: bytes.startIndex, to: bytes.endIndex, by: size) {
            guard !Task.isCancelled, !cancelled() else { return [] }
            let block = Array(bytes[start..<min(bytes.endIndex, start + size)])
            samples.append(contentsOf: decoder.process(block, count: block.count))
        }
        return samples
    }
}

extension TrainingSample {
    var audioDescription: String {
        let source = previewFrequency == nil ? "Dial audio" : "Off-dial preview"
        return [source, entry.mode?.rawValue, SignalReference.hz(Double(previewFrequency ?? entry.dial))]
            .compactMap { $0 }.joined(separator: " · ")
    }
}
