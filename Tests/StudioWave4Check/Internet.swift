import SwiftUI
@testable import SkywaveSDR

// No Keychain, network or location provider. This fake only supplies local
// server responses and sample packets. The application may never submit data.
@MainActor private struct NoCredentials: APRSISCredentialStorage {
    func load(baseCallsign: String) throws -> APRSISPasscode? { preconditionFailure("Unexpected credential read") }
    func save(_ passcode: APRSISPasscode, baseCallsign: String) throws { preconditionFailure("Unexpected credential save") }
    func remove(baseCallsign: String) throws { preconditionFailure("Unexpected credential removal") }
}

@MainActor private final class InternetFixture: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    private var call = ""
    private(set) var opens = 0
    func start(host: String, port: UInt16) { opens += 1 }
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        call = configuration.callsign
        completion(nil)
    }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        login(configuration: configuration, version: version, completion: completion)
    }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) {
        preconditionFailure("The pending feed must stay pending")
    }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        preconditionFailure("A layout change attempted to send a packet")
    }
    func cancel() {}
    func line(_ text: String) { onEvent?(.bytes(Data((text + "\r\n").utf8))) }
    func simulate(verified: Bool) {
        onEvent?(.ready)
        line("# aprsc Studio-UI")
        line("# logresp \(call) \(verified ? "verified" : "unverified"), server Studio-UI")
    }
}

@MainActor func checkInternet(_ session: RadioSession, _ root: URL) async throws {
    let suite = "StudioInternet-\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let watch = APRSISWatchlist(preferences: prefs, preferenceKey: "internet.watch",
        notify: { _ in preconditionFailure("Unexpected notification") },
        requestPermission: { preconditionFailure("Unexpected permission request") })
    try watch.add("N0PEER-7")
    let wire = InternetFixture()
    let client = APRSISSession(transportFactory: { wire }, automaticMonitoring: false)
    let service = MacAPRSISService(client: client, preferences: prefs, observesLifecycle: false,
        internetWatchlist: watch, credentials: APRSISCredentialStore(storage: NoCredentials()))
    service.settings.callsign = "N0DEMO-IS"
    service.settings.latitude = "39.75"
    service.settings.longitude = "-105"
    service.settings.radiusKM = 75
    try service.connect()
    defer { service.stop() }
    wire.simulate(verified: false)
    wire.line("N0PEER-7>APRS,TCPIP*,qAC,DEMO:!3945.00N/10500.00W>Mobile")
    wire.line("N0BASE>APRS,TCPIP*,qAC,DEMO:!3944.50N/10458.00W-Home")
    service.settings.radiusKM = 200
    let presetID = try service.feedPresets.save(name: "Front Range", subscription: .init(
        range: .init(center: .init(latitude: 39.75, longitude: -105), radiusKM: 100), callsigns: ["N0PEER-7"]))
    let oldFrame = Fixtures.checkFrame
    defer { Fixtures.checkFrame = oldFrame }
    Fixtures.checkFrame = {
        try oldFrame()
        guard client.connected, !client.transmitReady, wire.opens == 1, service.hasPendingFeedChanges,
              client.packetCount == 2, !service.transmitter.automatic.armed else {
            throw RadioError.message("APRS-IS connection, pending filter or sample packets changed")
        }
    }
    let maps = APRSOfflineMapStore(directory: root.appendingPathComponent("internet-maps"), preferences: prefs)
    Fixtures.mapWindows.insert("internet-map")
    defer { Fixtures.mapWindows.remove("internet-map") }
    try await render(APRSISMapView(service: service).environment(\.aprsOfflineStore, maps),
                     "internet-map", width: 1110, height: 1380, compare: true, rootWindow: true)
    try await render(APRSISWatchlistView(watchlist: watch, addWatchedToFeed: service.addWatchedCallsignsToFeed),
                     "internet-watchlist", width: 680, height: 920, compare: true)
    try await render(APRSISFeedPresetView(store: service.feedPresets, settings: .constant(service.settings),
                    loadDisabled: false, load: { _ in preconditionFailure("Unexpected preset change") },
                    isConnected: true, initiallyExpanded: true, initialSelection: presetID).padding(),
                    "internet-presets", width: 690, height: 430, compare: true)

    // An independent simulated socket supplies a review context. No UI opens
    // an authentication prompt, starts a timer, arms a beacon or sends a packet.
    let previewWire = InternetFixture()
    let previewClient = APRSISSession(transportFactory: { previewWire }, automaticMonitoring: false)
    let preview = APRSISTransmitController(session: previewClient, preferences: prefs, namespace: "studio-review",
        automaticPositionProvider: { preconditionFailure("Unexpected location request") },
        automaticTimers: false, allowed: { true })
    let config = APRSISConfiguration(callsign: "N0DEMO-IS", host: "example.invalid",
        subscription: .init(callsigns: ["N0PEER-7"]), accessMode: .transmit)
    try previewClient.start(configuration: config, version: "Studio-UI", passcode: APRSISPasscode("0"))
    defer { previewClient.stop() }
    previewWire.simulate(verified: true)
    let library = APRSMessageLibrary(preferences: prefs)
    try await render(APRSISMessageComposerView(transmitter: preview, recipient: "N0PEER-7", library: library),
                     "internet-compose", width: 580, height: 660, compare: true)
    let message = try preview.prepareMessage(to: "N0PEER-7", text: "Layout sample")
    try await render(APRSISMessageReviewScreen(transmitter: preview, review: message, onSubmitted: {},
                          onCancelled: {}, onEdit: {}, onFailure: { _ in }),
                     "internet-message-review", width: 580, height: 620, compare: true)
    try await render(APRSISBeaconEditorView(transmitter: preview),
                     "internet-beacon", width: 580, height: 790, compare: true)
    try await render(APRSISTransmitSymbolPicker(symbol: .constant("/>")),
                     "internet-symbols", width: 540, height: 730, compare: true)
    let automatic = preview.automatic
    automatic.draft.latitude = "39.75"
    automatic.draft.longitude = "-105"
    automatic.draft.comment = "Offline sample"
    let review = try automatic.prepareReview()
    try await render(APRSISAutomaticBeaconReviewView(automatic: automatic, review: review),
                     "internet-automatic-review", width: 580, height: 790, compare: true)
    guard automatic.preview?.id == review.id, !automatic.armed, !automatic.tracking,
          automatic.submitted == 0, previewWire.opens == 1 else {
        throw RadioError.message("Automatic beacon review changed during a layout switch")
    }
    automatic.cancelPreview()
    var date = Date.now.addingTimeInterval(-600)
    let history = APRSISBeaconHistoryStore(preferences: prefs, namespace: "studio-history", now: { date })
    for index in 0..<6 {
        let packet = try APRSISOutboundPacket.beacon(from: config.callsign, latitude: 39.75 + Double(index) / 10_000,
                                                    longitude: -105, symbol: "/>", comment: "Offline sample")
        let id = try history.begin(packet: packet, origin: index.isMultiple(of: 2) ? .manual : .automatic)
        history.finish(id, status: index == 1 ? .uncertain : .submitted)
        date += 60
    }
    try await render(APRSISBeaconHistoryView(store: history, currentCallsign: config.callsign),
                     "internet-history", width: 720, height: 830, compare: true)
}
