import Foundation

@main enum PublisherCheck {
    static func sample(_ index: Int, _ slot: LiveSlot, rate: Int = 48000, age: Double = 0) -> LiveReceiverInput {
        let dial: UInt32 = slot == .rtl ? 462_650_000 : index < 8 ? 9_650_000 : 11_850_000
        let spectrum = RemoteSpectrumFrame(frequency: dial, mode: slot == .rtl ? "GMRS FM" : "Shortwave AM",
            sequence: index, lowerHz: Double(dial) - 100_000, upperHz: Double(dial) + 100_000,
            levels: Data(repeating: 48, count: 512))
        return LiveReceiverInput(frame: spectrum, timestamp: Date().addingTimeInterval(-age),
            audio: Array(repeating: 0, count: rate * 2 / 5), sampleRate: rate, audioAvailable: true,
            tuneEpoch: slot == .rsp && index >= 8 ? 2 : 1)
    }

    static func main() async throws {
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
        let coder = LiveVoiceEncoder()
        for rate in [44100,48000] {
            let pcm = coder.encode(sample(4, .rsp, rate: rate))
            precondition((1500...1601).contains(pcm.count) && pcm.allSatisfy { $0 == 255 })
        }
        precondition(LiveVoiceEncoder.muLaw(-1) == 0 && LiveVoiceEncoder.muLaw(1) == 128 && LiveVoiceEncoder.muLaw(.nan) == 255)
        print("PASS credential validation, dedicated endpoints, spectrum allowlist and 44.1/48 kHz silent PCM conversion")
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
        for i in 1...36 {
            if i == 10 { permission.revoke() }
            // An empty PCM interval must not cancel a listener. A revoked
            // permission must mute even with a repeated spectrum sequence.
            let source = sample(i == 10 ? 9 : i, .rtl)
            let tick = i == 6 ? LiveReceiverInput(frame: source.frame, timestamp: source.timestamp,
                audio: [], sampleRate: 48000, audioAvailable: true, tuneEpoch: 1) : source
            let stats = await rtl.offer(tick, audio: i >= 3 ? permission : nil)
            let second = await rsp.offer(i == 11 ? nil : sample(i, .rsp), audio: nil)
            if stats.phase == .live && stats.viewers == 1 && stats.bytesPerSecond > 0 { live = true }
            if stats.phase == .reconnecting { reconnect = true }
            if reconnect && stats.phase == .live && second.phase == .live && stats.viewers == 1 { recovered = true }
            try await Task.sleep(for: .milliseconds(200))
        }
        await rtl.stop()
        let ended = await rtl.offer(input, audio: LiveAudioPermission())
        precondition(ended.phase == .stopped)
        _ = await rsp.offer(sample(37, .rsp), audio: nil)
        try await Task.sleep(for: .milliseconds(300))
        await rsp.stop()
        guard live, reconnect, recovered else { throw CheckError.recovery }
        print("PASS native sender, status, rate, viewer count, stale discard, relay outage, backoff and recovery")
    }

    enum CheckError: Error { case rejection, recovery }
}
