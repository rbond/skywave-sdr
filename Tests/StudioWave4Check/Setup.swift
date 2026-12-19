import SwiftUI
@testable import SkywaveSDR

let fixturePort = SerialPacketPort(id: "wave4-port", name: "Kenwood TH-D74 · Simulated",
                                   path: "/simulated/TH-D74", isKenwood: true)

@MainActor func checkSetup(_ session: RadioSession, _ root: URL) async throws {
    let prefs = Fixtures.prefs
    let hardware = KenwoodSetupHardware(serialDiscovery: { [fixturePort] },
        audioDiscovery: { [.init(id: "wave4-audio", name: "TH-D74 USB · Simulated", sampleRate: 48_000)] },
        bluetoothDiscovery: { [KenwoodBluetoothPeer(name: "TH-D74 · Simulated", address: "00:11:22:33:44:55")!] })
    let hub = FerriteRadioHub(defaults: prefs)
    var refreshes = 0
    for (index, source) in [ReceiverDeskSource.sdr, .kenwood, .radtel].enumerated() {
        prefs.set(source.rawValue, forKey: "ReceiverSetupSource")
        prefs.set(fixturePort.id, forKey: "ReceiverSetupKenwoodPort")
        try await render(ReceiverSetupView(session: session, kenwoodHardware: hardware, ferrite: hub,
                                           refreshFerrite: { refreshes += 1 }),
                         ["sdr-setup", "kenwood-receiver", "radtel-receiver"][index],
                         width: index == 0 ? 950 : 790, height: 985, compare: true, rootWindow: true)
        guard refreshes == index + 1, prefs.string(forKey: "ReceiverSetupSource") == source.rawValue else {
            throw RadioError.message("A layout change restarted discovery or switched the chosen radio")
        }
    }
    let inventory = session.registry.inventory
    try await render(ScrollView { RadioConnectionsSetupView(registry: session.registry, ferrite: hub, expanded: true).padding() },
                     "connections", width: 750, height: 930, compare: true)
    guard session.registry.inventory == inventory, session.registry.leases.isEmpty else {
        throw RadioError.message("Radio identities or access changed while inspecting connections")
    }
    try await render(ReceiverSupportView(radios: [.kenwood, .radtel], expanded: true).padding(),
                     "manuals", width: 720, height: 620, compare: true)
    for (index, manual) in RadioSetupRadio.kenwood.supportResources.enumerated() {
        guard manual.localURL != nil else { throw RadioError.message("Missing manual") }
        try await render(ReceiverSupportManualView(resource: manual), "manual-\(index)",
                         width: 760, height: 710, compare: true)
    }
    try await render(ReceiverDemoView().padding(), "receiver-demo", width: 670, height: 265, compare: true)
    let target = RadioDiagnosticTarget(id: "kenwood-usb", title: "Kenwood · USB · Simulated",
                                      capture: { RadioDiagnosticSnapshot(connection: .kenwoodUSB) })
    try await render(RadioDiagnosticsView(targets: [target]), "diagnostics", width: 760, height: 940, compare: true)
    try await render(DiagnosticReportPreview(text: "Kenwood USB · Simulated\nConnection check"),
                     "support-report", width: 660, height: 650, compare: true)
    try await checkPacketScreens(session)
}

@MainActor private func checkPacketScreens(_ session: RadioSession) async throws {
    let prefs = Fixtures.prefs
    let route = MacAPRSWindowKind.kenwood
    prefs.set(fixturePort.id, forKey: route.portKey)
    prefs.set(false, forKey: "aprsAllowKISSTransmit")
    for (name, input) in [("kenwood-usb-map", APRSInputSource.kiss), ("kenwood-bluetooth-map", .kenwoodBluetooth)] {
        prefs.set(input.rawValue, forKey: route.inputKey)
        prefs.set(APRSActivityPanel.packets.rawValue, forKey: route.panelKey)
        try await render(APRSMapView(session: session, window: route), name,
                         width: input == .kiss ? 1030 : 820, height: 1040, compare: true, rootWindow: true)
        guard prefs.string(forKey: route.inputKey) == input.rawValue, !session.kenwoodBluetoothAPRS.active,
              !prefs.bool(forKey: "aprsAllowKISSTransmit") else {
            throw RadioError.message("The APRS map changed the connection or permission")
        }
    }
    let service = session.kenwoodRemoteAPRS
    try await render(APRSConnectionHealthView { service.serial.connectionHealth(inbox: service.inbox) }.padding(),
                     "usb-health", width: 650, height: 820, compare: true)
    try await render(APRSSetupSummaryView { service.serial.packetSetupSummary(callsign: "N0TEST", path: "") }.padding(),
                     "usb-summary", width: 650, height: 520, compare: true)
    let beacon = try APRSOutboundPacket.beacon(from: "N0TEST", path: "WIDE1-1", latitude: 33.75,
                                              longitude: -84.39, symbol: "-", comment: "Simulated")
    try await render(APRSBeaconView(beacon: service.beacon, callsign: .constant("N0TEST"), path: .constant(""),
                                    settingsLocked: false, transmitBlocker: "Receive only", send: nil).padding(),
                     "usb-beacon", width: 550, height: 950, compare: true)
    try await render(MacAPRSBeaconReviewView(radioLabel: "Kenwood · USB KISS", radioDetail: "Preview only",
        packet: beacon, position: nil, expiresAt: .now.addingTimeInterval(90), canTransmit: { false },
        transmit: { _ in preconditionFailure("Unexpected beacon") }, cancel: {}),
                     "usb-beacon-review", width: 520, height: 630, compare: true)
}
