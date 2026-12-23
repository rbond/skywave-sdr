import Foundation

/// One dial generation, at most 250 ms of interleaved stereo after listening
/// filters and squelch. Copying, compression and I/O stay off the radio queue.
final class LiveDialBuffer: @unchecked Sendable {
    let generation: Int
    private let capacity: Int
    private let lock = NSLock()
    private var blocks: [(time: ContinuousClock.Instant, samples: [Float])] = []
    private var count = 0

    init(generation: Int, rate: Int) {
        self.generation = generation
        capacity = rate / 4 * 2
    }

    func append(_ samples: [Float]) {
        guard !samples.isEmpty, samples.count.isMultiple(of: 2), samples.count <= capacity,
              lock.try() else { return }
        defer { lock.unlock() }
        while count + samples.count > capacity {
            count -= blocks.removeFirst().samples.count
        }
        blocks.append((.now, samples))
        count += samples.count
    }

    func drain() -> [Float] {
        let pending = lock.withLock {
            defer { blocks = []; count = 0 }
            return blocks
        }
        let cutoff = ContinuousClock.now - .milliseconds(250)
        return pending.lazy.filter { $0.time >= cutoff }.flatMap(\.samples)
    }
}

/// Owned by one publisher feed. This observer has no receiver controls. The
/// optional audio subscription is independent of Remote and decoder taps.
@MainActor final class LiveReceiverInputs {
    private weak var source: ReceiverRadio?
    private var dial: LiveDialBuffer?

    func stop() {
        if let dial { source?.stopLiveAudio(dial) }
        dial = nil
        source = nil
    }

    func read(_ device: RadioDevice, in session: RadioSession, audio: Bool) -> LiveReceiverInput? {
        guard let visit = session.liveReceiver(for: device) else { stop(); return nil }
        if source !== visit.radio { stop() }
        guard let input = visit.radio.liveSnapshot(device: device.id, audio: audio) else {
            stop()
            return nil
        }
        source = visit.radio
        dial = input.dial
        let state = input.snapshot
        let bins = state.activitySpectrum.isEmpty ? state.spectrum : state.activitySpectrum
        let span: Double
        switch state.mode {
        case .broadcastFM, .hdRadio: span = Double(state.inputRate)
        case .broadcastAM: span = 300_000
        case .amateurUSB, .amateurLSB, .aviationHF: span = 48_000
        case .shortwaveAM, .cbAM, .amateurAM: span = 100_000
        default: span = 250_000
        }
        guard let frame = RemoteSpectrumFrame.make(bins: bins, frequency: state.tunedFrequency,
            mode: state.mode.rawValue, sequence: state.frame, sampleRate: state.inputRate,
            offset: state.tunerOffset, span: span, range: visit.range?.hz) else {
            stop()
            return nil
        }
        let samples = dial?.drain() ?? []
        return LiveReceiverInput(frame: frame, timestamp: input.date, audio: samples,
            sampleRate: Int(state.mode.audioRate), audioAvailable: dial != nil, tuneEpoch: input.generation)
    }
}
