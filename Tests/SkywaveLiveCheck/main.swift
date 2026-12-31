import Foundation

@main enum PublisherCheck {
    static func broadcast(_ index: Int, _ buffer: LiveDialBuffer, program: UInt32 = 0) -> LiveReceiverInput {
        let hd = buffer.rate == 44_100
        let dial: UInt32 = hd ? 101_700_000 : 99_500_000
        let frame = RemoteSpectrumFrame(frequency: dial, mode: hd ? "HD Radio / IBOC" : "Broadcast FM",
            sequence: index, lowerHz: Double(dial) - 100_000, upperHz: Double(dial) + 100_000,
            levels: Data(repeating: 48, count: 512))
        return LiveReceiverInput(frame: frame, timestamp: Date(), dial: buffer,
            sampleRate: buffer.rate, tuneEpoch: buffer.generation, hdProgram: hd ? program : nil)
    }

    // Isolated nonmusical impulses, never played. Each 200 ms block has
    // impulses in one channel only. Alternating sides exposes accidental mono.
    static func impulses(rate: Int, channel: Int) -> [Float] {
        var samples = [Float](repeating: 0, count: rate * 2 / 5)
        for frame in stride(from: 305, to: rate / 5, by: rate / 50) {
            samples[frame * 2 + channel] = 0.8
        }
        return samples
    }

    static func checkStereo() throws -> [LiveAudioMessage] {
        var messages: [LiveAudioMessage] = []
        for rate in [48_000, 44_100] {
            let dial = LiveDialBuffer(generation: 3, rate: rate)
            let input = broadcast(1, dial)
            let spectrum = LiveSpectrumMessage(input, slot: .rtl, streamID: "impulse-\(rate)",
                sequence: 1, audio: true)
            let source = impulses(rate: rate, channel: 0) + impulses(rate: rate, channel: 1)
            guard let encoder = LiveStereoEncoder(rate: rate) else { throw CheckError.encoder }
            let start: Int64 = 1_700_000_000_000
            let split = 307
            let prefix = LiveDialBuffer.Chunk(samples: Array(source.prefix(split * 2)),
                timestampMs: start, discardedFrames: 0)
            precondition(encoder.blocks(prefix)?.isEmpty == true && encoder.pendingDuration > 0)
            let rest = LiveDialBuffer.Chunk(samples: Array(source.dropFirst(split * 2)),
                timestampMs: start + Int64(split * 1000 / rate), discardedFrames: 0)
            precondition(!encoder.interrupted(by: rest))
            guard let blocks = encoder.blocks(rest) else { throw CheckError.encoder }
            precondition(blocks.count == 2 && encoder.pendingDuration == 0)
            for (i, block) in blocks.enumerated() {
                precondition(block.timestampMs == start + Int64(i * 200) && block.duration == 0.2)
                precondition(block.codec == .opus && block.data.count == 2_420)
                var payload = block.data[...]
                for _ in 0..<10 {
                    precondition(payload.count >= 3)
                    let size = Int(payload.removeFirst()) * 256 + Int(payload.removeFirst())
                    precondition(size == 240 && size <= payload.count)
                    precondition(payload.first! & 4 != 0, "Opus TOC must signal stereo for these impulses")
                    payload = payload.dropFirst(size)
                }
                precondition(payload.isEmpty)
                messages.append(LiveAudioMessage(frame: spectrum, sequence: i + 1, block: block))
            }
            precondition(encoder.interrupted(by: prefix))
            precondition(encoder.interrupted(by: .init(samples: [], timestampMs: start + 400, discardedFrames: 1)))

            // Simulate irregular live callback boundaries and both normal
            // and delayed polls. No dropped samples or resampler drift.
            var consumed = 0, emitted = 0
            let total = 30 * rate
            while consumed < total {
                let frames = min(total - consumed, (consumed % (rate / 3)) + 2_047)
                let chunk = LiveDialBuffer.Chunk(samples: [Float](repeating: 0, count: frames * 2),
                    timestampMs: start + 400 + Int64(consumed * 1_000 / rate), discardedFrames: 0)
                precondition(!encoder.interrupted(by: chunk))
                guard let output = encoder.blocks(chunk) else { throw CheckError.encoder }
                for block in output {
                    precondition(block.frames <= 9_600 && block.frames.isMultiple(of: 960))
                    precondition(block.timestampMs == start + 400 + Int64(emitted / 48))
                    emitted += block.frames
                }
                consumed += frames
                precondition(encoder.pendingDuration < 0.020)
            }
            precondition(emitted == 30 * 48_000 && encoder.pendingDuration == 0)
        }
        print("PASS native 48 kHz stereo Opus, 30 seconds per input rate, irregular chunks, timing and gap detection")
        return messages
    }

    static func sample(_ index: Int, _ slot: LiveSlot, rate: Int = 48000, age: Double = 0, buffer: LiveDialBuffer? = nil) -> LiveReceiverInput {
        let dial: UInt32 = slot == .rtl ? 462_650_000 : index < 8 ? 9_650_000 : 11_850_000
        let spectrum = RemoteSpectrumFrame(frequency: dial, mode: slot == .rtl ? "GMRS FM" : "Shortwave AM",
            sequence: index, lowerHz: Double(dial) - 100_000, upperHz: Double(dial) + 100_000,
            levels: Data(repeating: 48, count: 512))
        return LiveReceiverInput(frame: spectrum, timestamp: Date().addingTimeInterval(-age),
            dial: buffer, sampleRate: rate,
            tuneEpoch: slot == .rsp && index >= 8 ? 2 : 1,
            monitor: slot == .rsp ? LiveMonitor(state: .rotation, reliable: true, dc: .filtered,
                signalsHz: [dial + 100_001, dial, dial - 100_001]) : nil)
    }

    static func main() async throws {
        let messages = try checkStereo()
        try checkMeter()
        try checkEncodedGain()
        if CommandLine.arguments.contains("--impulses") {
            let directory = URL(fileURLWithPath: ".build/skywave-live/stereo", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("impulses.json")
            try JSONEncoder().encode(messages).write(to: url, options: .atomic)
            print("Wrote synthetic channel fixtures to", url.path)
            return
        }
        for value in ["short", String(repeating: "a", count: 257), "new token with spaces", "abcdefgh12345\r\nbbbbb"] {
            precondition((try? LivePublisherCredential.validate(value)) == nil)
        }
        precondition(LiveDestination.local.publisher.absoluteString == "ws://127.0.0.1:3001/publish")
        precondition(LiveDestination.production.publisher.absoluteString == "wss://skywavelive.com/publish")
        precondition(LiveDestination.staging.publisher.scheme == "wss")
        let input = sample(3, .rtl)
        let encoded = try JSONEncoder().encode(LiveSpectrumMessage(input, slot: .rtl, streamID: "one", sequence: 1, audio: false))
        let body = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        precondition(Set(body.keys) == ["v","type","receiver","streamId","sequence","timestampMs","frequency","mode","lowerHz","upperHz","levels","audioEnabled"])
        precondition(body["audioEnabled"] as? Bool == false)
        let decoded = try JSONDecoder().decode(RemoteSpectrumFrame.self, from: encoded)
        precondition(decoded.valid && decoded.sequence == 1 && decoded.levels == input.frame.levels)
        // The trim and meters belong to the Mac, never to a relay message.
        let frame = LiveSpectrumMessage(input, slot: .rtl, streamID: "one", sequence: 1, audio: true)
        let voiceBlock = LiveAudioBlock(codec: .mulaw, timestampMs: 1, frames: 1, data: Data([255]))
        let voiceMessage = LiveAudioMessage(frame: frame, sequence: 1, block: voiceBlock)
        for message in [messages[0], voiceMessage] {
            var fields: Set<String> = ["v", "type", "receiver", "streamId", "sequence", "timestampMs",
                                       "frequency", "mode", "codec", "sampleRate", "data"]
            if message.codec == .opus { fields.insert("channels") }
            let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as! [String: Any]
            precondition(Set(payload.keys) == fields)
        }
        let coder = LiveVoiceEncoder()
        for rate in [44100,48000] {
            let dial = LiveDialBuffer(generation: 1, rate: rate)
            let source = sample(4, .rsp, rate: rate, buffer: dial)
            let interval = [Float](repeating: 0, count: rate * 2 / 5)
            let pcm = coder.encode(interval, for: source)
            precondition((1500...1601).contains(pcm.count) && pcm.allSatisfy { $0 == 255 })
            let delayed = coder.encode(interval + interval, for: source)
            precondition((3100...3201).contains(delayed.count) && delayed.allSatisfy { $0 == 255 })
            precondition(!sample(8, .rsp, rate: rate, buffer: dial).audioAvailable, "Old generation escaped retune")
            precondition(!sample(4, .rsp, rate: 8000, buffer: dial).audioAvailable)
        }
        precondition(LiveVoiceEncoder.muLaw(-1) == 0 && LiveVoiceEncoder.muLaw(1) == 128 && LiveVoiceEncoder.muLaw(.nan) == 255)
        print("PASS credential validation, dedicated endpoints, spectrum/audio allowlists and 44.1/48 kHz silent PCM conversion")
        if CommandLine.arguments.contains("--audio") { return }
        let environment = ProcessInfo.processInfo.environment
        let port = UInt16(environment["SKYWAVE_TEST_PORT"]!)!
        let token = environment["SKYWAVE_PUBLISH_TOKEN"]!
        func link(_ slot: LiveSlot, _ secret: String) throws -> LivePublisherLink {
            try .init(slot: slot, destination: .local, token: secret, loopbackPort: port)
        }
        let invalid = try link(.rtl, UUID().uuidString)
        _ = await invalid.offer(input, audio: nil)
        try await Task.sleep(for: .milliseconds(400))
        let rejected = await invalid.offer(sample(5, .rtl), audio: nil)
        print("Invalid credential status:", rejected.phase.label)
        guard rejected.phase == .rejected else { throw CheckError.rejection }
        await invalid.stop()

        let rtl = try link(.rtl, token)
        let rsp = try link(.rsp, token)
        let stale = await rtl.offer(sample(1, .rtl, age: 2), audio: nil)
        precondition(stale.phase == .waiting)
        var live = false, recovered = false, reconnect = false
        let permission = LiveAudioPermission()
        let dial = LiveDialBuffer(generation: 1, rate: 48000)
        let interval = [Float](repeating: 0, count: 48000 * 2 / 5)
        for i in 1...36 {
            if i == 10 { permission.revoke() }
            // Stall the first audio write past one poll. During that poll
            // the PCM must stay queued. Repeating the spectrum on the next
            // poll must still deliver all 400 ms of newly captured audio.
            if i == 3 { await rtl.delayNextWrite(.milliseconds(280)) }
            let optedIn = (3..<10).contains(i)
            if optedIn && i != 6 { dial.append(interval) }
            let index = (3...5).contains(i) ? 3 : i == 10 ? 9 : i
            let tick = sample(index, .rtl, buffer: optedIn ? dial : nil)
            let stats = await rtl.offer(tick, audio: i >= 3 ? permission : nil)
            if i == 4 {
                precondition(stats.busyTicks == 1 && stats.drainedDuration == 0.2, "Consumed PCM during busy write")
            }
            if i == 6 {
                precondition(abs(stats.drainedDuration - 0.6) < 0.001 && stats.discardedDuration == 0)
                precondition(stats.audioLive && stats.audioPackets >= 3)
                precondition(stats.meter?.codec == .mulaw && stats.meter?.left.dbFS == -.infinity)
                precondition(stats.audioCodec == .mulaw && (0.5875...0.601).contains(stats.sentDuration) &&
                    stats.sentDuration == stats.encodedDuration)
                print("PASS delayed writer, repeated FFT, 600 ms of PCM and independent audio sequence")
            }
            if i == 10 { precondition(stats.meter == nil && !stats.audioLive) }
            let second = await rsp.offer(i == 11 ? nil : sample(i, .rsp), audio: nil)
            if stats.phase == .live && stats.viewers == 1 && stats.bytesPerSecond > 0 { live = true }
            if stats.phase == .reconnecting { reconnect = true }
            if reconnect && stats.phase == .live && second.phase == .live && stats.viewers == 1 { recovered = true }
            try await Task.sleep(for: .milliseconds(200))
        }
        // Retune through both broadcast modes and back to shortwave. An HD
        // subchannel change must clear the decoder despite the identical dial.
        let expected: LiveAudioCodec = environment["SKYWAVE_TEST_LEGACY_RELAY"] == nil ? .opus : .mulaw
        let listen = LiveAudioPermission()
        let fm = LiveDialBuffer(generation: 2, rate: 48_000)
        let hd1 = LiveDialBuffer(generation: 3, rate: 44_100)
        let hd2 = LiveDialBuffer(generation: 4, rate: 44_100)
        let sw = LiveDialBuffer(generation: 2, rate: 48_000)
        for i in 37...45 {
            let tick: LiveReceiverInput
            switch i {
            case 37, 38:
                if i == 37 {
                    fm.append(impulses(rate: fm.rate, channel: 0) + [Float](repeating: 0, count: 2 * 240))
                }
                tick = broadcast(i, fm)
            case 39, 40:
                hd1.append(impulses(rate: hd1.rate, channel: 1))
                tick = broadcast(i, hd1)
            case 41...43:
                if i < 43 { hd2.append(impulses(rate: hd2.rate, channel: 0)) }
                tick = broadcast(i, hd2, program: 1)
            default:
                sw.append(interval)
                var shortwave = sample(i, .rsp, buffer: sw)
                shortwave.monitor = nil
                tick = shortwave
            }
            let gain = LivePublisherGain(i == 40 ? -24 : -6)
            let status = await rtl.offer(tick, audio: listen, gain: gain)
            if [37, 39, 40, 42].contains(i) {
                let meter = status.meter!
                precondition(meter.codec == expected)
                let expectedDB = Float(gain.decibels) + 20 * log10(Float(expected == .opus ? 0.8 : 0.4))
                if expected == .opus && (i == 39 || i == 40) {
                    precondition(meter.left.heldDBFS == -.infinity && abs(meter.right!.dbFS - expectedDB) < 0.01)
                } else {
                    precondition(abs(meter.left.dbFS - expectedDB) < 0.01)
                    if expected == .opus { precondition(meter.right!.heldDBFS == -.infinity) }
                }
            }
            if [38, 40, 43].contains(i) { precondition(status.audioCodec == expected) }
            if i == 39 && expected == .opus { precondition(abs(status.discardedDuration - 0.005) < 0.001) }
            if i == 41 { precondition(status.phase == .connecting && status.drainedDuration == 0 && status.meter == nil) }
            if i == 43 && expected == .opus {
                precondition(status.sentDuration == 0.4 && status.encodedDuration == 0.4)
            }
            if i == 45 {
                precondition(status.audioCodec == .mulaw && status.meter?.right == nil && status.meter?.left.heldDBFS == -.infinity)
            }
            _ = await rsp.offer(sample(i, .rsp), audio: nil)
            try await Task.sleep(for: .milliseconds(200))
        }
        try await Task.sleep(for: .milliseconds(450))
        let quiet = await rtl.offer(sample(46, .rsp, buffer: sw), audio: listen)
        precondition(quiet.meter == nil && !quiet.audioLive, "Stale audio with fresh spectrum")
        print("PASS FM and HD", expected.label, "HD program reset, fresh negotiation and shortwave mono")
        await rtl.stop()
        let ended = await rtl.offer(input, audio: LiveAudioPermission())
        precondition(ended.phase == .stopped && ended.meter == nil)
        _ = await rsp.offer(sample(46, .rsp), audio: nil)
        try await Task.sleep(for: .milliseconds(300))
        await rsp.stop()
        guard live, reconnect, recovered else { throw CheckError.recovery }
        print("PASS native sender, status, rate, viewer count, stale discard, relay outage, backoff and recovery")
    }

    enum CheckError: Error { case rejection, recovery, encoder }
}
