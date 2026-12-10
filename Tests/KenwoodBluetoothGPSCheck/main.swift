import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class GPSRadio: BBLinkTransport {
    let usesAdapterStatus = false
    var onEvent: ((BBLinkTransportEvent) -> Void)?
    let device = BBLinkDevice(id: UUID(), name: "TH-D74 QA")
    var opens = 0
    var closeCompletion: (() -> Void)?
    func scan() { onEvent?(.devices([device])); onEvent?(.scanStopped("Paired TH-D74 ready.")) }
    func connect(_ id: UUID) { precondition(id == device.id); opens += 1 }
    func setForeground(_ foreground: Bool) {}
    func disconnect(completion: @escaping () -> Void) { closeCompletion = completion }
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        preconditionFailure("GPS connection attempted a radio write")
    }
    func finishClose() { let completion = closeCompletion; closeCompletion = nil; completion?() }
    func send(_ text: String) { onEvent?(.bytes(Array(text.utf8))) }
}

private final class NoRadio: ScanRadio, @unchecked Sendable {
    func discover() {}
    func start(device: UInt32, frequency: UInt32) {}
    func stop() {}
    func tune(_ frequency: UInt32) {}
    func tune(_ frequency: UInt32, mode: ReceiverMode?) {}
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { 0 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (94_900_000, .broadcastFM, 0, false) }
    func setMode(_ mode: ReceiverMode) {}
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) {}
    func clearAudioTap() {}
    func snapshot() -> RadioSnapshot { RadioSnapshot(devices: [], status: "QA", tunedFrequency: 94_900_000, mode: .broadcastFM) }
}

private func sentence(_ body: String) -> String {
    "$" + body + String(format: "*%02X", body.utf8.reduce(UInt8(0), ^)) + "\r\n"
}

@_cdecl("kenwood_bluetooth_gps_check_main")
func kenwoodBluetoothGPSCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        var clock = Date()
        let transport = GPSRadio(), ownership = KenwoodUseMonitor()
        let gps = KenwoodBluetoothGPS(transport: transport, ownership: ownership, now: { clock })
        let receiver = GPSSignalReceiver(bluetoothGPS: gps)
        gps.refresh()
        check(gps.devices == [transport.device], "Paired radio discovery failed")
        let usb = UUID()
        check(ownership.begin(id: usb, portID: "usb", owner: .kiss), "USB setup failed")
        receiver.startKenwoodBluetooth(transport.device.id)
        check(!receiver.busy && transport.opens == 0 && gps.startBlocker != nil, "GPS interrupted USB APRS")
        ownership.end(usb)
        receiver.startKenwoodBluetooth(transport.device.id)
        check(receiver.busy && receiver.source == .kenwoodBluetooth && transport.opens == 1, "GPS did not reserve/connect")
        check(ownership.uses.first?.phase == .starting && ownership.uses.first?.detail == gps.status,
              "Opening GPS activity was not published to Receiver Desk")
        let deskActivity = KenwoodDeskActivity.current(portID: "saved-usb-port", digital: [], aprs: nil, uses: ownership.uses)
        check(deskActivity?.portID == ownership.uses.first?.portID && deskActivity?.windowID == "gps-lab" && deskActivity?.connected == false,
              "A saved USB selection hid the opening Bluetooth GPS activity")
        check(!ownership.begin(id: UUID(), portID: "other-usb", owner: .gnss), "USB interrupted Bluetooth GPS")
        check(!ownership.begin(id: UUID(), portID: "bt-aprs", owner: .bluetoothAPRS), "Bluetooth APRS interrupted GPS")
        check(ownership.startBlocker(for: "other-usb")?.contains("GNSS Lab Bluetooth") == true, "USB blocker did not identify GPS")
        transport.onEvent?(.radioOpened(name: transport.device.name, address: [1, 2, 3, 4, 5, 6]))
        check(gps.connected && receiver.status.contains("waiting"), "Connected without GPS was shown as a fix")
        check(ownership.uses.first?.phase == .connected && ownership.uses.first?.detail?.contains("waiting for GPS/NMEA") == true,
              "Connected GPS activity did not show that it was waiting for reports")
        let utc = DateFormatter(); utc.locale = Locale(identifier: "en_US_POSIX"); utc.timeZone = TimeZone(secondsFromGMT: 0)
        utc.dateFormat = "HHmmss"; let time = utc.string(from: clock)
        utc.dateFormat = "ddMMyy"; let date = utc.string(from: clock)
        let rmc = sentence("GPRMC,\(time),A,4807.038,N,01131.000,E,0,0,\(date),,,A")
        transport.send("ID TH-D74\r$GPRMC,invalid*00\r")
        transport.onEvent?(.bytes([0xC0, 0] + Array(rmc.utf8) + [0xC0]))
        gps.tick()
        check(gps.sentenceCount == 0 && receiver.fix == nil, "Control text, bad checksum or RF payload was accepted as GPS")
        let gga = sentence("GPGGA,\(time),4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,")
        let gsv = sentence("GPGSV,1,1,02,03,19,178,32,08,62,083,44")
        let gsa = sentence((["GPGSA", "A", "3", "03", "08"] + Array(repeating: "", count: 10) + ["1.4", "0.9", "1.1"]).joined(separator: ","))
        for byte in (rmc + gga + gsa + gsv).utf8 { transport.onEvent?(.bytes([byte])) }
        gps.tick()
        check(gps.sentenceCount == 4, "Fragmented GPS stream lost sentences")
        check(receiver.fix.map { abs($0.latitude - 48.1173) < 0.00001 } == true, "GPS position missing")
        check(receiver.fix?.altitude == 545.4 && receiver.satellites.count == 2, "Altitude or satellite reports missing")
        check(receiver.satellites.allSatisfy(\.used), "GSA/GSV satellite use missing")
        check(ownership.uses.first?.phase == .receiving && ownership.uses.first?.detail == gps.status,
              "Receiver Desk did not receive the live Bluetooth GPS state")
        check(ownership.uses.first?.detail?.contains("48.1173") == false && ownership.uses.first?.detail?.contains("4807.038") == false,
              "GPS activity exposed position coordinates")
        clock = clock.addingTimeInterval(9); gps.tick()
        check(receiver.fix == nil && receiver.satellites.allSatisfy { !$0.used }, "Stale fix retained")
        check(receiver.status.contains("waiting"), "Stale stream not identified")
        check(ownership.uses.first?.phase == .connected && ownership.uses.first?.detail == gps.status,
              "Receiver Desk retained a stale receiving state")
        ownership.stop(ownership.uses.first!.id)
        check(receiver.busy && gps.stopping && ownership.uses.count == 1, "Ownership released before physical close")
        check(ownership.uses.first?.phase == .stopping && ownership.uses.first?.detail == "Closing Kenwood Bluetooth GPS…",
              "Receiver Desk Stop did not publish asynchronous GPS shutdown")
        transport.onEvent?(.bytes(Array(rmc.utf8))); gps.tick()
        check(receiver.fix == nil && gps.sentenceCount == 4, "Late data accepted during close")
        transport.finishClose()
        check(!receiver.busy && !gps.active && ownership.uses.isEmpty, "GPS did not finish closing")
        receiver.startKenwoodBluetooth(transport.device.id)
        check(receiver.busy && transport.opens == 2 && gps.sentenceCount == 0, "Explicit restart retained old state")
        receiver.stop(); transport.finishClose()
        check(!receiver.busy, "Second stop failed")
        receiver.startKenwoodBluetooth(transport.device.id)
        transport.onEvent?(.closed("Connection lost.")); transport.finishClose()
        check(!receiver.busy && receiver.problem && transport.opens == 3, "Loss retried automatically or hid failure")
        receiver.startKenwoodBluetooth(transport.device.id)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        check(gps.stopping && receiver.busy, "Sleep did not close Bluetooth while retaining ownership")
        transport.finishClose()
        check(!receiver.busy && ownership.uses.isEmpty && receiver.status.contains("sleep"), "Sleep cleanup did not finish")
        let suite = "KenwoodBluetoothGPS.\(UUID())", preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(GNSSLiveSource.kenwoodBluetooth.rawValue, forKey: "gnssLiveSource")
        let session = RadioSession(radio: NoRadio(), preferences: preferences)
        let view = NSHostingView(rootView: GPSSignalLabView(session: session, receiver: receiver).defaultAppStorage(preferences).frame(width: 860, height: 700))
        view.frame = NSRect(x: 0, y: 0, width: 860, height: 700); view.layoutSubtreeIfNeeded()
        check(view.fittingSize.width <= 861 && view.fittingSize.height <= 701, "Bluetooth GPS expanded the lab window")
        check(GNSSLiveSource.kenwood.isKenwood && GNSSLiveSource.kenwoodBluetooth.isKenwood && !GNSSLiveSource.sdr.isKenwood, "Source classification failed")
        print("PASS: \(checks) Bluetooth GPS assertions: discovery, USB/APRS exclusion, no radio writes, fragmented/checksummed NMEA, sky/fix display, stale expiry, close ownership, explicit restart, link loss and lab layout")
        return 0
    }
}
