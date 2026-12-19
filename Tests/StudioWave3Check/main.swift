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
    Fixtures.mapWindows = ["digital", "wspr", "aviation", "cockpit", "balloon"]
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
    try await checkWeather(session, root: root, prefs: prefs, rsp: rsp)
    try await checkDigital(session, root: root, prefs: prefs)
    try await checkImagery(session, root: root, prefs: prefs, desk: desk)
    try await checkConfiguration(session, root: root, prefs: prefs)
    try await checkSatellite(session, root: root, prefs: prefs)
    try Fixtures.checkFrame()
    print("PASS  Desk at 94.9 MHz, no tune, audio or receiver commands through Wave 3")

    // Let the actual service loop acquire a second simulated receiver.
    // Layout and appearance changes must not release it. Closing NOAA must.
    let channel = WeatherChannel.all[0]
    guard session.startNOAAWeather(channel, receiverID: spare.id, antenna: .a, onAudio: { _, _ in }) else {
        throw RadioError.message("Could not start the simulated second receiver")
    }
    defer { session.stopNOAAWeather(channelID: channel.id) }
    for _ in 0..<40 where !scanner.running || scanner.mode != .weather {
        try await Task.sleep(for: .milliseconds(50))
    }
    let first = scanner.frame
    let state = (scanner.starts, scanner.stops, scanner.epoch)
    Fixtures.checkFrame = {
        try checkDesk()
        guard scanner.running, scanner.frequency == channel.frequency, scanner.mode == .weather,
              (scanner.starts, scanner.stops, scanner.epoch) == state,
              session.noaaWeatherChannelID == channel.id,
              session.assignedReceiver(for: .noaaWeather(channel.id))?.id == spare.id else {
            throw RadioError.message("NOAA reception stopped or moved between receivers")
        }
    }
    try await render(WeatherRadioView(session: session, channel: .constant(channel),
                                      recordingsFolder: { _ in root.appendingPathComponent("WX1") }),
                     "noaa-live", width: 790, height: 610, compare: true, rootWindow: true)
    for _ in 0..<40 where scanner.running { try await Task.sleep(for: .milliseconds(50)) }
    try checkDesk()
    guard !scanner.running, scanner.frame > first, session.noaaWeatherChannelID == nil else {
        throw RadioError.message("NOAA did not continue through layout changes and stop on close")
    }
    print("PASS  Weather kept receiving on the second SDR until close. Desk stayed on FM.")
}

@_cdecl("studio_wave3_check_main")
func studioWave3CheckMain() -> Int32 {
    runToolChecks(identifier: "com.skywave.check.studio-wave3", exercise: exercise)
}
