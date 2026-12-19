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
    let serial = APRSSerialInput(discover: { [fixturePort] }, connect: { _,_,_ in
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
    Fixtures.mapWindows = ["kenwood-usb-map", "kenwood-bluetooth-map", "internet-map"]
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
    let section = ProcessInfo.processInfo.environment["SKYWAVE_RADIO_CHECK"]
    if section == nil || section == "setup" { try await checkSetup(session, root) }
    if section == nil || section == "kenwood" { try await checkKenwood(session, root) }
    if section == nil || section == "radtel" { try await checkRadtel(session, root) }
    if section == nil || section == "internet" { try await checkInternet(session, root) }
    if section == nil || section == "channels" { try await checkChannels(session, root) }
    try Fixtures.checkFrame()
    print("PASS  Receiver Desk remained on 94.9 MHz without tuning, audio, serial or radio commands")
}

@_cdecl("studio_wave4_check_main")
func studioWave4CheckMain() -> Int32 {
    runToolChecks(identifier: "com.skywave.check.studio-wave4", exercise: exercise)
}
