import Foundation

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
        guard visit.epoch == nil || visit.epoch == state.tuneEpoch else {
            stop()
            return nil
        }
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
        // Reading a frame must not consume PCM. The writer may still be busy.
        return LiveReceiverInput(frame: frame, timestamp: input.date, dial: dial,
            sampleRate: Int(state.mode.audioRate), tuneEpoch: input.generation, monitor: visit.monitor,
            hdProgram: input.hdProgram)
    }
}
