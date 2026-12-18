import AppKit
import MapKit
import SwiftUI
@testable import SkywaveSDR

// Exercise the same live preference boundary as the map. These are independent
// offscreen hosts for the production sheet bodies, not simulated mouse events.
private struct DetailHost<Content: View>: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    let content: Content
    var body: some View {
        content.studioMapWindow(layout == .studio)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

@MainActor func checkMapDetails(session: RadioSession, preferences: UserDefaults,
                                maps: APRSOfflineMapStore, output: URL) async throws {
    let tools = session.sdrAPRSTools
    let library = APRSMessageLibrary(preferences: preferences)
    try library.saveContact(name: "Test station", callsign: "N0TEST", favorite: true)
    try library.saveQuickMessage(title: "Reception", text: "Test reception")
    let expectedIDs = tools.history.recent.map(\.id)
    let sessionCount = tools.sessionPacketCount
    let initialLayout = preferences.string(forKey: ReceiverDeskLayout.preferenceKey)
    let initialAppearance = preferences.string(forKey: StudioAppearance.preferenceKey)
    defer {
        preferences.set(initialLayout, forKey: ReceiverDeskLayout.preferenceKey)
        preferences.set(initialAppearance, forKey: StudioAppearance.preferenceKey)
    }

    func render<V: View>(_ view: V, _ name: String, width: CGFloat = 720, height: CGFloat = 730,
                         compare: Bool = false) async throws {
        let size = NSSize(width: width, height: height)
        preferences.set(compare ? "classic" : "studio", forKey: ReceiverDeskLayout.preferenceKey)
        preferences.set("dark", forKey: StudioAppearance.preferenceKey)
        let host = NSHostingView(rootView: DetailHost(content: view)
            .environment(\.aprsOfflineStore, maps).defaultAppStorage(preferences))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFront(nil)
        defer { window.contentView = nil; window.close() }
        var frames = Set<Data>()
        for state in compare ? ["classic", "studio", "light", "return"] : ["studio"] {
            let studio = state == "studio" || state == "light"
            preferences.set(studio ? "studio" : "classic", forKey: ReceiverDeskLayout.preferenceKey)
            if studio { preferences.set(state == "light" ? "light" : "dark", forKey: StudioAppearance.preferenceKey) }
            try await Task.sleep(for: .milliseconds(480))
            // The Classic navigation toolbar and Studio's in-content header
            // have different heights. Size the content after AppKit has
            // attached or removed that toolbar, then compare equal viewports.
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            if name == "station" {
                // The embedded MapKit tiles arrive after the rest of the form.
                try await Task.sleep(for: .seconds(2))
            }
            let appearance: NSAppearance.Name? = studio ? (state == "light" ? .aqua : .darkAqua) :
                NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            guard host.bounds.size == size, window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == appearance,
                  tools.isReceiving, tools.history.recent.map(\.id) == expectedIDs, tools.sessionPacketCount == sessionCount,
                  !session.kenwoodRemoteAPRS.serial.isRunning, !session.kenwoodRemoteAPRS.beacon.isAutomatic,
                  !maps.useOfflineMaps, maps.downloadProgress == nil else {
                throw Failure("\(name) \(state) changed size (\(host.bounds.size)), appearance, input or stored data")
            }
            if state == "return" { continue }
            let url = output.appendingPathComponent("\(name)-\(state).png")
            try capture(host, to: url)
            let frame = try Data(contentsOf: url)
            guard frame.count > 8_000, frames.insert(frame).inserted else {
                throw Failure("\(name) \(state) did not draw distinct content")
            }
        }
        print("PASS  \(name) at \(size), \(frames.count) presentation(s)")
    }

    func packet(_ line: String) throws -> APRSPacket {
        guard let packet = APRSPacket(tnc2: line) else { throw Failure("Bad fixture: \(line)") }
        return packet.received(on: .init(kind: .sdr))
    }
    let relayed = try packet("N0MOB-7>APRS,N0RLY-1*,WIDE2-1:>Test mobile")
    let second = try packet("N0MOB-7>APRS,WIDE1-1,WIDE2-1:>Test mobile")
    let wrapped = try packet("N0GATE>APRS:}N0WX>APRS,TCPIP*:>Weather report")
    guard let sample = tools.history.recent.first, let station = tools.history.stations[sample.station] else {
        throw Failure("No retained APRS station")
    }
    try await render(APRSReceptionInspectorView(record: .init(packet: relayed, recent: [relayed, second])),
                     "reception", width: 680, height: 750, compare: true)
    try await render(APRSReceptionInspectorView(record: .init(packet: wrapped, recent: [wrapped])),
                     "reception-third-party", width: 580, height: 600)
    try await render(APRSReceptionInspectorView(record: .init(packet: sample, recent: [], isSample: true)),
                     "reception-sample", width: 580, height: 600)
    for tab in APRSDirectTool.allCases {
        try await render(APRSLocalToolsView(session: session, source: .sdr, panel: tab,
                                            library: library, window: .local),
                         "tools-" + tab.rawValue.lowercased(), compare: true)
    }
    try await render(APRSLocalToolsView(session: session, source: .kiss, panel: .health,
                                        library: library, window: .local), "tools-usb", width: 660, height: 640)
    try await render(NavigationStack {
        APRSDirectStationDetail(link: tools, station: station, canCompose: false) { }
    }.formStyle(.grouped), "station", width: 590)
    try await render(APRSWatchlistView(watchlist: tools.watchlist, library: library), "watchlist", width: 580)
    try await render(APRSMessageLibraryView(library: library), "library", width: 580)
    try await render(APRSContactEditor(library: library, initialCallsign: "N0WX"), "contact", width: 500, height: 360)
    try await render(APRSQuickMessageEditor(library: library, initialText: "Test draft"), "quick", width: 500, height: 420)
    try await render(APRSMessageReviewPage(station: "N0CALL", recipient: "N0TEST", text: "Test message",
        routeSummary: "Simulated USB KISS", problem: { "Test input has no sender" },
        send: { preconditionFailure("Unexpected send") }, cancel: {}), "review", width: 500, height: 550)
    let beacon = try APRSOutboundPacket.beacon(from: "N0TEST", path: "WIDE1-1", latitude: 33.75,
                                                longitude: -84.39, symbol: "-", comment: "Test preview")
    try await render(MacAPRSBeaconReviewView(radioLabel: "Simulated USB KISS", radioDetail: "Preview only",
        packet: beacon, position: nil, expiresAt: .now.addingTimeInterval(60), canTransmit: { false },
        transmit: { _ in preconditionFailure("Unexpected beacon") }, cancel: {}), "beacon", width: 520, height: 630)
    let attempts = APRSSentBeaconHistoryStore(preferences: preferences, namespace: "studio-check")
    try await render(APRSSentBeaconHistoryView(store: attempts, currentCallsign: "N0TEST"), "sent", width: 640)
    let packets = try ["N0WX>APRS:T#001,120,060,000,000,000,10110000",
                       "N0WX>APRS:T#002,123,064,000,000,000,10110000",
                       "N0TEST>APRS::BLN1     :Club meeting at 1900 local"].map(packet)
    let snapshot = APRSDataSnapshot(packets: packets)
    guard let telemetry = snapshot.telemetry.first, snapshot.bulletins.count == 1 else { throw Failure("Missing data fixtures") }
    for panel in [APRSDataPanel.telemetry, .bulletins] {
        try await render(APRSDataView(packets: packets, panel: panel, context: "Simulated local APRS reception"),
                         panel.rawValue.lowercased(), width: 600, height: 600)
    }
    try await render(APRSTelemetryDetail(station: telemetry, recent: packets), "telemetry-detail", width: 600)
    try await render(APRSSymbolReferenceView(), "symbols", width: 620, height: 690)
    try await render(APRSOfflineMapsView(store: maps, initialRegion: nil, showArea: { _ in }),
                     "offline", width: 600, height: 700)
    try await render(RadioDiagnosticsView(targets: [.init(id: "sim", title: "SDRplay · Simulated",
        capture: { RadioDiagnosticSnapshot(connection: .sdrplay) })]), "diagnostics", width: 650, height: 660)
    try await render(DiagnosticReportPreview(text: "Simulated receiver checks"), "report", width: 640, height: 540)
    guard library.contacts.count == 1, library.quickMessages.contains(where: { $0.text == "Test reception" }),
          attempts.records.isEmpty else { throw Failure("Opening editors or reviews changed saved APRS content") }
}
