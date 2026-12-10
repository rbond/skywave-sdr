import AppKit
import SwiftUI
@testable import SkywaveSDR

/// Independent binary fixtures. Only HELLO/INFO/STATE and RADIO READ are legal;
/// no CMD, SET, SLOT write, NMEA probe, KISS exit, GPS enable or RF submission.
@MainActor private final class GPSLink: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    var opens = 0
    var closes = 0
    var uid = Array(UInt8(1)...12)
    var gpsStatus: UInt8 = 2
    var record: [UInt8] = [0,0,3,0,135,211,86,20,79,210,121,205,2,0]
    var frames: [FerriteFrame] = []
    var holdRead = false
    var held: FerriteFrame?
    var holdClose = false
    var closePending: (() -> Void)?
    func connect() { opens += 1; onEvent?(.opened) }
    func disconnect(completion: @escaping () -> Void) {
        closes += 1
        if holdClose { closePending = completion } else { completion() }
    }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var decoder = FerriteStreamDecoder()
        let frame = decoder.append(bytes).first!
        frames.append(frame); completion(true)
        if holdRead, frame.type == 16 { held = frame; return }
        respond(frame)
    }
    func respond(_ frame: FerriteFrame) {
        let version = [UInt8(6)] + Array("v0.9.8".utf8)
        let payload: [UInt8]
        switch frame.type {
        case 1: payload = [0,1,240,1] + version + [1,0,1,1,0,0,0,0] // no line commands
        case 2: payload = [0] + version + [0,0,0,0,0,0,0,0,6] + Array("N0CALL".utf8) + [1] + uid + [1,1]
        case 52:
            let hex = "01020061a41f01000000000000000000" +
                "010000000038f8dd00000000804c4f43414c0000000000000000000000" +
                "00ffffffff6cb0a4020001008042000000000000000000000000000000" +
                "50ffffffff5852dc000000008041505253000000000000000000000000"
            var state: [UInt8] = stride(from: 0, to: hex.count, by: 2).map { i in
                let start = hex.index(hex.startIndex, offsetBy: i)
                return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
            }
            state[6] = gpsStatus; state[7] = 8; payload = [0] + state
        case 16:
            precondition(frame.payload == [14,0,0,0,0,14], "Only the bounded native RADIO read is allowed")
            payload = [0,14,0] + record
        default: preconditionFailure("An unsafe or unrelated radio request escaped GNSS: \(frame.type)")
        }
        onEvent?(.bytes(try! FerriteWire.encode(.init(type: frame.type | 128, sequence: frame.sequence, payload: payload))))
    }
}

private final class NoSDR: ScanRadio, @unchecked Sendable {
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
    func snapshot() -> RadioSnapshot { .init(status: "No hardware", running: false) }
}

@MainActor private func renderView<V: View>(_ view: V, _ prefs: UserDefaults, _ name: String, _ size: NSSize) async throws {
    let host = NSHostingView(rootView: view.defaultAppStorage(prefs).preferredColorScheme(.dark))
    host.frame = .init(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0
    window.appearance = NSAppearance(named: .darkAqua); window.orderFront(nil)
    try await Task.sleep(for: .milliseconds(250))
    window.setContentSize(size); host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/radtel-gnss/\(name).png"))
    precondition(host.bounds.size == size && host.fittingSize.width <= size.width + 1, "GPS layout expanded beyond its original window bounds: \(name) bounds \(host.bounds.size), fitting \(host.fittingSize), requested \(size)")
    window.close()
    try await Task.sleep(for: .milliseconds(100))
}

@MainActor private func render(_ input: GPSSignalReceiver, _ prefs: UserDefaults, _ name: String, _ size: NSSize) async throws {
    let session = RadioSession(radio: NoSDR(), preferences: prefs)
    try await renderView(GPSSignalLabView(session: session, receiver: input), prefs, name, size)
}

@MainActor private func renderDesk(_ input: GPSSignalReceiver, _ prefs: UserDefaults, _ name: String, _ size: NSSize) async throws {
    let hub = input.radtelGPS.hub, radioID = hub.radio(for: input.radtelGPS.endpoint!.id)!.id
    let folder = URL(fileURLWithPath: ".build/radtel-gnss/desk-data")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let session = RadioSession(radio: NoSDR(), preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
                               transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: NoSDR())
    let manager = RadtelAPRSManager(hub: hub, preferences: prefs)
    let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: KenwoodDeskModel(),
        usesKenwood: false, receiverSelector: AnyView(Text("Radtel RT-950 Pro")),
        readOnlyRadioPanel: AnyView(RadtelDeskPanel(hub: hub, radioID: radioID, aprs: manager)),
        radioStatusBar: AnyView(RadtelDeskStatusBar(radioID: radioID, hub: hub, aprs: manager)),
        radtelAPRS: manager, ferrite: hub)
    try await renderView(view.frame(width: size.width, height: size.height), prefs, name, size)
}

@_cdecl("radtel_gps_check_main") func radtelGPSCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = 0
                func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
                let suite = "RadtelGPSQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
                defer { prefs.removePersistentDomain(forName: suite) }
                let hub = FerriteRadioHub(defaults: prefs), usb = GPSLink(), ble = GPSLink()
                let cable = RadioEndpoint(id: "usb:gnss-qa", kind: .usbSerial, label: "QA cable")
                let bluetooth = RadioEndpoint(id: "ble:gnss-qa", kind: .bluetoothLE, label: "QA BLE")
                hub.makeUSB = { _ in usb }; hub.makeBluetooth = { _ in ble }
                hub.updateCandidates([cable], kind: .usbSerial); hub.updateCandidates([bluetooth], kind: .bluetoothLE)
                let date = Date.now
                var timeOffset: TimeInterval = 0
                var steady = ContinuousClock.now
                let gps = RadtelGPS(hub: hub, startsTimer: false, now: { Date.now.addingTimeInterval(timeOffset) }, clockNow: { steady })
                let input = GPSSignalReceiver(radtelGPS: gps)
                check(usb.opens == 0 && ble.opens == 0 && hub.registry.leases.isEmpty, "Constructing GNSS opened a radio")
                check(gps.blocker(for: cable) != nil && gps.blocker(for: nil) != nil, "Unverified endpoint accepted")
                input.startRadtel(cable)
                check(!input.busy && input.problem && usb.frames.isEmpty, "Starting an unverified radio opened or probed it")
                hub.connect(cable); hub.connect(bluetooth)
                check(hub.radios.count == 1 && hub.radios[0].endpoints.count == 2, "USB/BLE did not identify one physical radio")
                check(hub.sessions[cable.id]?.hello?.supportsLineCommands == false, "GPS fixture unexpectedly has optional terminal capability")
                check(gps.blocker(for: cable) == nil && gps.blocker(for: bluetooth) == nil, "Verified USB/BLE Link unavailable: USB \(gps.blocker(for: cable) ?? "ready") / BLE \(gps.blocker(for: bluetooth) ?? "ready"); \(hub.sessions[cable.id]?.status ?? "missing")")
                let leases = hub.registry.leases.count
                input.startRadtel(cable)
                check(hub.gpsActivities[cable.id]?.phase == .waiting && hub.gpsActivities[cable.id]?.status.contains("Reading") == true,
                      "Waiting GPS activity was not published before the first read")
                await gps.poll()
                check(input.busy && input.source == .radtel && gps.readCount == 1, "USB GPS did not start")
                check(usb.opens == 1 && ble.opens == 1 && hub.registry.leases.count == leases, "GNSS opened a second connection or acquired control")
                check(input.fix.map { abs($0.latitude - 34.1234567) < 0.0000001 && abs($0.longitude + 84.7654321) < 0.0000001 } == true, "Signed RADIO coordinates were decoded incorrectly")
                check(gps.fix.map { abs($0.timestamp.timeIntervalSince(date.addingTimeInterval(-2))) < 1 && $0.source == .radio } == true, "GPS provenance or source age lost")
                check(gps.observation?.kind == 3 && gps.observation?.satellites == 8 && gps.status.contains("3D"), "Native 3D status or reported satellite count lost")
                check(hub.gpsActivities[cable.id]?.phase == .fix && hub.gpsActivities[cable.id]?.status == gps.status &&
                      !String(describing: hub.gpsActivities[cable.id]).contains("34.123"), "GPS activity lost current status or leaked coordinates")
                check(input.utcClock == nil && input.fix?.utc == "" && input.fix?.altitude == nil && input.fix?.hdop == nil && input.satellites.isEmpty, "Host time or unsupported GPS details fabricated")
                let snapshot = hub.diagnosticSnapshot(cable)
                let report = RadioDiagnosticReport(snapshot: snapshot, symptom: .gps, at: .now)
                check(snapshot.activity == .gps && snapshot.gpsRecords == 1 && snapshot.gpsSentences == nil, "Binary GPS diagnosed as NMEA")
                check(report.checks.first { $0.id == "gps" }?.state == .passed && !report.text().contains("34.123"), "Diagnostics lost fix evidence or leaked coordinates")
                check(report.checks.first { $0.id == "gps-details" }?.state == .unavailable, "Unsupported satellite/UTC data not explained")
                try await renderDesk(input, prefs, "receiver-desk-usb-live", NSSize(width: 1000, height: 720))
                check(gps.active && hub.sessions[cable.id]?.phase == .live && usb.opens == 1 && usb.closes == 0,
                      "Rendering or closing the USB Receiver Desk stopped GPS or changed the Link")
                for kind: UInt8 in [0,1,4] {
                    usb.record[2] = kind; await gps.poll()
                    check(input.fix == nil && gps.active && !input.problem, "Fixed/absent/phone position promoted to native GPS or stopped observation")
                    check(hub.gpsActivities[cable.id]?.phase == .waiting, "Unavailable native position retained a current activity fix")
                }
                usb.record[2] = 2; await gps.poll()
                check(input.fix != nil && gps.status.contains("2D"), "Native 2D fix rejected")
                usb.gpsStatus = 1; await gps.poll()
                check(input.fix == nil && gps.status.contains("searching"), "Searching STATE retained a fix")
                usb.gpsStatus = 0; await gps.poll()
                check(input.fix == nil && gps.status.contains("off"), "GPS off not explained")
                usb.gpsStatus = 2; usb.record[12] = 31; await gps.poll()
                check(input.fix == nil && gps.status.contains("older"), "Radio-reported stale fix accepted")
                usb.record[12] = 2; await gps.poll()
                timeOffset = 31; steady = steady.advanced(by: .seconds(31)); gps.expire()
                check(input.fix == nil && hub.diagnosticSnapshot(cable).fixAt == nil, "Stalled GPS retained a current map or diagnostic fix")
                check(hub.gpsActivities[cable.id]?.phase == .stale && hub.gpsActivities[cable.id]?.status.contains("no longer current") == true,
                      "Stalled GPS activity did not explain its stale fix")
                let oldUSBOwner = hub.gpsActivities[cable.id]!.ownerID
                let closesBeforeGPSStop = usb.closes + ble.closes
                timeOffset = 0
                check(hub.stopGPSActivity(endpointID: cable.id, ownerID: oldUSBOwner), "GPS activity stop action was not registered")
                check(!input.busy && !gps.active && hub.sessions[cable.id]?.phase == .live && hub.registry.leases.count == leases, "Stop closed shared Link or released its ownership")
                check(usb.closes + ble.closes == closesBeforeGPSStop && !hub.stopGPSActivity(endpointID: cable.id, ownerID: oldUSBOwner),
                      "GPS activity stop closed a transport or remained registered after Stop")
                let before = usb.frames.count; await gps.poll()
                check(usb.frames.count == before && hub.gpsActivities[cable.id] == nil, "Stopped observer read again or retained live diagnostics")

                // The packet owner is independent of the other endpoint's GPS.
                hub.stop(cable.id)
                let packetLease = try hub.registry.acquire(endpointID: cable.id, driver: .ferrite, access: .observation)
                hub.setPacketActivity(.init(connected: true, stopping: false, packetCount: 3, lastDataAt: date, lastPacketAt: date, status: "USB KISS"), endpointID: cable.id)
                check(gps.blocker(for: cable)?.contains("KISS") == true && gps.blocker(for: bluetooth) == nil, "KISS endpoint conflict affected independent Link")
                input.startRadtel(bluetooth); await gps.poll()
                check(input.busy && input.source == .radtelBluetooth && input.fix != nil, "Bluetooth GPS failed beside USB KISS")
                try await renderDesk(input, prefs, "receiver-desk-bluetooth-live", NSSize(width: 1000, height: 720))
                check(gps.active && hub.packetActivities[cable.id]?.packetCount == 3 && ble.opens == 1 && ble.closes == 0,
                      "Rendering or closing the Bluetooth Receiver Desk stopped GPS or independent APRS")
                let control = try hub.registry.acquireFerriteControl(parentID: packetLease, expectedRadioID: hub.radios[0].id)
                await gps.poll()
                check(input.fix != nil && hub.registry.leases.contains { $0.id == control }, "Read-only GPS displaced packet transmit ownership")
                hub.registry.release(control)
                let oldBluetoothActivity = hub.gpsActivities[bluetooth.id]!
                check(!hub.stopGPSActivity(endpointID: bluetooth.id, ownerID: oldUSBOwner) && gps.active,
                      "An unrelated observer owner stopped Bluetooth GPS")
                check(hub.stopGPSActivity(endpointID: bluetooth.id, ownerID: oldBluetoothActivity.ownerID), "Bluetooth GPS activity did not stop")
                check(hub.packetActivities[cable.id]?.packetCount == 3 && hub.sessions[bluetooth.id]?.phase == .live && hub.registry.leases.contains { $0.id == packetLease }, "GPS Stop interrupted APRS or Bluetooth Link")
                check(ble.opens == 1 && !ble.frames.contains { ![1,2,16,52].contains($0.type) }, "Bluetooth GPS reopened or sent a mode/settings/TX command")

                // Invalid native coordinates stop observation without turning a
                // damaged payload into a fix or closing a healthy shared Link.
                input.startRadtel(bluetooth)
                let replacementOwner = hub.gpsActivities[bluetooth.id]!.ownerID
                check(replacementOwner != oldBluetoothActivity.ownerID && !hub.stopGPSActivity(endpointID: bluetooth.id, ownerID: oldBluetoothActivity.ownerID) && gps.active,
                      "A stale activity banner stopped a replacement observer")
                hub.setGPSActivity(nil, endpointID: bluetooth.id, ownerID: oldBluetoothActivity.ownerID)
                hub.setGPSActivity(oldBluetoothActivity, endpointID: bluetooth.id, ownerID: oldBluetoothActivity.ownerID)
                check(hub.gpsActivities[bluetooth.id]?.ownerID == replacementOwner,
                      "A late activity removal or update displaced a replacement observer")
                let normal = ble.record
                ble.record.replaceSubrange(4..<8, with: [255,255,255,127]); await gps.poll()
                check(!input.busy && input.problem && input.fix == nil && hub.sessions[bluetooth.id]?.phase == .live, "Invalid latitude accepted or unrelated Link closed")
                ble.record = normal
                input.startRadtel(bluetooth)
                ble.holdRead = true
                let pending = Task { @MainActor in await gps.poll() }
                while ble.held == nil { try await Task.sleep(for: .milliseconds(5)) }
                input.stop()
                let held = ble.held!; ble.held = nil; ble.holdRead = false; ble.respond(held)
                await pending.value
                check(input.fix == nil && !input.busy && hub.gpsActivities[bluetooth.id] == nil, "Late GPS reply revived a stopped session")
                input.startRadtel(bluetooth); await gps.poll()
                ble.holdClose = true; hub.stop(bluetooth.id)
                check(!input.busy && input.fix == nil && hub.registry.leases.count == 2, "Disconnect retained fix or released Link before transport close")
                ble.closePending?(); ble.closePending = nil; ble.holdClose = false
                check(hub.registry.leases.count == 1 && ble.opens == 1, "Disconnect reconnected automatically or lost packet lease")
                hub.setPacketActivity(nil, endpointID: cable.id); hub.registry.release(packetLease)
                hub.connect(bluetooth)
                input.startRadtel(bluetooth); await gps.poll()
                NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
                check(!input.busy && input.fix == nil && gps.status.contains("sleep"), "Sleep failed to stop GPS observation")

                // No raw GPS trail or coordinates are persisted by the reader.
                let saved = String(describing: prefs.dictionaryRepresentation())
                check(!saved.contains("34.1234567") && !saved.contains("84.7654321"), "Live GPS coordinates persisted")
                check(GNSSLiveSource.radtel.isRadtel && GNSSLiveSource.radtelBluetooth.isRadio && !GNSSLiveSource.radtel.isKenwood && !GNSSLiveSource.sdr.isRadio, "Adding Radtel changed Kenwood/SDR source classification")

                prefs.set(GNSSLiveSource.radtel.rawValue, forKey: "gnssLiveSource")
                try await render(input, prefs, "usb-idle", NSSize(width: 860, height: 700))
                prefs.set(GNSSLiveSource.radtelBluetooth.rawValue, forKey: "gnssLiveSource")
                try await render(input, prefs, "bluetooth-idle", NSSize(width: 860, height: 700))
                input.startRadtel(bluetooth); await gps.poll()
                let opens = usb.opens + ble.opens
                try await render(input, prefs, "bluetooth-live", NSSize(width: 1100, height: 900))
                check(usb.opens + ble.opens == opens, "Rendering GNSS created a connection")
                check(!gps.active && hub.sessions[bluetooth.id]?.phase == .live, "Closing GNSS view did not stop observation independently")
                input.startRadtel(bluetooth); await gps.poll()
                ble.uid = Array(UInt8(21)...32); await gps.poll()
                check(!input.busy && input.fix == nil && input.problem, "Changed physical radio identity retained a GPS fix")
                hub.stopAll()
                check(hub.registry.leases.isEmpty, "Final cleanup retained Link ownership")
                print("PASS: \(checks) Radtel GPS checks; USB/BLE shared identity and Link, binary fixes/freshness, KISS coexistence, no settings/RF writes, stop/late reply/disconnect/sleep, diagnostics privacy and GNSS window bounds. Simulated radios only.")
                finished = true
            } catch { preconditionFailure("Radtel GNSS check failed: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
