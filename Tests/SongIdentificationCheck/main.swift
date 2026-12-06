import Foundation

@MainActor private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CheckFailure(message) }
}

@MainActor private func until(_ message: String, _ predicate: @escaping @MainActor () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !(await predicate()) {
        if ContinuousClock.now >= deadline { throw CheckFailure("Timed out: " + message) }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor private func settle() async throws { try await Task.sleep(for: .milliseconds(25)) }
private func match(_ id: String = "song-one") -> SongMatch { SongMatch(id: id, title: id, artist: "Test Artist") }

@main struct SongIdentificationCheck {
    @MainActor static func main() async throws {
        try await captureAndCancellation()
        try await concurrentClientsShareCapture()
        try captureCapacityPreservesExistingRequests()
        try await retuneBeforeMonitor()
        try await sameFrequencyChanges()
        try await providerResultsAndTimeout()
        try await unavailableDuringCapture()
        try await missingKeyDoesNotCallOpenAI()
        try await staleDetailsCannotReplaceCurrent()
        try modelRoundTrip()
        print("SongIdentificationCheck passed: capture routing, cancellation, retune/source races, timeout/no-match, optional details, Codable models.")
    }

    @MainActor static func concurrentClientsShareCapture() async throws {
        let mac = Fixture(), phone = Fixture(), other = Fixture()
        defer { mac.store.unbindSource(); phone.store.unbindSource(); other.store.unbindSource() }
        phone.box.target.radio = mac.radio
        mac.store.identify(); phone.store.identify(); other.store.identify()
        mac.radio.emit(mac.frame())
        try expect(mac.recognizer.frames.count == 1 && phone.recognizer.frames.count == 1,
            "Mac and phone must both receive the selected receiver's PCM without replacing each other")
        try expect(other.recognizer.frames.isEmpty, "A different receiver must not receive shared PCM")
        mac.store.cancel()
        try expect(mac.radio.attached, "Cancelling the Mac request must retain the phone's audio observer")
        mac.radio.emit(mac.frame())
        try expect(mac.recognizer.frames.count == 1 && phone.recognizer.frames.count == 2,
            "Only the remaining phone query may receive PCM after Mac cancellation")
        let phoneID = phone.recognizer.starts.last!
        phone.recognizer.deliver(phoneID, .success(match("phone-song")))
        try await until("phone match remains independent") { phone.store.phase == .matched }
        try expect(!mac.radio.attached && other.radio.attached,
            "Completing the last shared query must detach only that receiver's tap")
        try expect(mac.store.result == nil && phone.store.result?.match.id == "phone-song",
            "The phone result must not be published into the Mac's cancelled surface")
    }

    @MainActor static func captureCapacityPreservesExistingRequests() throws {
        let fixtures = (0..<5).map { _ in Fixture() }
        defer { fixtures.forEach { $0.store.unbindSource() } }
        let radio = fixtures[0].radio
        for fixture in fixtures { fixture.box.target.radio = radio; fixture.store.identify() }
        try expect(fixtures.prefix(4).allSatisfy { $0.store.phase == .listening },
            "The bounded shared receiver must retain admitted clients")
        try expect(fixtures[4].store.phase == .failed && radio.attached,
            "An excess request must report busy without removing admitted clients")
        radio.emit(fixtures[0].frame())
        try expect(fixtures.prefix(4).allSatisfy { $0.recognizer.frames.count == 1 }
            && fixtures[4].recognizer.frames.isEmpty,
            "Only admitted clients may receive a shared block")
    }

    @MainActor static func captureAndCancellation() async throws {
        let f = Fixture(); defer { f.store.unbindSource() }
        try expect(f.store.phase == .ready, "A live source must be ready without starting recognition")
        try expect(f.recognizer.starts.isEmpty && !f.radio.attached, "Binding must not capture automatically")
        f.store.identify()
        let id = f.recognizer.starts.last!
        try expect(f.store.phase == .listening && f.radio.attached, "Identify must attach only its audio consumer")
        f.radio.emit(f.frame())
        f.radio.emit(f.frame(frequency: 104_700_000))
        f.radio.emit(f.frame(generation: 6))
        f.radio.emit(f.frame(mode: .broadcastAM))
        try expect(f.recognizer.frames.count == 1, "Old tune/mode PCM must not reach the current recognition request")
        try expect(f.recognizer.frames[0].samples == f.frame().samples && f.recognizer.frames[0].requestID == id,
            "Capture must forward the selected live PCM and request identity unchanged")
        f.store.cancel()
        try expect(!f.radio.attached && f.recognizer.cancellations.contains(id), "Cancel must detach capture and cancel the provider")
        f.recognizer.deliver(id, .success(match()))
        try await settle()
        try expect(f.store.result == nil && f.store.phase == .ready, "A callback already queued when cancelled must not publish a song")
        f.store.identify()
        let second = f.recognizer.starts.last!
        f.store.unbindSource()
        try expect(!f.radio.attached && f.recognizer.cancellations.contains(second) && f.store.phase == .unavailable,
            "Closing the source must tear down an active query")
    }

    @MainActor static func retuneBeforeMonitor() async throws {
        let f = Fixture(); defer { f.store.unbindSource() }
        f.store.identify(); let old = f.recognizer.starts.last!
        f.box.target.source!.frequency = 104_700_000
        f.box.target.source!.tuneEpoch += 1
        // Do not call refreshSource. A callback can arrive before the 250 ms
        // monitor tick, and must re-read the actual source before accepting it.
        f.recognizer.deliver(old, .success(match("old-station")))
        try await until("retune invalidates an in-flight callback") { f.store.phase != .listening }
        try expect(f.store.result == nil && f.store.source?.frequency == 104_700_000 && !f.radio.attached,
            "Retune must discard the old song even before the next source poll")
    }

    @MainActor static func sameFrequencyChanges() async throws {
        let f = Fixture(mode: .hdRadio); defer { f.store.unbindSource() }
        f.store.identify(); let first = f.recognizer.starts.last!
        f.radio.emit(f.frame(program: 1))
        f.radio.emit(f.frame(sampleRate: 44_100))
        try expect(f.recognizer.frames.count == 1, "Audio from a different HD program must not enter the query")
        try expect(f.recognizer.frames[0].sampleRate == 44_100, "HD PCM must retain its native sample rate at the recognition boundary")
        f.box.target.source!.tuneEpoch += 1
        f.recognizer.deliver(first, .success(match("previous-generation")))
        try await until("same-frequency restart invalidation") { f.store.phase != .listening }
        try expect(f.store.result == nil, "Restarting at the same frequency must invalidate the old generation")

        f.store.identify(); let hdProgram = f.recognizer.starts.last!
        f.box.target.source!.program = 2
        f.recognizer.deliver(hdProgram, .success(match("previous-hd-program")))
        try await until("HD program selection invalidation") { f.store.phase != .listening }
        try expect(f.store.result == nil, "A different HD program at the same RF frequency must invalidate the earlier song")

        f.store.identify(); let second = f.recognizer.starts.last!
        let replacement = FakeRadio()
        f.box.target.radio = replacement
        f.recognizer.deliver(second, .success(match("old-engine")))
        try await until("receiver engine replacement invalidation") { f.store.phase != .listening }
        try expect(f.store.result == nil && !f.radio.attached, "Replacing the engine at identical tuning must detach and reject its result")

        f.store.identify(); let third = f.recognizer.starts.last!
        f.box.target.source!.receiverID = "sdr:second"
        f.recognizer.deliver(third, .success(match("other-receiver")))
        try await until("same-frequency receiver selection invalidation") { f.store.phase != .listening }
        try expect(f.store.result == nil && !replacement.attached, "A different physical receiver at the same frequency must have its own result")
    }

    @MainActor static func providerResultsAndTimeout() async throws {
        let f = Fixture(); defer { f.store.unbindSource() }
        f.store.identify(); let id = f.recognizer.starts.last!
        f.recognizer.deliver(id, .failure(.noMatch))
        try await until("explicit no match") { f.store.phase == .noMatch }
        try expect(!f.radio.attached && f.store.result == nil, "No match must stop sample collection")
        f.store.identify(); let failed = f.recognizer.starts.last!
        f.recognizer.deliver(failed, .failure(.unavailable("Service unavailable")))
        try await until("provider error") { f.store.phase == .failed }
        try expect(f.store.message == "Service unavailable" && !f.radio.attached, "Service failures must remain actionable and detach audio")

        let t = Fixture(timeout: .milliseconds(35)); defer { t.store.unbindSource() }
        t.store.identify(); let timedOut = t.recognizer.starts.last!
        try await until("recognition timeout") { t.store.phase == .noMatch }
        try expect(!t.radio.attached && t.recognizer.cancellations.contains(timedOut), "Timeout must stop capture and cancel the provider")
        t.recognizer.deliver(timedOut, .success(match("too-late")))
        try await settle()
        try expect(t.store.phase == .noMatch && t.store.result == nil, "A result after timeout must not restore the expired query")
    }

    @MainActor static func unavailableDuringCapture() async throws {
        let f = Fixture(); defer { f.store.unbindSource() }
        f.store.identify(); let id = f.recognizer.starts.last!
        f.box.target.unavailableReason = "Choose Go Live in Receiver Desk."
        f.recognizer.deliver(id, .success(match("live-audio-during-replay")))
        try await until("replay/stop disallows a pending result") { f.store.phase == .unavailable }
        try expect(f.store.result == nil && !f.radio.attached, "Unavailable audio must reject pending matches and stop capture")
        let starts = f.recognizer.starts.count
        f.store.identify()
        try expect(f.recognizer.starts.count == starts, "An unavailable source must not start another query")
    }

    @MainActor static func missingKeyDoesNotCallOpenAI() async throws {
        let f = Fixture(); defer { f.store.unbindSource() }
        f.store.identify(); let id = f.recognizer.starts.last!
        f.recognizer.deliver(id, .success(match()))
        try await until("song match without an API key") { f.store.phase == .matched }
        try expect(f.store.result?.match.id == "song-one" && !f.store.hasOpenAIKey, "Shazam results must work without an OpenAI key")
        f.store.requestDetails()
        try await settle()
        let calls = await f.details.calls
        try expect(calls.isEmpty && !f.store.detailsLoading && f.store.detailsError != nil,
            "Missing credentials must produce guidance without calling OpenAI")
        try expect(f.store.result?.requestID == id, "A details configuration problem must preserve the recognized song")
    }

    @MainActor static func staleDetailsCannotReplaceCurrent() async throws {
        let f = Fixture(key: "fake-test-key"); defer { f.store.unbindSource() }
        f.store.identify(); let first = f.recognizer.starts.last!
        f.recognizer.deliver(first, .success(match("first-song")))
        try await until("first match") { f.store.result?.requestID == first }
        f.store.requestDetails()
        try await until("first details request") { await f.details.calls.count == 1 }

        // A new identification at the same tuning still creates a new song
        // request; the earlier details response must never replace it.
        f.store.identify(); let second = f.recognizer.starts.last!
        f.recognizer.deliver(second, .success(match("second-song")))
        try await until("second match") { f.store.result?.requestID == second }
        f.store.requestDetails()
        try await until("second details request") { await f.details.calls.count == 2 }
        await f.details.complete("second-song", with: "Current song details")
        try await until("current details visible") { f.store.details == "Current song details" }
        await f.details.complete("first-song", with: "Stale song details")
        try await settle()
        try expect(f.store.details == "Current song details" && f.store.result?.requestID == second && !f.store.detailsLoading,
            "A cancelled earlier details response must not overwrite a later match or summary")

        f.box.target.source!.tuneEpoch += 1
        f.store.refreshSource()
        try expect(f.store.result == nil && f.store.details == nil, "A receiver restart must clear both match and details")
    }

    @MainActor static func modelRoundTrip() throws {
        let source = SongSourceContext(receiverID: "physical:unique", receiverName: "RSPdx",
            frequency: 101_100_000, mode: ReceiverMode.hdRadio.rawValue, program: 2, tuneEpoch: 31)
        let found = SongMatch(id: "catalog:example", title: "Café Dreams", artist: "Example Artist",
            artworkURL: URL(string: "https://example.com/art.jpg"),
            appleMusicURL: URL(string: "https://music.apple.com/us/album/example/1"),
            shazamURL: URL(string: "https://www.shazam.com/track/1"), genres: ["Rock", "Pop"])
        let result = SongIdentificationResult(requestID: UUID(), source: source, match: found,
            matchedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let encoded = try JSONEncoder().encode(result)
        let decoded = try JSONDecoder().decode(SongIdentificationResult.self, from: encoded)
        try expect(decoded == result,
            "Receiver-scoped result metadata must survive Codable transfer without losing identity")
        let minimal = SongMatch(id: "minimal", title: "Unknown artist")
        let data = try JSONEncoder().encode(minimal)
        let decodedMinimal = try JSONDecoder().decode(SongMatch.self, from: data)
        try expect(decodedMinimal == minimal,
            "Artwork, links and artist must remain optional")
    }
}
