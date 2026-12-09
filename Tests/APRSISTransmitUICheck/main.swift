import AppKit
import Foundation
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class TransmitUIWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var logins = 0
    var packets: [APRSISOutboundPacket] = []
    func start(host: String, port: UInt16) {}
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) { logins += 1; completion(nil) }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) { logins += 1; completion(nil) }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) { completion(nil) }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        packets.append(packet); completion(.success(()))
    }
    func cancelSend(_ requestID: UUID) {}
    func cancel() {}
    func line(_ value: String) { onEvent?(.bytes(Data((value + "\r\n").utf8))) }
}

@_cdecl("aprs_is_transmit_ui_check_main") func aprsISTransmitUICheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do { try await runChecks(); finished = true }
            catch { preconditionFailure("Transmit UI check failed: \(error)") }
        }
        let deadline = Date().addingTimeInterval(60)
        while !finished && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(finished, "Transmit UI renders timed out")
        return 0
    }
}

@MainActor private func runChecks() async throws {
    var checks = 0
    func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
    let suite = "APRSISTransmitUIQA." + UUID().uuidString, preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let wire = TransmitUIWire(), session = APRSISSession(transportFactory: { wire }, automaticMonitoring: false)
    let transmitter = APRSISTransmitController(session: session, preferences: preferences,
        namespace: "UI-QA", allowed: { true })
    let inbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "UI-QA.received")
    let folder = URL(fileURLWithPath: ".build/aprs-is-transmit-ui-check", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func textFields(in view: NSView) -> [String] {
        (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap { textFields(in: $0) }
    }
    @discardableResult func render<V: View>(_ view: V, name: String, width: CGFloat = 560, height: CGFloat = 760,
                         dark: Bool = false, minimumBytes: Int = 5_000,
                         inspect: (@MainActor (NSView) -> Void)? = nil) async throws -> Data {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: width, height: height, alignment: .topLeading)
            .background(dark ? Color.black : Color.white))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(200))
        window.setContentSize(.init(width: width, height: height)); host.layoutSubtreeIfNeeded()
        check(host.bounds.width == width && host.bounds.height == height, "\(name) fits the intended native viewport")
        inspect?(host)
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = bitmap.representation(using: .png, properties: [:])!
        try png.write(to: folder.appendingPathComponent(name + ".png"))
        check(png.count > minimumBytes, "\(name) renders settled native controls")
        window.contentView = nil; window.close(); return png
    }
    check(Bundle.main.url(forResource: "Assets", withExtension: "car") != nil
          && Bundle.main.url(forResource: "APRSSymbolNames", withExtension: "json") != nil
          && Bundle.main.url(forResource: "APRSSymbols-CREDITS", withExtension: "txt") != nil,
          "Harness bundles the real offline symbol atlas, names and licenses")
    check(APRSSymbol(rawValue: "/>")?.name == "Car", "Bundled symbol descriptions load through the production catalog")
    check(NSImage(named: "APRSSymbolPrimary") != nil && NSImage(named: "APRSSymbolAlternate") != nil
          && NSImage(named: "APRSSymbolOverlays") != nil, "All three artwork sheets resolve from the real app bundle")
    let car = try await render(APRSStationMapIcon(symbol: "/>", isSelected: false), name: "art-car", width: 80, height: 80, minimumBytes: 500)
    let person = try await render(APRSStationMapIcon(symbol: "/[", isSelected: false), name: "art-person", width: 80, height: 80, minimumBytes: 500)
    check(car != person, "Known car and person render different actual artwork rather than identical fallback icons")
    let draftPrefix = transmitter.beaconDraftPreferencePrefix
    preferences.set("34.12500", forKey: draftPrefix + "latitude")
    preferences.set("-84.50000", forKey: draftPrefix + "longitude")
    preferences.set("A#", forKey: draftPrefix + "symbol")
    preferences.set("Saved Internet draft", forKey: draftPrefix + "comment")
    try await render(APRSISBeaconEditorView(transmitter: transmitter), name: "beacon-receive-only") { host in
        let fields = textFields(in: host)
        check(fields.contains("34.12500") && fields.contains("-84.50000"),
              "A new Internet beacon editor restores its saved manual coordinates")
    }
    try await render(APRSISBeaconEditorView(transmitter: transmitter), name: "beacon-reopened-draft") { host in
        let fields = textFields(in: host)
        check(fields.contains("34.12500") && fields.contains("-84.50000"),
              "Closing and reopening the Internet editor retains manual coordinates")
    }
    let independent = APRSISTransmitController(session: session, preferences: preferences,
        namespace: "Other-device-QA", allowed: { true })
    try await render(APRSISBeaconEditorView(transmitter: independent), name: "beacon-independent-draft") { host in
        let fields = textFields(in: host)
        check(!fields.contains("34.12500") && !fields.contains("-84.50000"),
              "Another Internet draft namespace cannot inherit the first device's beacon coordinates")
    }
    check(preferences.string(forKey: draftPrefix + "symbol") == "A#"
        && preferences.string(forKey: draftPrefix + "comment") == "Saved Internet draft",
          "Reopening preserves the full-table symbol and comment without changing the draft")
    try await render(APRSISBeaconPanel(transmitter: transmitter), name: "beacon-panel-receive-only", width: 320, height: 350)
    try await render(APRSISMessageComposerView(transmitter: transmitter, recipient: "N0PEER-7"),
        name: "composer-receive-only", height: 560)
    check(wire.logins == 0 && wire.packets.isEmpty, "Opening editors never connects or sends without explicit user actions")
    check(!transmitter.ready && !transmitter.automaticAcknowledgements, "Receive-only rendering cannot enable transmission or acknowledgements")

    let configuration = APRSISConfiguration(callsign: "N0QA-IS", subscription: .init(callsigns: ["N0PEER"]), accessMode: .transmit)
    try session.start(configuration: configuration, version: "UI-QA", passcode: APRSISPasscode("12345"))
    wire.onEvent?(.ready); wire.line("# aprsc UI-QA"); wire.line("# logresp N0QA-IS verified, server UI-QA")
    check(transmitter.ready, "Fake matching verified login establishes the actual controller's readiness")
    try await render(APRSISBeaconPanel(transmitter: transmitter), name: "beacon-panel-ready", width: 320, height: 350, dark: true)
    try await render(APRSISBeaconEditorView(transmitter: transmitter), name: "beacon-verified-dark", dark: true)
    try await render(APRSISMessageComposerView(transmitter: transmitter, recipient: "N0PEER-7"),
        name: "composer-verified", height: 560)
    try await render(APRSISTransmitSymbolPicker(symbol: .constant("A#")), name: "symbol-overlay-dark", height: 780, dark: true)
    check(wire.packets.isEmpty && !transmitter.automaticAcknowledgements,
          "Opening verified editors and the full symbol picker never transmits or arms automatic acknowledgements")
    let message = APRSPacket(tnc2: "N0PEER-7>APRS,TCPIP*::N0QA-IS  :Hello from the incoming feed{42")!
    inbox.receive(message.received(on: .init(kind: .aprsIS)), localCallsign: "N0QA-IS", path: "", acknowledge: false, send: nil)
    let review = try transmitter.prepareMessage(to: "N0PEER-7", text: "A reviewed Internet message")
    let id = try transmitter.confirmSend(review)
    for _ in 0..<20 where transmitter.records.first?.delivery == .pending { await Task.yield() }
    check(transmitter.records.first?.delivery == .awaitingAcknowledgement && wire.packets.count == 1,
          "Explicit fixture confirmation establishes submitted outbox state using only a fake writer")
    try await render(ScrollView { APRSISMessagesView(transmitter: transmitter, inbox: inbox).padding(12) },
        name: "messages-320-submitted", width: 320, height: 1_200)
    let ack = APRSPacket(tnc2: "N0PEER-7>APRS,TCPIP*::N0QA-IS  :ack\(review.identifier)")!
    transmitter.receive(ack.received(on: .init(kind: .aprsIS)))
    check(transmitter.records.first?.delivery == .acknowledged, "Matching fake recipient response establishes distinct acknowledged state")
    try await render(ScrollView { APRSISMessagesView(transmitter: transmitter, inbox: inbox).padding(12) },
        name: "messages-320-acknowledged", width: 320, height: 1_200, dark: true)
    check(wire.packets.count == 1 && inbox.records.count == 1 && !transmitter.automaticAcknowledgements,
          "Rendering history and replies never adds sends or automatic ACKs")
    let corruptKey = "UI-corrupt.internetOutbox.v1", corruptData = Data("unreadable outgoing history".utf8)
    preferences.set(corruptData, forKey: corruptKey)
    let corrupt = APRSISTransmitController(session: session, preferences: preferences,
        namespace: "UI-corrupt", allowed: { true })
    check(corrupt.historyNeedsReset && corrupt.storageError != nil,
          "Unreadable outgoing history exposes an explicit recovery state")
    try await render(ScrollView { APRSISMessagesView(transmitter: corrupt, inbox: inbox).padding(12) },
        name: "messages-320-unreadable", width: 320, height: 1_100)
    check(preferences.data(forKey: corruptKey) == corruptData,
          "Rendering recovery controls preserves unreadable history until explicit reset")
    transmitter.cancelMessage(id: id); session.stop()
    check(!transmitter.ready, "Closing the fake session removes UI readiness")
    print("PASS: \(checks) native APRS-IS transmit UI assertions; receive-only/verified beacon and message editors, full-symbol picker and 320-point submitted/acknowledged message content. Fake transport only; no actual location, Keychain, network, notifications or RF. iPhone presentation remains a device check.")
}
