import AppKit
import SwiftUI
@testable import SkywaveSDR

private final class LocalSDR: ScanRadio, @unchecked Sendable {
    let family: ReceiverFamily
    var frequency: UInt32 = 94_900_000, mode = ReceiverMode.broadcastFM
    var running = false, epoch = 0, frame = 0, starts = 0
    var tap: (@Sendable ([Float], Date) -> Void)?
    init(_ family: ReceiverFamily) { self.family = family }
    var devices: [RadioDevice] { [.init(id: 0, name: family == .rtlSDR ? "RTL-SDR QA" : "RSP2pro QA", family: family)] }
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { starts += 1; running = true; self.frequency = frequency }
    func stop() { running = false }
    func tune(_ frequency: UInt32) { self.frequency = frequency }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) { self.frequency = frequency; if let mode { self.mode = mode } }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); epoch += 1; return epoch }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func setMode(_ mode: ReceiverMode) { self.mode = mode }
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) { tap = receive }
    func clearAudioTap() { tap = nil }
    func snapshot() -> RadioSnapshot {
        frame += 1
        return RadioSnapshot(devices: devices, status: "QA", running: running,
            spectrum: Array(repeating: -35, count: 256), frame: frame,
            tunedFrequency: frequency, tuneEpoch: epoch, mode: mode)
    }
}

/// The real decoder consumes simulated Bell 202 audio, including CRC and bit stuffing.
private func packetAudio(_ packet: APRSOutboundPacket) -> [Float] {
    var bytes = packet.ax25
    var crc: UInt16 = 0xffff
    for byte in bytes {
        crc ^= UInt16(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0x8408) }
    }
    crc ^= 0xffff; bytes += [UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)]
    let flag = [false, true, true, true, true, true, true, false]
    var bits = Array(repeating: flag, count: 12).flatMap { $0 }, ones = 0
    for byte in bytes { for bit in 0..<8 {
        let one = byte & (1 << bit) != 0; bits.append(one); ones = one ? ones + 1 : 0
        if ones == 5 { bits.append(false); ones = 0 }
    } }
    bits += flag + flag
    var phase = 0.0, mark = false
    return bits.flatMap { bit -> [Float] in
        if !bit { mark.toggle() }
        let step = 2 * Double.pi * (mark ? 1200 : 2200) / 48_000
        return (0..<40).flatMap { _ -> [Float] in phase += step; let x = Float(sin(phase)) * 0.5; return [x, x] }
    }
}

@_cdecl("aprs_local_tools_check_main") func aprsLocalToolsCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = try await checkKenwoodHistory(sdr: LocalSDR(.rtlSDR))
                func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
                func wait(_ condition: () -> Bool) async throws {
                    for _ in 0..<800 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
                    preconditionFailure("Local APRS check timed out")
                }
                let suite = "LocalAPRSQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
                defer { prefs.removePersistentDomain(forName: suite) }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let maps = APRSOfflineMapStore(directory: folder.appendingPathComponent("maps"), preferences: prefs)
                let library = APRSMessageLibrary(preferences: prefs)
                try library.saveContact(name: "Trail team", callsign: "N0PEER", favorite: true)
                try library.saveQuickMessage(title: "Local tools", text: "Local tools QA")
                prefs.set("N0USER", forKey: "aprsStationCallsign")
                prefs.set("", forKey: "aprsTransmitPath")
                var now = Date.now, notices: [APRSMessageOrigin] = []
                @MainActor func store(_ origin: APRSMessageOrigin) -> APRSLocalToolsStore {
                    .init(origin: origin, inbox: APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "qa.messages.\(origin.rawValue)"),
                        preferences: prefs, observesLifecycle: false, now: { now }, notify: { _, origin in notices.append(origin) }, requestNotifications: { true })
                }
                let usb = store(.usb), sdr = store(.sdr)
                let first = APRSPacket(tnc2: "N0CAR>APRS:!3939.38N/10459.00W>First", time: now)!
                usb.receive(first)
                check(usb.packetCount == 0, "Stopped/saved displays cannot inject live packet evidence")
                usb.beginSession(); usb.receive(first); usb.toggleFavorite(first.station)
                now.addTimeInterval(10)
                let second = APRSPacket(tnc2: "N0CAR>APRS:!3940.38N/10459.00W>Moved", time: now)!
                usb.receive(second); usb.flushHistory()
                check(usb.stations(filter: .moving, at: now).count == 1 && usb.stations(filter: .favorites, search: "n0c", at: now).count == 1,
                    "USB uses shared moving/favorite/search filters")
                check(usb.history.stationCSV.contains("N0CAR") && usb.history.tnc2Export.contains("Moved"), "Exports contain actual retained station and packet data")
                let reopened = store(.usb)
                check(reopened.packetCount == 2 && reopened.history.stations[first.station]?.trail.count == 2 && reopened.favorites.contains(first.station),
                    "USB stations, counts, favorites and trails survive recreation")
                check(!reopened.isReceiving && reopened.sessionPacketCount == 0 && reopened.packetsPerMinute(at: now) == 0,
                    "Restored history cannot masquerade as a live connection")
                sdr.beginSession(); sdr.receive(first); sdr.flushHistory()
                check(sdr.packetCount == 1 && usb.packetCount == 2, "SDR and USB archives are separate")
                await usb.setMessageNotifications(true); await sdr.setMessageNotifications(true)
                let message = try APRSOutboundPacket.message(from: "N0PEER", to: "N0USER", path: "", text: "Local tools QA", identifier: "QA1")
                let incoming = APRSPacket(ax25: message.ax25, time: now)!
                for model in [usb, sdr] {
                    model.inbox.receive(incoming, localCallsign: "N0USER", path: "", acknowledge: false, send: nil)
                    model.inbox.receive(incoming, localCallsign: "N0USER", path: "", acknowledge: false, send: nil)
                }
                check(notices == [.usb, .sdr], "Only new messages notify, with the correct input origin")
                check(usb.inbox.records.count == 1 && sdr.inbox.records.count == 1, "Input inboxes do not duplicate/cross-feed one another")
                usb.clearSavedHistory()
                check(usb.favorites.contains(first.station) && usb.inbox.records.count == 1 && usb.sessionPacketCount == 2,
                    "Clearing saved history preserves favorites, messages and live health")
                let corrupt = Data("broken archive".utf8)
                usb.endSession(); sdr.endSession(); reopened.endSession()
                prefs.set(corrupt, forKey: "localAPRS.usb.history")
                let damaged = store(.usb); damaged.beginSession(); damaged.receive(first); damaged.flushHistory()
                check(damaged.storageError != nil && prefs.data(forKey: "localAPRS.usb.history") == corrupt, "Unreadable archives are preserved until explicit Clear")
                damaged.clearSavedHistory(); damaged.endSession()
                check(damaged.storageError == nil && prefs.data(forKey: "localAPRS.usb.history") != corrupt, "Explicit clear permits recovery of a damaged archive")
                APRSMessageRoute.shared.open("N0PEER", origin: .sdr)
                check(APRSMessageRoute.shared.origin == .sdr && APRSMessageRoute.shared.source == "N0PEER", "Notification navigation preserves source type")
                APRSMessageRoute.shared.clear()
                prefs.set(false, forKey: "localAPRS.usb.messageNotifications")
                prefs.set(false, forKey: "localAPRS.sdr.messageNotifications")

                var watchAlerts: [APRSWatchAlert] = []
                let watchlist = APRSWatchlist(preferences: prefs, now: { now }, notify: { watchAlerts.append($0) }, requestPermission: { true })
                try watchlist.add("N0PEER")
                await watchlist.setEnabled(true)
                let radio = TestKenwoodTransport(); radio.mode = 2; radio.allowPacketWrites = true
                let port = SerialPacketPort(id: "qa-local-usb", name: "TH-D74 QA", path: "/dev/qa", isKenwood: true)
                let serial = APRSSerialInput(discover: { [port] }, connect: { _, _, _ in radio },
                    verify: { _, _ in TestKenwoodTransport.packetSettings(mode: .kiss) }, maximumReconnects: 0)
                serial.refreshPorts()
                let bridge = KenwoodRemoteAPRS(serial: serial, inbox: APRSMessageInbox(historyURL: nil,
                    preferences: prefs, preferenceKey: "localCheckUSB"), preferences: prefs, watchlist: watchlist)
                bridge.start(portID: port.id, source: .kiss, baud: 9600, allowTransmit: true, acknowledge: true)
                try await wait { serial.isConnected }
                let beacon = try APRSOutboundPacket.beacon(from: "N0PEER", path: "", latitude: 39.7, longitude: -105, symbol: "[", comment: "USB QA")
                radio.enqueuePacket(KISSFrame.data(beacon.ax25))
                try await wait { bridge.tools.sessionPacketCount == 1 }
                check(watchAlerts.count == 1 && watchAlerts.first?.origin == .usb, "Live USB receive boundary emits a source-aware watchlist alert")
                check(serial.receivedByteCount > 0 && serial.lastBytesAt != nil, "USB health records actual incoming bytes")
                let relay = bridge.snapshot()
                let setup = serial.packetSetupSummary(callsign: relay.callsign, path: relay.path)
                check(setup.frequencyHz == 144_390_000 && setup.modem == "1200 bps"
                      && setup.readAt == serial.packetConnection?.verifiedAt && setup.frequencyHz == relay.packetSetupSummary.frequencyHz,
                      "USB and Through Mac summaries reuse the same verified connection settings without another read")
                check(relay.connectionHealth?.phase == .connected && relay.connectionHealth?.packetCount == 1
                      && relay.connectionHealth?.peerReceipt == nil,
                      "USB phone relay separates local connectivity and reception from untested peer delivery")
                check(relay.valid && relay.origin == "usb" && relay.packetsPerMinute == 1 && relay.stations.first?.trail?.count == 1,
                    "USB relay carries bounded optional trails/rate with the existing protocol")
                check(relay.stations.first?.reception?.outer.source == "N0PEER" && relay.packets.first?.reception?.outer.path.isEmpty == true,
                    "USB phone relay includes header facts for reception inspection")
                check(radio.packetWrites.isEmpty, "Browsing and receiving a beacon do not transmit on USB")

                @MainActor func render<V: View>(_ view: V, _ name: String, width: CGFloat = 760, height: CGFloat = 760) async throws {
                    let host = NSHostingView(rootView: view.defaultAppStorage(prefs).environment(\.aprsOfflineStore, maps))
                    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0; window.orderFront(nil)
                    try await Task.sleep(for: .milliseconds(350))
                    window.setContentSize(.init(width: width, height: height)); host.layoutSubtreeIfNeeded()
                    check(host.bounds.width == width && host.bounds.height == height, "\(name) preserves its window size")
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/aprs-local-tools-check/\(name).png"))
                    window.contentView = nil; window.close()
                }
                try await render(APRSWatchlistView(watchlist: watchlist, library: library), "watchlist-enabled", width: 650, height: 760)
                check(watchAlerts.count == 1 && radio.packetWrites.isEmpty, "Viewing watchlist never replays history, sends data or changes settings")
                let emptyPrefs = UserDefaults(suiteName: suite + ".empty-watch")!
                defer { emptyPrefs.removePersistentDomain(forName: suite + ".empty-watch") }
                let emptyWatch = APRSWatchlist(preferences: emptyPrefs, requestPermission: { preconditionFailure("Rendering requested notification permission") })
                try await render(APRSWatchlistView(watchlist: emptyWatch, library: library), "watchlist-off", width: 580, height: 680)
                let brokenData = Data("broken".utf8)
                emptyPrefs.set(brokenData, forKey: APRSWatchlist.storageKey)
                let brokenWatch = APRSWatchlist(preferences: emptyPrefs)
                try await render(APRSWatchlistView(watchlist: brokenWatch, library: library), "watchlist-unreadable", width: 650, height: 760)
                check(emptyPrefs.data(forKey: APRSWatchlist.storageKey) == brokenData, "Rendering corrupt watchlist leaves data untouched")
                for family in [ReceiverFamily.rtlSDR, .sdrplay] {
                    let initialWatchAlerts = watchAlerts.count
                    let rf = LocalSDR(family)
                    let session = RadioSession(radio: rf, preferences: prefs,
                        pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
                        transmissionFolder: folder.appendingPathComponent("clips"), kenwoodRemoteAPRS: bridge)
                    check(session.sdrAPRSTools.watchlist === bridge.tools.watchlist && session.kenwoodBluetoothAPRS.link.watchlist === watchlist,
                        "App-owned Bluetooth, USB and SDR share one device watchlist")
                    let previous = session.sdrAPRSTools.packetCount
                    check(session.startLocalSDRAPRS(receiverID: 0, antenna: .a), "Start native SDR APRS without reserving Kenwood")
                    try await wait { rf.tap != nil }
                    let tap = rf.tap!
                    for packet in [beacon, message] {
                        let audio = packetAudio(packet)
                        for offset in stride(from: 0, to: audio.count, by: 1018) {
                            tap(Array(audio[offset..<min(audio.count, offset + 1018)]), .now)
                        }
                    }
                    try await wait { session.sdrAPRSTools.sessionPacketCount == 2 }
                    check(watchAlerts.count == initialWatchAlerts, "SDR copies heard alongside USB do not duplicate watchlist alerts")
                    check(session.sdrAPRSTools.packetCount == previous + 2 && session.sdrAPRSTools.inbox.records.contains { $0.text == "Local tools QA" },
                        "RTL-SDR/SDRplay audio reaches real APRS decoding, history and the receive-only inbox")
                    let received = session.sdrAPRSTools.history.recent[0]
                    let inspection = APRSReceptionRecord(packet: received, recent: session.sdrAPRSTools.history.recent)
                    check(inspection.title == "Likely direct", "SDR-decoded headers use the same conservative reception analysis")
                    try await render(APRSReceptionInspectorView(record: inspection), "reception-\(family)", width: 680, height: 720)
                    check(serial.isConnected && radio.packetWrites.isEmpty, "SDR messages never ACK through an independently transmit-enabled USB radio")
                    let starts = rf.starts
                    for panel in APRSDirectTool.allCases {
                        try await render(APRSLocalToolsView(session: session, source: .sdr, panel: panel, library: library), "\(family)-\(panel.rawValue)")
                        try await render(APRSLocalToolsView(session: session, source: .sdr, panel: panel, library: library, window: .local)
                            .studioMapWindow(true), "\(family)-studio-\(panel.rawValue)", width: 660, height: 640)
                    }
                    check(rf.starts == starts && serial.isConnected && radio.packetWrites.isEmpty, "Tools do not start another receiver, interrupt USB or submit RF")
                    for panel in APRSDirectTool.allCases {
                        try await render(APRSLocalToolsView(session: session, source: .kiss, panel: panel, library: library), "usb-\(panel.rawValue)")
                    }
                    check(rf.starts == starts && serial.isConnected && radio.packetWrites.isEmpty,
                          "Classic and Studio tools preserve independent USB and SDR streams")
                    prefs.set(APRSInputSource.sdr.rawValue, forKey: "aprsInputSource")
                    let telemetryPacket = APRSOutboundPacket(source: try APRSAddress("N0SENS-7"), path: [], body: "T#123,120,060,000,000,000,11110000")
                    let bulletinPacket = APRSOutboundPacket(source: try APRSAddress("N0BULL"), path: [], body: ":BLN1     :Decoder bulletin QA")
                    for packet in [telemetryPacket, bulletinPacket] {
                        let audio = packetAudio(packet)
                        for offset in stride(from: 0, to: audio.count, by: 1018) { tap(Array(audio[offset..<min(audio.count, offset + 1018)]), .now) }
                    }
                    try await wait { session.sdrAPRSTools.sessionPacketCount == 4 }
                    let data = APRSDataSnapshot(packets: session.sdrAPRSTools.history.recent)
                    check(data.telemetry.contains { $0.id == "N0SENS-7" } && data.bulletins.contains { $0.text == "Decoder bulletin QA" } && radio.packetWrites.isEmpty,
                        "Actual SDR AFSK telemetry and bulletins reach the dedicated views without RF")
                    try await render(APRSDataView(packets: session.sdrAPRSTools.history.recent, panel: .telemetry, context: "SDR QA"), "telemetry-\(family)")
                    try await render(APRSDataView(packets: session.sdrAPRSTools.history.recent, panel: .bulletins, context: "SDR QA"), "bulletins-\(family)")
                    try await render(APRSMapView(session: session), "map-\(family)", width: 1320, height: 940)
                    try await wait { !session.receiverActivities.contains(.aprs) }
                    let stoppedCount = session.sdrAPRSTools.packetCount
                    tap(packetAudio(beacon), .now)
                    try await Task.sleep(for: .milliseconds(20))
                    check(session.sdrAPRSTools.packetCount == stoppedCount && !session.sdrAPRSTools.isReceiving,
                        "Late SDR callbacks cannot append after stop/window close")
                    check(serial.isConnected && radio.packetWrites.isEmpty, "Closing SDR Map keeps the independent USB session")
                    now.addTimeInterval(1_800)
                    session.sdrAPRSTools.receive(APRSPacket(ax25: beacon.ax25, time: now)!)
                    check(watchAlerts.count == initialWatchAlerts, "Stopped SDR ignores late watchlist evidence even after a quiet interval")
                    session.sdrAPRSTools.beginSession()
                    session.sdrAPRSTools.receive(APRSPacket(ax25: beacon.ax25, time: now)!)
                    check(watchAlerts.count == initialWatchAlerts + 1 && watchAlerts.last?.origin == .sdr && watchAlerts.last?.returning == true, "New live SDR session can alert after genuine quiet since last arrival")
                    session.sdrAPRSTools.endSession()
                }
                bridge.tools.clearSavedHistory()
                check(bridge.snapshot().stations.isEmpty && serial.isConnected && bridge.tools.sessionPacketCount == 1,
                    "Clearing USB saved history also clears the phone's displayed stations while preserving live connection/health")
                for body in ["T#123,120,060,000,000,000,11110000", ":BLN1     :USB bulletin QA"] {
                    radio.enqueuePacket(KISSFrame.data(APRSOutboundPacket(source: try APRSAddress("N0DATA"), path: [], body: body).ax25))
                }
                try await wait { bridge.tools.sessionPacketCount == 3 }
                let usbData = APRSDataSnapshot(packets: bridge.tools.history.recent)
                let usbRelay = bridge.snapshot()
                check(usbData.telemetry.count == 1 && usbData.bulletins.count == 1 && usbRelay.packets.filter { $0.dataBody != nil }.count == 2,
                    "Live USB data feeds native views and complete optional phone relay fields")
                check(APRSDataSnapshot(packets: usbRelay.packets.compactMap(\.dataPacket)).bulletins.first?.text == "USB bulletin QA" && radio.packetWrites.isEmpty,
                    "USB Through Mac reconstructs only complete source-associated packets without ACKs or RF")
                bridge.stop(); await serial.stopAndWait()
                check(!serial.isRunning && radio.packetWrites.isEmpty, "USB cleanup flushes history without RF")
                print("PASS: \(checks) local APRS assertions; persistence, filters, export content, source isolation, notifications, USB, real AFSK decoding for RTL/SDRplay, late callbacks and layouts. No physical radio or RF.")
                finished = true
            } catch { preconditionFailure("Local APRS validation failed: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
