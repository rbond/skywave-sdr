import SwiftUI
@testable import SkywaveSDR

@MainActor func checkKenwood(_ session: RadioSession, _ root: URL) async throws {
    let port = SerialPacketPort(id: "wave4-usb", name: "TH-D74 · Simulated", path: "simulated-usb", isKenwood: true)
    let audio = KenwoodAudioDevice(id: "wave4-audio", name: "TH-D74 AF · Simulated", sampleRate: 48_000)
    try checkKenwoodPickerLabels(port, audio)
    let inventory = KenwoodDeskInventory(ports: [port], audioDevices: [audio])
    let radio = TestKenwoodTransport()
    let setup = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in radio },
                                  recovery: { _, _ in throw RadioError.message("Unexpected setup write") })
    guard let settings = await setup.execute(portID: port.id, baud: 9_600, apply: false) else {
        throw RadioError.message(setup.status)
    }
    let initialCommands = radio.commands
    setup.draft.squelch = 4
    let draft = setup.draft
    let noWrite: () async -> Void = { preconditionFailure("Unexpected radio configuration change") }
    try await render(KenwoodSetupView(model: setup, port: port, operationInProgress: false,
                                      read: {}, apply: noWrite, pausesReception: false),
                     "kenwood-setup", width: 560, height: 650, compare: true)
    guard setup.draft == draft else { throw RadioError.message("Lost the Kenwood setup draft") }
    var reads = 0
    try await render(KenwoodSetupView(model: setup, port: port, operationInProgress: false,
                                      read: { reads += 1 }, apply: noWrite, guidedMode: .kiss),
                     "kenwood-guided", width: 560, height: 650, compare: true)
    guard reads == 1, setup.guidedMode == .kiss, !setup.changes.isEmpty, radio.commands == initialCommands else {
        throw RadioError.message("Switching layouts repeated the guided read or changed the radio")
    }
    try await render(KenwoodDigitalControls(input: KenwoodDigitalInput(), portID: .constant(port.id),
                                             audioID: .constant(audio.id))
        .environment(\.kenwoodDeskInventory, inventory).padding(12),
        "kenwood-digital", width: 720, height: 232, compare: true)

    let store = try RadioConfigurationStore(url: root.appendingPathComponent("kenwood-preview.sqlite"))
    let saved = RadioConfiguration(name: "Home station", radioID: port.id, settings: settings)
    try store.save(saved)
    let library = RadioConfigurationModel(port: port, store: store, discover: { [port] }, connect: { _ in radio })
    library.selectedID = saved.id
    radio.powers[0] = 3
    await library.prepareRestore()
    guard let preview = library.preview, !library.changes.isEmpty else { throw RadioError.message(library.status) }
    let commands = radio.commands
    try await render(RadioConfigurationsView(model: library), "kenwood-restore", width: 830, height: 650, compare: true)
    guard library.preview?.readAt == preview.readAt, radio.commands == commands, radio.packetWrites.isEmpty,
          try store.list() == [saved] else {
        throw RadioError.message("Restore preview or simulated USB radio changed while switching layouts")
    }
    try await checkDStar(session, port, audio, inventory)
    let suite = "KenwoodWindowChecks-\(UUID())"
    let isolated = UserDefaults(suiteName: suite)!
    defer { isolated.removePersistentDomain(forName: suite) }
    try await checkBluetooth(isolated)
    try await checkConfiguration(session, root: root, prefs: isolated)
}

private func checkKenwoodPickerLabels(_ port: SerialPacketPort, _ audio: KenwoodAudioDevice) throws {
    let ports = [port, SerialPacketPort(id: "other-port", name: port.name, path: "/dev/cu.second", isKenwood: true)]
    let inputs = [audio, KenwoodAudioDevice(id: "other-input", name: audio.name, sampleRate: audio.sampleRate)]
    let data = ports.map { DStarDataEndpoint(id: $0.id, name: $0.name, path: $0.path, kind: .usb) }
    guard port.pickerName(in: [port]) == port.name, audio.pickerName(in: [audio]) == audio.name,
          data[0].pickerName(in: [data[0]]) == "\(port.name) · USB",
          ports[1].pickerName(in: ports) == "\(port.name) · cu.second",
          data[1].pickerName(in: data) == "\(port.name) · USB · cu.second",
          inputs[0].pickerName(in: inputs) != inputs[1].pickerName(in: inputs),
          audio.pickerName(in: inputs) == audio.pickerName(in: Array(inputs.reversed())) else {
        throw RadioError.message("Kenwood USB labels changed a single device or failed to distinguish live inputs")
    }
}

@MainActor private func checkDStar(_ session: RadioSession, _ port: SerialPacketPort, _ audio: KenwoodAudioDevice,
                                   _ inventory: KenwoodDeskInventory) async throws {
    let controls = DStarReceiveControls(preferences: Fixtures.prefs, discover: { [port] },
        connect: { _ in throw RadioError.message("Unexpected D-STAR control") })
    let listening = DStarListeningModel(discover: { [port] }, devices: { [audio] },
        makeInput: { preconditionFailure("Unexpected audio capture") }, permission: { false },
        monitorAudio: false, controls: controls)
    try await render(DStarListeningView(session: session, model: listening).environment(\.kenwoodDeskInventory, inventory),
                     "dstar-listening", width: 665, height: 1_040, compare: true, rootWindow: true)
    try await render(DStarListeningView(session: session, model: listening).environment(\.kenwoodDeskInventory, inventory),
                     "dstar-listening-small", width: 600, height: 500, rootWindow: true)
    let endpoint = DStarDataEndpoint(id: port.id, name: port.name, path: port.path, kind: .usb)
    let data = DStarDataModel(discover: { [endpoint] },
        connect: { _, _ in throw RadioError.message("Unexpected D-STAR data connection") })
    try await render(DStarDataView(model: data, discover: { [endpoint] }),
                     "dstar-data", width: 650, height: 1_170, compare: true, rootWindow: true)
    let review = DStarDataReview(id: UUID(), session: UUID(), endpoint: port.name, mode: .normal,
                                 bytes: Array("Skywave display sample".utf8), expires: .now.addingTimeInterval(60))
    try await render(DStarSendReview(item: review, model: data, cancel: {},
                                     send: { preconditionFailure("D-STAR review submitted data") }),
                     "dstar-review", width: 560, height: 460, compare: true)
    guard !data.active, data.writtenBytes == 0, !data.sendingEnabled, !listening.active, !controls.busy else {
        throw RadioError.message("D-STAR presentation started a radio service")
    }
}

@MainActor private func checkBluetooth(_ prefs: UserDefaults) async throws {
    let radio = PacketRadio()
    radio.usesAdapterStatus = false
    let link = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false,
                                 setupSettle: .zero, setupTimeout: .milliseconds(250))
    link.callsign = "N0CALL-1"
    let owner = KenwoodUseMonitor(preferences: prefs)
    let bluetooth = MacKenwoodBluetoothAPRS(link: link, preferences: prefs, ownership: owner, observesSleep: false)
    bluetooth.connect(.init(id: radio.id, name: "TH-D74 · Simulated"), allowTransmit: false)
    defer { if bluetooth.active { bluetooth.stop() } }
    let setup = link.packetSetup
    await setup.read()
    guard link.radioConnected, link.packetSettings != nil else { throw RadioError.message(setup.status) }
    let incoming = try APRSOutboundPacket.beacon(from: "N0RX-7", path: "", latitude: 33.75, longitude: -84.38,
                                                 symbol: "[", comment: "Simulated station")
    radio.onEvent?(.bytes(KISSFrame.data(incoming.ax25)))
    let preset = PacketRadioPreset(name: "Local APRS", band: 0, frequency: 144_390_000, bitsPerSecond: 1_200)
    setup.save(preset)
    let before = radio.commands
    try await render(MacKenwoodBluetoothConnectionControls(service: bluetooth, isLocalMap: true).padding(),
                     "kenwood-bluetooth", width: 410, height: 308, compare: true)
    try await render(BBLinkPacketSetupView(session: link), "kenwood-packet-setup", width: 620, height: 680, compare: true)
    let library = APRSMessageLibrary(preferences: prefs)
    for panel in APRSDirectTool.allCases {
        try await render(APRSDirectToolsView(link: link, panel: panel, library: library),
                         "kenwood-tools-" + panel.rawValue.lowercased(), width: 690, height: 810, compare: true)
    }
    Fixtures.prefs.set("33.75", forKey: "KenwoodBluetoothBeaconLatitude")
    Fixtures.prefs.set("-84.38", forKey: "KenwoodBluetoothBeaconLongitude")
    try await render(MacKenwoodBluetoothBeaconView(link: link).padding(12),
                     "kenwood-beacon", width: 365, height: 875, compare: true)
    let packet = try APRSOutboundPacket.beacon(from: link.callsign, path: "", latitude: 33.75, longitude: -84.38,
                                               symbol: "[", comment: "Display sample")
    try await render(MacAPRSBeaconReviewView(radioLabel: "Kenwood · Bluetooth KISS", radioDetail: "Simulated review",
        packet: packet, expiresAt: .now.addingTimeInterval(60), route: link.transmitRoute,
        canTransmit: { false }, transmit: { _ in preconditionFailure("Beacon review sent data") }, cancel: {}),
        "kenwood-beacon-review", width: 520, height: 560, compare: true)
    guard before == radio.commands, !link.transmitEnabled, link.radioConnected, link.history.stations.count == 1 else {
        throw RadioError.message("Bluetooth history, connection or radio state changed with the layout")
    }
    await setup.review(preset)
    guard let preview = setup.preview else { throw RadioError.message(setup.status) }
    let commands = radio.commands
    try await render(BBLinkPacketSetupReview(session: link, model: setup, preview: preview),
                     "kenwood-packet-review", width: 580, height: 460, compare: true)
    guard preview.id == setup.preview?.id, radio.commands == commands, radio.dataPackets == 0, !link.transmitEnabled else {
        throw RadioError.message("Review changed, applied or transmitted during layout switch")
    }
    setup.cancelPreview()
    bluetooth.stop()
    owner.requireDataModeAcknowledgement()
    try await render(KenwoodControlRecoverySheet(ownership: owner, bluetooth: true,
        showing: .constant(true), restored: .constant(false)), "kenwood-bluetooth-recovery",
        width: 590, height: 430, compare: true)
    guard owner.dataModeNeedsAcknowledgement else { throw RadioError.message("Cleared the recovery reminder") }
}
