import Foundation

/// A passive subscription to the current SDR. The receiver checks the tuning
/// on every block. The monitor also catches sources that stop delivering PCM.
@MainActor
final class SSTVDeskInput {
    private let id = UUID()
    private weak var radio: ReceiverRadio?
    private var monitor: Task<Void, Never>?

    private static func source(in session: RadioSession) -> ReceiverRadio? {
        guard session.keepsDeskPlayback, !session.listeningBusy else { return nil }
        return session.radio as? ReceiverRadio
    }

    static func available(in session: RadioSession) -> Bool {
        source(in: session)?.sstvSource(device: session.selectedDevice) != nil
    }

    static func label(in session: RadioSession) -> String {
        guard let signal = source(in: session)?.sstvSource(device: session.selectedDevice) else {
            return "Start live analog SDR listening in Receiver Desk."
        }
        let receiver = session.listeningReceiver?.name ?? "SDR"
        let station = PinnedStation(frequency: signal.frequency, mode: signal.mode, name: "")
        return "\(receiver) · \(station.frequencyLabel) · \(signal.mode.rawValue)"
    }

    /// The receive closure runs on the acquisition queue. Enqueue the stereo
    /// PCM and return immediately, keeping decoding and UI work off the receiver.
    init?(session: RadioSession, receive: @escaping @Sendable ([Float], Int) -> Void,
          ended: @escaping @MainActor () -> Void) {
        guard let radio = Self.source(in: session),
              let signal = radio.sstvSource(device: session.selectedDevice),
              radio.observeSSTV(id, generation: signal.generation, receive: receive) else { return nil }
        self.radio = radio
        monitor = Task { [weak self, weak session] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard let session, Self.source(in: session) === radio,
                      radio.sstvSource(device: session.selectedDevice, subscription: id)?.generation == signal.generation else {
                    stop()
                    ended()
                    return
                }
            }
        }
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        radio?.stopSSTV(id)
        radio = nil
    }

    deinit {
        monitor?.cancel()
        radio?.stopSSTV(id)
    }
}
