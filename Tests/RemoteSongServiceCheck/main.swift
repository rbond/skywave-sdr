import Foundation

@MainActor private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CheckFailure(message) }
}
@MainActor private func until(_ predicate: @escaping @MainActor () async -> Bool) async throws {
    let end = ContinuousClock.now.advanced(by: .seconds(2))
    while !(await predicate()) {
        guard ContinuousClock.now < end else { throw CheckFailure("Timed out waiting for the service") }
        try await Task.sleep(for: .milliseconds(5))
    }
}
@MainActor private func request(_ fixture: Fixture, id: UUID = UUID()) -> RemoteSongIdentificationRequest {
    let source = fixture.box.target.source!
    return .init(id: id, receiverID: "sdr:" + source.receiverID, frequency: source.frequency, mode: source.mode)
}

@main struct RemoteSongServiceCheck {
    @MainActor static func main() async throws {
        try await routeAndCancelIsolation()
        try await tuningAndSleepInvalidation()
        try await optionalDetailsAndStaleReplies()
        try rateLimitSurvivesSheetReplacement()
        try unsupportedAndMalformedRequests()
        print("RemoteSongServiceCheck passed: selected-receiver routing, owner isolation, stale-tune/sleep invalidation, optional details, persistent pacing and bounded requests.")
    }

    @MainActor static func routeAndCancelIsolation() async throws {
        let mac = Fixture(), phone = Fixture()
        mac.box.target.source!.receiverID = "desk"
        phone.box.target.source!.receiverID = "phone"
        phone.box.target.source!.frequency = 104_700_000
        let key = "sdr:phone", owner = UUID()
        let bridge = RemoteSongIdentificationService(target: { candidate in
            candidate == key ? phone.box.target : mac.box.target
        }, makeStore: { phone.store }, observeLifecycle: false)
        defer { bridge.stop(); mac.store.unbindSource(); phone.store.unbindSource() }
        mac.store.identify()
        let opened = request(phone)
        bridge.watch(opened, owner: owner, selectedKey: key)
        try expect(phone.recognizer.starts.isEmpty, "Opening the phone sheet must not start a provider")
        let identify = request(phone)
        bridge.identify(identify, owner: owner, selectedKey: key)
        bridge.identify(identify, owner: owner, selectedKey: key)
        try expect(phone.recognizer.starts.count == 1, "An ordered duplicate identify must not start another provider")
        mac.radio.emit(mac.frame()); phone.radio.emit(phone.frame())
        try expect(mac.recognizer.frames.count == 1 && phone.recognizer.frames.count == 1,
            "The phone must consume its selected SDR, independently of the Desk")
        bridge.cancel(opened.id, owner: owner, selectedKey: key)
        bridge.cancel(identify.id, owner: UUID(), selectedKey: key)
        try expect(phone.radio.attached, "Stale tokens and other owners must not cancel the query")
        phone.recognizer.deliver(phone.recognizer.starts.last!, .success(.init(title: "Phone Song")))
        try await until { phone.store.phase == .matched }
        let state = bridge.snapshot(owner: owner, selectedKey: key)!
        try expect(state.valid && state.id == identify.id && state.result?.source.receiverID == "phone",
            "The result must preserve the external token and selected physical receiver")
        bridge.watch(nil, owner: owner, selectedKey: key)
        try expect(bridge.snapshot(owner: owner, selectedKey: key) == nil && !phone.radio.attached && mac.radio.attached,
            "Closing the phone sheet must not stop Mac recognition")
    }

    @MainActor static func tuningAndSleepInvalidation() async throws {
        let f = Fixture(), owner = UUID()
        let key = "sdr:" + f.box.target.source!.receiverID
        let bridge = RemoteSongIdentificationService(target: { _ in f.box.target }, makeStore: { f.store }, observeLifecycle: false)
        defer { bridge.stop(); f.store.unbindSource() }
        bridge.watch(request(f), owner: owner, selectedKey: key)
        let current = request(f)
        bridge.identify(current, owner: owner, selectedKey: key)
        let providerID = f.recognizer.starts.last!
        f.box.target.source!.frequency = 99_500_000
        f.box.target.source!.tuneEpoch += 1
        let changed = bridge.snapshot(owner: owner, selectedKey: key)!
        try expect(changed.valid && changed.phase == .unavailable && changed.result == nil && !f.radio.attached,
            "A tuning change must invalidate pending capture before the periodic monitor")
        f.recognizer.deliver(providerID, .success(.init(title: "Old Tune")))
        try await Task.sleep(for: .milliseconds(20))
        try expect(f.store.result == nil, "A late provider callback must not revive the old tune")
        bridge.pause()
        try expect(!f.radio.attached, "Mac sleep must never restart capture")
        bridge.forget(owner)
        bridge.watch(request(f), owner: owner, selectedKey: key)
        let waiting = bridge.snapshot(owner: owner, selectedKey: key)!
        try expect(waiting.phase == .ready && waiting.result == nil, "A fresh view must start with current source state")
        bridge.pause()
        let paused = bridge.snapshot(owner: owner, selectedKey: key)!
        try expect(paused.valid && paused.phase == .failed && paused.result == nil,
            "A phone that stays connected over sleep must be told its result is no longer current")
    }

    @MainActor static func optionalDetailsAndStaleReplies() async throws {
        let f = Fixture(key: "test-only-key"), owner = UUID()
        let key = "sdr:" + f.box.target.source!.receiverID
        let bridge = RemoteSongIdentificationService(target: { _ in f.box.target }, makeStore: { f.store }, observeLifecycle: false)
        defer { bridge.stop(); f.store.unbindSource() }
        let opened = request(f)
        bridge.watch(opened, owner: owner, selectedKey: key)
        let current = request(f)
        bridge.identify(current, owner: owner, selectedKey: key)
        f.recognizer.deliver(f.recognizer.starts.last!, .success(.init(id: "song", title: "Matched Song")))
        try await until { f.store.phase == .matched }
        bridge.requestDetails(opened.id, owner: owner, selectedKey: key)
        let priorCalls = await f.details.calls.count
        try expect(priorCalls == 0, "A stale view token must never spend OpenAI credits")
        bridge.requestDetails(current.id, owner: owner, selectedKey: key)
        try await until { await f.details.calls.count == 1 }
        bridge.requestDetails(current.id, owner: owner, selectedKey: key)
        try expect(bridge.snapshot(owner: owner, selectedKey: key)!.detailsLoading,
            "The phone must receive the per-request details-loading state")
        bridge.watch(nil, owner: owner, selectedKey: key)
        await f.details.complete("song", with: "An old response")
        try await Task.sleep(for: .milliseconds(20))
        try expect(bridge.snapshot(owner: owner, selectedKey: key) == nil && f.store.details == nil,
            "A dismissed phone query must discard a reply that ignored cancellation")
    }

    @MainActor static func rateLimitSurvivesSheetReplacement() throws {
        let f = Fixture(), owner = UUID()
        let key = "sdr:" + f.box.target.source!.receiverID
        let bridge = RemoteSongIdentificationService(target: { _ in f.box.target }, makeStore: { f.store }, observeLifecycle: false)
        defer { bridge.stop(); f.store.unbindSource() }
        bridge.watch(request(f), owner: owner, selectedKey: key)
        bridge.identify(request(f), owner: owner, selectedKey: key)
        bridge.watch(nil, owner: owner, selectedKey: key)
        bridge.watch(request(f), owner: owner, selectedKey: key)
        bridge.identify(request(f), owner: owner, selectedKey: key)
        let state = bridge.snapshot(owner: owner, selectedKey: key)!
        try expect(f.recognizer.starts.count == 1 && state.valid && state.phase == .failed,
            "Closing and reopening the sheet must not bypass the connection's request pacing")
    }

    @MainActor static func unsupportedAndMalformedRequests() throws {
        let f = Fixture(), owner = UUID()
        let key = "sdr:" + f.box.target.source!.receiverID
        var made = 0
        let bridge = RemoteSongIdentificationService(target: { _ in
            SongListeningTarget(unavailableReason: "Unsupported direct source")
        }, makeStore: { made += 1; return f.store }, observeLifecycle: false)
        defer { bridge.stop(); f.store.unbindSource() }
        bridge.watch(.init(receiverID: "", frequency: 0, mode: ""), owner: owner, selectedKey: key)
        try expect(made == 0, "Malformed requests must not create a provider/store")
        bridge.watch(request(f), owner: owner, selectedKey: key)
        bridge.identify(request(f), owner: owner, selectedKey: key)
        try expect(f.recognizer.starts.isEmpty && bridge.snapshot(owner: owner, selectedKey: key)?.phase == .unavailable,
            "Unsupported sources must never acquire or start a radio")
    }
}
