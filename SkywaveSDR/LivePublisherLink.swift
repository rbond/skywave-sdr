import Foundation

struct LivePublisherStatus: Equatable, Sendable {
    enum Phase: Equatable {
        case waiting, connecting, live, reconnecting, rejected, stopped

        var label: String {
            switch self {
            case .waiting: "Waiting for reception"
            case .connecting: "Connecting"
            case .live: "Live"
            case .reconnecting: "Reconnecting"
            case .rejected: "Token rejected"
            case .stopped: "Off"
            }
        }
    }

    var phase: Phase = .waiting
    var viewers = 0
    var bytesPerSecond = 0
    var audioLive = false
}

private final class LiveSessionDelegate: NSObject, URLSessionTaskDelegate {
    // A redirect must never carry a publisher credential to another URL.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Each opt-in gets a new permission. Mute synchronously invalidates it even
/// when the publisher is suspended mid-write or the user immediately opts back in.
final class LiveAudioPermission: @unchecked Sendable {
    private let lock = NSLock()
    private var granted = true
    var active: Bool { lock.withLock { granted } }
    func revoke() { lock.withLock { granted = false } }
}

/// One link per physical source. The receiver never waits for a network
/// operation. At most one delivery is in flight and no older samples queue.
actor LivePublisherLink {
    private struct Receipt: Decodable {
        let v: Int
        let type: String
        let viewers: Int
    }

    private let slot: LiveSlot
    private let request: URLRequest
    private let session: URLSession
    private let encoder = JSONEncoder()
    private let voice = LiveVoiceEncoder()
    private var socket: URLSessionWebSocketTask?
    private var streamID = ""
    private var sequence = 0
    private var audioSequence = 0
    private var lastFrame: (epoch: Int, sequence: Int)?
    private var lastPermission: LiveAudioPermission?
    private var lastSample = ContinuousClock.now
    private var lastReceipt = ContinuousClock.now
    private var writingSince: ContinuousClock.Instant?
    private var retryAt = ContinuousClock.now
    private var backoff = 1
    private var byteCount = 0
    private var measurementStart = Date()
    private var status = LivePublisherStatus()

    init(slot: LiveSlot, destination: LiveDestination, token: String, loopbackPort: UInt16? = nil) throws {
        self.slot = slot
        var url = destination.publisher
        if destination == .local, let loopbackPort {
            url = URL(string: "ws://127.0.0.1:\(loopbackPort)/publish")!
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + (try LivePublisherCredential.validate(token)), forHTTPHeaderField: "Authorization")
        self.request = request
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 8
        config.waitsForConnectivity = false
        session = URLSession(configuration: config, delegate: LiveSessionDelegate(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func stop() {
        close()
        status = LivePublisherStatus(phase: .stopped)
        session.invalidateAndCancel()
    }

    private func close() {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        writingSince = nil
        lastFrame = nil
        lastPermission = nil
        voice.reset()
        byteCount = 0
        status = LivePublisherStatus()
    }

    private func failed(_ current: URLSessionWebSocketTask) {
        guard current === socket else { return }
        let code = (current.response as? HTTPURLResponse)?.statusCode
        close()
        if code == 401 || code == 403 {
            status.phase = .rejected
            return
        }
        status.phase = .reconnecting
        retryAt = .now + .seconds(backoff)
        backoff = min(30, backoff * 2)
    }

    private func connect() {
        streamID = UUID().uuidString
        sequence = 0
        audioSequence = 0
        status = LivePublisherStatus(phase: .connecting)
        measurementStart = Date()
        lastReceipt = .now
        let current = session.webSocketTask(with: request)
        current.maximumMessageSize = 1_024
        socket = current
        current.resume()
        Task { await readStatus(current) }
    }

    // Viewer counts are the only information accepted from the relay.
    private func readStatus(_ current: URLSessionWebSocketTask) async {
        do {
            while current === socket {
                let message = try await current.receive()
                guard current === socket else { return }
                guard case .string(let text) = message,
                      let receipt = try? JSONDecoder().decode(Receipt.self, from: Data(text.utf8)),
                      receipt.v == 1, receipt.type == "status", receipt.viewers >= 0 else {
                    failed(current)
                    return
                }
                status.viewers = receipt.viewers
                status.phase = .live
                backoff = 1
                lastReceipt = .now
            }
        } catch { failed(current) }
    }

    /// Called at most five times a second. A missing source closes its socket,
    /// which lets the relay invalidate that receiver even on an abrupt exit.
    func offer(_ input: LiveReceiverInput?, audio: LiveAudioPermission?) -> LivePublisherStatus {
        guard status.phase != .stopped, status.phase != .rejected else { return status }
        let now = ContinuousClock.now
        if let socket, now - lastReceipt > .seconds(7) ||
            writingSince.map({ now - $0 > .seconds(2) }) == true {
            failed(socket)
        }
        guard let input, input.frame.valid, !input.frame.mode.isEmpty, input.frame.mode.utf8.count <= 80,
              abs(input.timestamp.timeIntervalSinceNow) < 1 else {
            if socket != nil { close() }
            return status
        }
        let permission = input.audioAvailable && audio?.active == true ? audio : nil
        if lastPermission === permission, let lastFrame, lastFrame.epoch == input.tuneEpoch, lastFrame.sequence == input.frame.sequence {
            if now - lastSample > .milliseconds(1200) { close() }
            return status
        }
        guard now >= retryAt, writingSince == nil else { return status }
        if socket == nil { connect() }
        guard let current = socket else { return status }
        lastSample = now
        lastFrame = (input.tuneEpoch, input.frame.sequence)
        writingSince = now
        sequence += 1
        let sound: Data
        if lastPermission !== permission { voice.reset() }
        lastPermission = permission
        if permission != nil {
            sound = voice.encode(input)
        } else {
            voice.reset()
            sound = Data()
        }
        let frame = LiveSpectrumMessage(input, slot: slot, streamID: streamID, sequence: sequence, audio: permission != nil)
        Task { await write(frame, sound: sound, permission: permission, to: current) }
        return status
    }

    private func write(_ frame: LiveSpectrumMessage, sound: Data, permission: LiveAudioPermission?, to current: URLSessionWebSocketTask) async {
        do {
            guard current === socket else { return }
            let data = try encoder.encode(frame)
            try await current.send(.string(String(decoding: data, as: UTF8.self)))
            guard current === socket else { return }
            byteCount += data.count
            for offset in stride(from: 0, to: sound.count, by: 1_600) {
                guard permission?.active == true else { break }
                audioSequence += 1
                let packet = LiveAudioMessage(receiver: slot.rawValue, streamId: streamID, sequence: audioSequence,
                    timestampMs: frame.timestampMs, frequency: frame.frequency, mode: frame.mode,
                    data: sound.subdata(in: offset..<min(sound.count, offset + 1_600)))
                let bytes = try encoder.encode(packet)
                try await current.send(.string(String(decoding: bytes, as: UTF8.self)))
                guard current === socket else { return }
                byteCount += bytes.count
            }
            status.audioLive = frame.audioEnabled && permission?.active == true
            let elapsed = Date().timeIntervalSince(measurementStart)
            if elapsed >= 1 {
                status.bytesPerSecond = Int(Double(byteCount) / elapsed)
                measurementStart = Date()
                byteCount = 0
            }
            writingSince = nil
        } catch { failed(current) }
    }
}
