import SwiftUI
@testable import SkywaveSDR

// Read-only variant of FerriteHardwareCheck's layout transport. Every request
// stays in memory. Refuse writes, tuning, key events and unrecognized commands.
@MainActor private final class ReadOnlyFerrite: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    private(set) var opens = 0
    func connect() { opens += 1; onEvent?(.opened) }
    func disconnect(completion: @escaping () -> Void) { completion() }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var decoder = FerriteStreamDecoder()
        let frame = decoder.append(bytes)[0]
        precondition(frame.type != 22 || frame.payload.count == 1, "A layout test cannot tune a radio")
        let hex = "01020061a41f01000000000000000000" +
            "010000000038f8dd00000000804c4f43414c0000000000000000000000" +
            "00ffffffff6cb0a4020001008042000000000000000000000000000000" +
            "50ffffffff5852dc000000008041505253000000000000000000000000"
        let state: [UInt8] = stride(from: 0, to: hex.count, by: 2).map { n in
            let i = hex.index(hex.startIndex, offsetBy: n)
            return UInt8(hex[i..<hex.index(i, offsetBy: 2)], radix: 16)!
        }
        let version: [UInt8] = [6] + Array("v0.9.8".utf8)
        let payload: [UInt8]
        switch frame.type {
        case 1: payload = [0, 1, 240, 1] + version + [1, 6, 1, 1, 0, 0, 0, 0]
        case 2: payload = [0] + version + [0, 0, 0, 0, 0, 0, 0, 0, 0, 1] + Array(1...12) + [1, 1]
        case 52: payload = [0] + state
        case 22: payload = [0, 0, 0, 0, 0, 56, 248, 221, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case 16:
            precondition(frame.payload == [5,0,0,0,0,200], "Only a dedicated APRS read is allowed in a layout check")
            var record = [UInt8](repeating: 0, count: 129)
            record[0] = 206; record[1] = 112; record[4] = 2; record[7] = 7; record[27] = 30; record[28] = 1
            payload = [0,129,0] + record
        case 49:
            let value: String
            switch String(decoding: frame.payload, as: UTF8.self) {
            case "get 0 5 3": value = "0 5 3 APRS mode: Off"
            case "get 0 5 8": value = "0 5 8 KISS port: Bluetooth"
            case "get 0 9 2 3": value = "0 9 2 3 Cable port: Link"
            case "get 0 5 4": value = "0 5 4 APRS frequency: 144.390"
            default: preconditionFailure("A layout check must never change routing/settings")
            }
            payload = [0,0] + Array((value + "\n").utf8)
        default: preconditionFailure("Unexpected layout request")
        }
        completion(true)
        onEvent?(.bytes(try! FerriteWire.encode(.init(type: frame.type | 128, sequence: frame.sequence, payload: payload))))
    }
}

@MainActor private func waitForRead(_ busy: () -> Bool) async throws {
    for _ in 0..<150 {
        if !busy() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    throw RadioError.message("Timed out reading simulated Radtel state")
}

@MainActor func checkRadtel(_ session: RadioSession, _ root: URL) async throws {
    let prefs = Fixtures.prefs
    let hub = FerriteRadioHub(defaults: prefs)
    let manager = RadtelAPRSManager(hub: hub, preferences: prefs)
    let wire = ReadOnlyFerrite()
    let usb = RadioEndpoint(id: "usb:studio-simulation", kind: .usbSerial, label: "Demo cable")
    hub.makeUSB = { _ in wire }
    hub.updateCandidates([usb], kind: .usbSerial)
    hub.connect(usb)
    defer { hub.stopAll() }
    guard let link = hub.sessions[usb.id], link.phase == .live,
          let radio = hub.radio(for: usb.id), let receiver = manager.receiver(for: radio.id) else {
        throw RadioError.message("Simulated Radtel Link did not initialize")
    }
    let bluetooth = RadioEndpoint(id: "ble:studio-simulation", kind: .bluetoothLE, label: "Demo handheld")
    let previous = RadioEndpoint(id: "usb:previous-port", kind: .usbSerial, label: usb.label)
    _ = try hub.registry.identify(endpoint: previous, driver: .ferrite, identity: radio.hardwareIdentity,
        name: radio.name, firmware: radio.firmware, evidence: .reportedHardware)
    _ = try hub.registry.identify(endpoint: bluetooth, driver: .ferrite, identity: radio.hardwareIdentity,
        name: radio.name, firmware: radio.firmware, evidence: .reportedHardware)
    hub.updateCandidates([bluetooth], kind: .bluetoothLE)
    hub.prefer(bluetooth, radioID: radio.id)
    let connections = hub.connectionChoices(receiver.packetEndpoints)
    guard connections.filter({ !$0.savedOnly }).map(\.id) == [usb.id, bluetooth.id],
          connections.filter(\.savedOnly).map(\.id) == [previous.id],
          Set(connections.map(\.title)).count == 3 else {
        throw RadioError.message("The simulated handheld needs one USB Link, one Bluetooth option and one hidden cable")
    }
    prefs.set(radio.id.uuidString, forKey: "radtelAPRSRadioID")
    let maps = APRSOfflineMapStore(directory: root.appendingPathComponent("radtel-maps"), preferences: prefs)
    let library = APRSMessageLibrary(preferences: prefs)
    let draft = APRSBeaconDraft(callsign: "N0TEST", path: "WIDE1-1", latitude: "33.76",
                                longitude: "-84.39", symbol: "-", comment: "Layout sample")
    receiver.beaconDraft = draft
    receiver.tools.beginSession()
    for text in ["N0CAR>APRS:!3346.50N/08423.00W>Mobile", "N0BASE>APRS:!3345.80N/08420.70W-Base",
                 "N0WALK>APRS:!3344.90N/08422.20W[Portable"] {
        guard let packet = APRSPacket(tnc2: text) else { throw RadioError.message("Invalid packet fixture") }
        receiver.tools.receive(packet.received(on: .init(kind: .radtelBluetooth, radioID: radio.id)))
    }
    receiver.tools.endSession()
    let originalFrame = Fixtures.checkFrame
    defer { Fixtures.checkFrame = originalFrame }
    Fixtures.checkFrame = {
        try originalFrame()
        guard link.phase == .live, hub.sessions[usb.id] === link, wire.opens == 1,
              receiver.radio?.preferredEndpointID == bluetooth.id, hub.connectionChoices(receiver.packetEndpoints) == connections,
              !receiver.active, !receiver.beaconTransmitEnabled, !receiver.messageTransmitEnabled,
              receiver.beaconDraft == draft, receiver.tools.history.recent.count == 3 else {
            throw RadioError.message("Layout switch disturbed the simulated Link, APRS access, draft or packets")
        }
    }

    try await render(FerriteRadioPanel(hub: hub, refreshUSB: {}, openAPRS: { _ in }).padding(),
                     "radtel-links", width: 740, height: 940, compare: true)
    try await render(FerriteTuningView(session: link), "radtel-tuning", width: 460, height: 620, compare: true)
    try await render(FerriteSquelchView(session: link, slot: 1), "radtel-squelch", width: 460, height: 610, compare: true)
    link.tuning.prepare(try FerriteTuneInput(slot: 0, mhz: "145.520", mode: .nfm))
    try await waitForRead { link.tuning.busy }
    guard let tune = link.tuning.review else { throw RadioError.message(link.tuning.result ?? "No tuning review") }
    try await render(RadtelTuneReviewView(session: link, tuning: link.tuning, reviewSheet: .constant(true)),
                     "radtel-tune-review", width: 460, height: 400, compare: true)
    guard link.tuning.review?.id == tune.id else { throw RadioError.message("Lost tuning review") }
    link.tuning.cancelReview()
    link.aprsSetup.read()
    try await waitForRead { link.aprsSetup.busy }
    guard link.aprsSetup.snapshot != nil else { throw RadioError.message(link.aprsSetup.result ?? "No settings") }
    try await render(FerriteAPRSSetupView(hub: hub, radioID: radio.id, packets: manager),
                     "radtel-setup", width: 700, height: 830, compare: true)
    link.aprsSetup.prepare(.settings(try FerriteAPRSInput(mhz: "144.800", power: 1)))
    try await waitForRead { link.aprsSetup.busy }
    guard let review = link.aprsSetup.review else { throw RadioError.message(link.aprsSetup.result ?? "No APRS review") }
    try await render(FerriteAPRSReviewView(model: link.aprsSetup, review: review),
                     "radtel-setup-review", width: 580, height: 680, compare: true)
    guard link.aprsSetup.review?.id == review.id else { throw RadioError.message("Lost APRS review") }
    link.aprsSetup.cancelReview()

    Fixtures.mapWindows.insert("radtel-map")
    defer { Fixtures.mapWindows.remove("radtel-map") }
    var refreshes = 0
    let map = RadtelAPRSMapView(session: session, hub: hub, packets: manager, refresh: { refreshes += 1 })
        .environment(\.aprsOfflineStore, maps)
    try await render(map, "radtel-map", width: 1110, height: 1080, compare: true, rootWindow: true)
    guard refreshes == 1 else { throw RadioError.message("Radtel map repeated discovery") }
    for (panel, name) in [(APRSDirectTool.health, "radtel-health"), (.messages, "radtel-messages")] {
        try await render(APRSLocalToolsView(session: session, source: .radtel, panel: panel,
                                            library: library, radtel: receiver),
                         name, width: 810, height: 820, compare: true)
    }
    try await render(RadtelBeaconView(receiver: receiver).padding(), "radtel-beacon",
                     width: 520, height: 840, compare: true)
    let preview = RadtelBeaconReview(connection: UUID(), radioID: radio.id, endpointID: bluetooth.id,
        hardwareIdentity: radio.hardwareIdentity, draft: draft, packet: try draft.packet(),
        createdAt: .now, expiresAt: .now.addingTimeInterval(60), deadline: .now.advanced(by: .seconds(60)))
    try await render(RadtelBeaconReviewView(receiver: receiver, preview: preview), "radtel-beacon-review",
                     width: 520, height: 580, compare: true)
    try Fixtures.checkFrame()
}
