import Foundation
import Network

/// Control/UI callbacks stay on the main actor; framing, TLS and audio delivery
/// run on a dedicated queue so a UI redraw cannot interrupt the audio producer.
@MainActor
final class RemoteConnection {
    let id = UUID()
    private let io: RemoteConnectionIO
    private(set) var ready = false
    private(set) var closed = false
    var onReady: (() -> Void)?
    var onMessage: ((RemoteMessage) -> Void)?
    var onClose: ((String?) -> Void)?

    init(_ connection: NWConnection) { io = RemoteConnectionIO(connection) }

    func setAudioReceiver(_ receive: (@Sendable (RemoteAudioChunk) -> Void)?) { io.setAudioReceiver(receive) }

    func start() {
        io.start { [weak self] event in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                switch event {
                case .ready: self.ready = true; self.onReady?()
                case .message(let message): self.onMessage?(message); self.io.acknowledgeMessage()
                case .closed(let reason): self.finish(reason)
                }
            }
        }
    }

    @discardableResult func send(_ message: RemoteMessage, droppingIfBusy: Bool = false) -> Bool {
        guard ready, !closed else { return false }
        return io.send(message, droppingIfBusy: droppingIfBusy)
    }

    /// The Mac audio relay can send directly without taking a trip through UI.
    nonisolated func sendAudio(_ chunk: RemoteAudioChunk) { io.send(.audio(chunk)) }

    /// Framed application bytes processed successfully by Network.framework.
    /// This is not a TCP acknowledgement or a count of link-layer traffic.
    nonisolated var transmittedByteCount: UInt64 { io.transmittedByteCount }

    func close(_ reason: String?) { io.close(reason); finish(reason) }

    private func finish(_ reason: String?) {
        guard !closed else { return }
        closed = true; ready = false
        let callback = onClose
        onReady = nil; onMessage = nil; onClose = nil
        callback?(reason)
    }
}

private enum RemoteConnectionEvent: Sendable {
    case ready, message(RemoteMessage), closed(String?)
}

private final class RemoteConnectionIO: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "skywave.remote.transport", qos: .userInitiated)
    private let lock = NSLock()
    // Admission is bounded even before work reaches the transport queue.
    private var accepting = false
    private var closed = false
    private var pendingMessages = 0
    private var queuedBytes = 0
    private var transmittedBytes: UInt64 = 0
    var transmittedByteCount: UInt64 { lock.withLock { transmittedBytes } }
    private var audioReceiver: (@Sendable (RemoteAudioChunk) -> Void)?
    // Queue-owned state follows.
    private var event: (@Sendable (RemoteConnectionEvent) -> Void)?
    private var deadline: DispatchWorkItem?
    private var pendingCallbacks = 0
    private var readingPaused = false

    init(_ connection: NWConnection) { self.connection = connection }

    func setAudioReceiver(_ receive: (@Sendable (RemoteAudioChunk) -> Void)?) {
        lock.withLock { audioReceiver = receive }
    }

    func start(event: @escaping @Sendable (RemoteConnectionEvent) -> Void) {
        queue.async { [self] in
            guard !lock.withLock({ closed }) else { return }
            self.event = event
            let timeout = DispatchWorkItem { [weak self] in
                self?.finish("Connection timed out. Check the Mac’s pairing key and Local Network access.")
            }
            deadline = timeout
            queue.asyncAfter(deadline: .now() + 10, execute: timeout)
            connection.stateUpdateHandler = { [weak self] state in
                guard let self, !self.lock.withLock({ self.closed }) else { return }
                switch state {
                case .ready:
                    self.lock.withLock { self.accepting = true }
                    self.deadline?.cancel()
                    self.event?(.ready)
                    self.receiveHeader()
                case .failed(let error): self.finish("Couldn’t connect. Check the pairing key. \(error.localizedDescription)")
                case .cancelled: self.finish(nil)
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    @discardableResult func send(_ message: RemoteMessage, droppingIfBusy: Bool = false) -> Bool {
        let admitted = lock.withLock { () -> Bool in
            guard accepting, !closed, pendingMessages < 128 else { return false }
            // Callers cache unchanged state after a true return. Reject busy
            // updates here so they can retry; an admitted update must not be
            // silently dropped later on the worker queue.
            if droppingIfBusy && (pendingMessages > 2 || queuedBytes > 16_384) { return false }
            pendingMessages += 1
            return true
        }
        guard admitted else { return false }
        queue.async { [self] in
            defer { lock.withLock { pendingMessages -= 1 } }
            guard !lock.withLock({ closed }) else { return }
            do {
                let data = try SkywaveRemote.frame(message)
                let reserved = lock.withLock { () -> Bool in
                    guard queuedBytes + data.count <= 524_288 else { return false }
                    queuedBytes += data.count
                    return true
                }
                guard reserved else {
                    finish("The remote connection is too slow. Reconnect to try again."); return
                }
                connection.send(content: data, completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    self.lock.withLock { self.queuedBytes -= data.count }
                    if let error { self.finish(error.localizedDescription) }
                    else { self.lock.withLock { self.transmittedBytes += UInt64(data.count) } }
                })
            } catch { finish(error.localizedDescription) }
        }
        return true
    }

    func close(_ reason: String?) {
        lock.withLock { accepting = false }
        queue.async { [self] in finish(reason) }
    }

    func acknowledgeMessage() {
        queue.async { [self] in
            pendingCallbacks = max(0, pendingCallbacks - 1)
            if readingPaused && !lock.withLock({ closed }) {
                readingPaused = false
                receiveHeader()
            }
        }
    }

    private func finish(_ reason: String?) {
        let first = lock.withLock { () -> Bool in
            guard !closed else { return false }
            closed = true; accepting = false; audioReceiver = nil
            return true
        }
        guard first else { return }
        deadline?.cancel(); deadline = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        event?(.closed(reason)); event = nil
    }

    private func receiveHeader() {
        receive(count: 4) { [weak self] header in
            guard let self else { return }
            do {
                let size = try SkywaveRemote.frameSize(header)
                self.receive(count: size) { [weak self] data in
                    guard let self else { return }
                    do {
                        let message = try JSONDecoder().decode(RemoteMessage.self, from: data)
                        if case .audio(let chunk) = message, let sink = self.lock.withLock({ self.audioReceiver }) {
                            sink(chunk)
                        } else {
                            self.pendingCallbacks += 1
                            self.event?(.message(message))
                        }
                        if self.pendingCallbacks >= 32 { self.readingPaused = true }
                        else if !self.lock.withLock({ self.closed }) { self.receiveHeader() }
                    } catch { self.finish(RemoteError.invalidFrame.localizedDescription) }
                }
            } catch { self.finish(error.localizedDescription) }
        }
    }

    private func receive(count: Int, completion: @escaping (Data) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, done, error in
            guard let self, !self.lock.withLock({ self.closed }) else { return }
            if let data, data.count == count { completion(data) }
            else { self.finish(error?.localizedDescription ?? (done ? "The remote disconnected." : "Incomplete remote message.")) }
        }
    }
}
