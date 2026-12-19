import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private func exercise(_ root: URL) async throws {
    let prefs = Fixtures.prefs
    defer { prefs.removePersistentDomain(forName: Fixtures.suite); Fixtures.checkFrame = {} }
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro · Simulated",
                          family: .sdrplay, identity: "tools-rsp")
    let spare = RadioDevice(id: 1, name: "RTL-SDR · Simulated", identity: "tools-rtl")
    let devices = [rsp, spare]
    let desk = ToolRadio(devices), scanner = ToolRadio(devices)
    let clips = root.appendingPathComponent("clips")
    let serial = APRSSerialInput(discover: { [] }, connect: { _,_,_ in
        throw RadioError.message("Unexpected serial request")
    })
    let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
        transmissionFolder: clips, backgroundRadio: scanner,
        kenwoodRemoteAPRS: KenwoodRemoteAPRS(serial: serial,
            inbox: APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "tools.usb"), preferences: prefs))
    session.updateReceiverSelection(devices)
    session.selectReceiver(rsp.id)
    session.listen(94_900_000, mode: .broadcastFM)
    let baseline = (desk.starts, desk.stops, desk.epoch, desk.commands)
    Fixtures.discoveryCount = { desk.discoveries }
    let checkDesk = {
        guard desk.running, desk.frequency == 94_900_000, session.selectedDevice == rsp.id,
              (desk.starts, desk.stops, desk.epoch, desk.commands) == baseline,
              !serial.isRunning else {
            throw RadioError.message("Layout switch issued a receiver command or disturbed radio ownership")
        }
    }
    Fixtures.checkFrame = {
        try checkDesk()
        guard !scanner.running, scanner.starts == 0 else {
            throw RadioError.message("A preview unexpectedly started reception")
        }
    }
    let section = ProcessInfo.processInfo.environment["SKYWAVE_UTILITY_CHECK"]
    if let section, !["setup", "guides", "wireless", "media"].contains(section) {
        throw RadioError.message("Unknown utility test group")
    }
    if section == nil || section == "setup" { try await checkSettingsAndHelp() }
    if section == nil || section == "guides" { try await checkGuides(session, root) }
    if section == nil || section == "wireless" { try await checkWireless(session, root) }
    if section == nil || section == "media" { try await checkMedia(session, root) }
    try Fixtures.checkFrame()
    print("PASS  Receiver Desk remained on 94.9 MHz without tuning, audio, serial or radio commands")
}

@_cdecl("studio_wave5_check_main")
func studioWave5CheckMain() -> Int32 {
    runToolChecks(identifier: "com.skywave.check.studio-wave5", exercise: exercise)
}
