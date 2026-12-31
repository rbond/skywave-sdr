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
    var audioCodec: LiveAudioCodec?
    var meter: LivePublisherMeter?
    var audioLive: Bool { audioCodec != nil }

    mutating func clearAudio() {
        audioCodec = nil
        meter = nil
    }

    // Connection totals in seconds, including across changes in codec.
    var drainedDuration: Double = 0
    var discardedDuration: Double = 0
    var encodedDuration: Double = 0
    var sentDuration: Double = 0
    var audioPackets = 0
    var busyTicks = 0
}

final class LiveSessionDelegate: NSObject, URLSessionTaskDelegate {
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
/// operation. One write may be in flight. Unsent PCM stays in the dial's
/// bounded buffer until the next opportunity to send it.
actor LivePublisherLink {
    private struct Receipt: Decodable {
        let v: Int
        let type: String
        let viewers: Int
        let monitoring: Int?
        let opus: Int?
    }

    private let slot: LiveSlot
    private let request: URLRequest
    private let session: URLSession
    private let encoder = JSONEncoder()
    private let voice = LiveVoiceEncoder()
    private var stereo: LiveStereoEncoder?
    private var stereoUnavailable = false
    private var socket: URLSessionWebSocketTask?
    private var streamID = ""
    private var supportsMonitoring = false
    private var supportsOpus: Bool?
    private var sequence = 0
    private var audioSequence = 0
    private var lastFrame: (epoch: Int, sequence: Int, frequency: UInt32, mode: String, hdProgram: UInt32?)?
    private var lastPermission: LiveAudioPermission?
    private weak var lastDial: LiveDialBuffer?
    #if LIVE_PUBLISHER_CHECK
    private var writeDelay: Duration?
    func delayNextWrite(_ delay: Duration) { writeDelay = delay }
    #endif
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
        // Keep base64 under the relay's 8 KiB wire limit even for long runs of '/'.
        encoder.outputFormatting = .withoutEscapingSlashes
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
        lastDial = nil
        resetAudio()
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
        supportsMonitoring = false
        supportsOpus = nil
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

    // Receipts report viewer count and supported metadata. They have no radio controls.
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
                supportsMonitoring = receipt.monitoring == 1
                let opus = receipt.opus == 1
                if let supportsOpus, supportsOpus != opus { resetAudio() }
                supportsOpus = opus
                status.viewers = receipt.viewers
                status.phase = .live
                backoff = 1
                lastReceipt = .now
            }
        } catch { failed(current) }
    }

    private func resetAudio() {
        voice.reset()
        status.discardedDuration += stereo?.pendingDuration ?? 0
        stereo = nil
        stereoUnavailable = false
        status.clearAudio()
    }

    private func encode(_ chunk: LiveDialBuffer.Chunk, for input: LiveReceiverInput,
                        gain: LivePublisherGain) -> [LiveAudioBlock] {
        if supportsOpus == true, LiveAudioCodec.isBroadcast(input.frame.mode), !stereoUnavailable {
            if stereo?.interrupted(by: chunk) == true { resetAudio() }
            if chunk.samples.isEmpty { return [] }
            if stereo == nil { stereo = LiveStereoEncoder(rate: input.sampleRate) }
            let pending = stereo?.pendingDuration ?? 0
            if let stereo, let blocks = stereo.blocks(chunk, gain: gain) {
                if !blocks.isEmpty {
                    status.meter = LivePublisherMeter(left: stereo.peaks.x, right: stereo.peaks.y, previous: status.meter)
                }
                return blocks
            }
            // A local codec failure must not break spectrum or repeatedly
            // switch formats. Retry on the next source or connection.
            status.discardedDuration += pending
            stereo = nil
            stereoUnavailable = true
            status.clearAudio()
        }
        let blocks = voice.blocks(chunk, for: input, gain: gain)
        if !blocks.isEmpty {
            status.meter = LivePublisherMeter(left: voice.peak, previous: status.meter)
        }
        return blocks
    }

    /// Called at most five times a second. A missing source closes its socket,
    /// which lets the relay invalidate that receiver even on an abrupt exit.
    func offer(_ input: LiveReceiverInput?, audio: LiveAudioPermission?,
               gain: LivePublisherGain = .init()) -> LivePublisherStatus {
        guard status.phase != .stopped, status.phase != .rejected else { return status }
        let now = ContinuousClock.now
        // FFTs can keep arriving without PCM, even while a write is stalled.
        if status.meter?.stale(at: now) == true { status.clearAudio() }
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
        let sameDial = lastFrame?.frequency == input.frame.frequency && lastFrame?.mode == input.frame.mode
        let programChanged = sameDial && lastFrame?.hdProgram != input.hdProgram
        let sameSource = sameDial && !programChanged && lastPermission === permission &&
            lastDial === input.dial && lastFrame?.epoch == input.tuneEpoch
        if (!sameSource && writingSince != nil) || (programChanged && lastPermission != nil) {
            // Never let a stalled delivery carry old audio across a retune,
            // source change or mute. A fresh socket gets a fresh stream ID.
            // HD subchannels share the same public frequency and mode, so
            // rotate the ID even when idle to flush the old browser decoder.
            close()
        }
        let duplicate = sameSource && lastFrame?.sequence == input.frame.sequence
        if duplicate && now - lastSample > .milliseconds(1200) {
            close()
            return status
        }
        guard now >= retryAt else { return status }
        guard writingSince == nil else {
            if permission != nil { status.busyTicks += 1 }
            return status
        }
        if socket == nil { connect() }
        guard let current = socket else { return status }
        if !sameSource { resetAudio() }
        lastPermission = permission
        lastDial = input.dial
        if !duplicate {
            lastSample = now
            lastFrame = (input.tuneEpoch, input.frame.sequence, input.frame.frequency, input.frame.mode, input.hdProgram)
            sequence += 1
        }
        // An FFT may repeat even though the radio has produced fresh audio.
        // Consume it only now, with permission and sole ownership of the writer.
        // Wait for the first status before selecting a broadcast codec. The
        // bounded dial holds this PCM while the relay negotiates capabilities.
        var sound: [LiveAudioBlock] = []
        if permission != nil, let dial = input.dial,
           supportsOpus != nil || !LiveAudioCodec.isBroadcast(input.frame.mode) {
            let chunk = dial.drain()
            status.drainedDuration += Double(chunk.samples.count / 2) / Double(input.sampleRate)
            status.discardedDuration += Double(chunk.discardedFrames) / Double(input.sampleRate)
            sound = encode(chunk, for: input, gain: gain)
            for block in sound { status.encodedDuration += block.duration }
        }
        guard !duplicate || !sound.isEmpty else { return status }
        writingSince = now
        let frame = LiveSpectrumMessage(input, slot: slot, streamID: streamID, sequence: sequence,
            audio: permission != nil, monitoring: supportsMonitoring)
        Task { await write(frame, sendSpectrum: !duplicate, sound: sound,
                           permission: permission, to: current) }
        return status
    }

    private func write(_ frame: LiveSpectrumMessage, sendSpectrum: Bool, sound: [LiveAudioBlock],
                       permission: LiveAudioPermission?, to current: URLSessionWebSocketTask) async {
        do {
            #if LIVE_PUBLISHER_CHECK
            if let delay = writeDelay {
                writeDelay = nil
                try await Task.sleep(for: delay)
            }
            #endif
            guard current === socket else { return }
            if sendSpectrum {
                let data = try encoder.encode(frame)
                try await current.send(.string(String(decoding: data, as: UTF8.self)))
                guard current === socket else { return }
                byteCount += data.count
            }
            for block in sound {
                guard permission?.active == true else { break }
                if Int64(Date().timeIntervalSince1970 * 1000) - block.timestampMs > 600 {
                    status.discardedDuration += block.duration
                    continue
                }
                audioSequence += 1
                let packet = LiveAudioMessage(frame: frame, sequence: audioSequence, block: block)
                let bytes = try encoder.encode(packet)
                try await current.send(.string(String(decoding: bytes, as: UTF8.self)))
                guard current === socket else { return }
                byteCount += bytes.count
                status.sentDuration += block.duration
                status.audioPackets += 1
                if status.meter?.codec == block.codec { status.audioCodec = block.codec }
            }
            if !frame.audioEnabled || permission?.active != true { status.clearAudio() }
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
