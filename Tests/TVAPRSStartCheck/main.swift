import Foundation
@testable import SkywaveSDR

@MainActor private final class TestCredentials: APRSISCredentialStorage {
    var reads = 0
    func load(baseCallsign: String) throws -> APRSISPasscode? { reads += 1; return try APRSISPasscode("12345") }
    func save(_ passcode: APRSISPasscode, baseCallsign: String) throws { preconditionFailure() }
    func remove(baseCallsign: String) throws { preconditionFailure() }
}

@MainActor private final class TestFeed: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var starts = 0
    var loginLine = ""
    var controls = 0
    func start(host: String, port: UInt16) {
        precondition(host == "feed.invalid" && port == 1234)
        starts += 1
    }
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        login(configuration: configuration, version: version, passcode: nil, completion: completion)
    }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        if configuration.accessMode == .receiveOnly { precondition(passcode == nil) }
        loginLine = try! configuration.loginLine(version: version, passcode: passcode)
        completion(nil)
    }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) {
        controls += 1
        completion(nil)
    }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        preconditionFailure("Reception must never send an APRS packet, including ACKs")
    }
    func cancel() {}
    func line(_ text: String) { onEvent?(.bytes(Data((text + "\r\n").utf8))) }
    func accept() {
        onEvent?(.ready)
        line("# javAPRSSrvr test")
        line("# logresp N0LOC-9 verified, server TEST")
    }
}

@_cdecl("tv_aprs_start_main") func runTVAPRSStartCheck() -> Int32 {
    MainActor.assumeIsolated {
        do { try checkStart(); return 0 }
        catch { preconditionFailure("APRS-IS remote start check failed: \(error)") }
    }
}

@MainActor private func checkStart() throws {
    let id = UUID()
    let frame = try SkywaveRemote.frame(.startAPRSISReceive(id: id))
    guard case .startAPRSISReceive(let decoded) = try JSONDecoder().decode(RemoteMessage.self, from: frame.dropFirst(4)),
          decoded == id else { preconditionFailure("Missing request ID") }
    let suite = "TVAPRSStartCheck.\(id)"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let feed = TestFeed(), credentials = TestCredentials()
    let client = APRSISSession(transportFactory: { feed }, automaticMonitoring: false)
    let mac = MacAPRSISService(client: client, preferences: preferences, observesLifecycle: false,
                                credentials: APRSISCredentialStore(storage: credentials))
    let stopped = mac.snapshot()
    precondition(stopped.valid && stopped.internet?.running == false && stopped.internet?.receiveBlocker != nil)
    let blockedFrame = try SkywaveRemote.frame(.aprs(stopped))
    guard case .aprs(let blocked) = try JSONDecoder().decode(RemoteMessage.self, from: blockedFrame.dropFirst(4)),
          blocked.internet?.running == false, blocked.internet?.receiveBlocker == stopped.internet?.receiveBlocker
    else { preconditionFailure("Setup guidance lost in the relay") }
    precondition(mac.startRemoteReceive().contains("settings") && !client.running && feed.starts == 0)

    // The Mac also supports verified logins. Starting from TV must ignore
    // those saved permissions, even if a server returns a verified response.
    mac.settings = .init(callsign: "N0LOC-9", useArea: false, callsigns: "N0PEER",
                         useCustomServer: true, host: "feed.invalid", port: "1234", accessMode: .transmit)
    let saved = mac.settings, reads = credentials.reads
    let configured = mac.snapshot()
    precondition(configured.revision > stopped.revision && configured.internet?.receiveBlocker == nil && feed.starts == 0)
    mac.settings.port = ""
    let invalid = mac.snapshot()
    precondition(invalid.revision > configured.revision && invalid.internet?.receiveBlocker != nil && feed.starts == 0)
    mac.settings.port = saved.port
    let ready = mac.snapshot()
    precondition(ready.revision > invalid.revision && ready.internet?.receiveBlocker == nil && ready.internet?.running == false)
    precondition(mac.startRemoteReceive().contains("receive-only"))
    let connecting = mac.snapshot()
    precondition(connecting.valid && connecting.revision > ready.revision && connecting.internet?.running == true && !connecting.connected)
    _ = mac.startRemoteReceive()
    precondition(feed.starts == 1 && client.phase == .connecting)
    feed.accept()
    let connected = mac.snapshot()
    precondition(connected.valid && connected.revision > connecting.revision && connected.internet?.running == true && connected.connected)
    precondition(client.connected && !client.transmitReady && !mac.transmitter.automaticAcknowledgements)
    precondition(mac.settings == saved && credentials.reads == reads && feed.loginLine.contains(" pass -1 "))
    precondition(mac.activeConfiguration?.accessMode == .receiveOnly && !mac.hasPendingFeedChanges)
    feed.line("N0PEER>APRS,TCPIP*::N0LOC-9  :hello{42")
    precondition(mac.inbox.records.first?.text == "hello" && !mac.transmitter.ready)
    mac.settings.callsigns = "N0NEXT"
    try mac.applyFeed()
    precondition(feed.starts == 1 && feed.controls == 1 && !client.transmitReady && credentials.reads == reads)
    try mac.applyMapArea(range: .init(center: .init(latitude: 40, longitude: -75), radiusKM: 20))
    precondition(feed.controls == 2 && mac.settings.accessMode == .transmit && mac.activeConfiguration?.accessMode == .receiveOnly)
    feed.onEvent?(.closed("test disconnect"))
    _ = mac.startRemoteReceive()
    precondition(feed.starts == 1 && client.phase == .reconnecting && mac.snapshot().internet?.running == true)
    mac.stop()
    let backToIdle = mac.snapshot()
    precondition(backToIdle.valid && backToIdle.revision > connected.revision && backToIdle.internet?.running == false)

    // An existing local session remains untouched, including its login.
    try mac.connect()
    feed.accept()
    let local = try client.transmitContext()
    _ = mac.startRemoteReceive()
    let current = try client.transmitContext()
    precondition(feed.starts == 2 && local == current && feed.loginLine.contains(" pass 12345 "))
    mac.stop()

    let legacy = try JSONDecoder().decode(RemoteAPRSISState.self,
        from: Data(#"{"server":"feed.invalid","filter":"","loginStatus":"Stopped"}"#.utf8))
    precondition(legacy.valid && legacy.running == nil && legacy.receiveBlocker == nil)
    print("TV APRS-IS receive-only start checks passed")
}
