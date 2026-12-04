import Foundation

@main struct RadioDiagnosticsCheck {
    @MainActor static func main() async {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            checks += 1; precondition(value(), message)
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func result(_ s: RadioDiagnosticSnapshot, _ symptom: DiagnosticSymptom = .overview) -> RadioDiagnosticReport {
            RadioDiagnosticReport(snapshot: s, symptom: symptom, at: now)
        }
        func state(_ r: RadioDiagnosticReport, _ id: String) -> RadioDiagnosticCheck.State? {
            r.checks.first { $0.id == id }?.state
        }
        for connection in DiagnosticConnection.allCases {
            for symptom in DiagnosticSymptom.allCases {
                let r = result(.init(connection: connection), symptom)
                check(!r.checks.isEmpty && Set(r.checks.map(\.id)).count == r.checks.count, "Every radio/concern has unique, meaningful checks")
            }
        }
        var s = RadioDiagnosticSnapshot(connection: .bbLink)
        s.detected = true; s.running = true; s.connected = true
        s.radioConfirmed = false; s.bluetoothPermission = .denied
        check(state(result(s), "bluetooth-permission") == .attention, "Denied access has a clear next step")
        check(state(result(s), "radio") == .waiting, "BLE alone does not confirm the radio")
        check(state(result(s), "packets") == .waiting, "A quiet channel is waiting, not a failure")
        check(state(result(s), "audio") == .unavailable, "B.B. Link has no audio")
        check(state(result(s), "gps") == .unavailable, "Do not offer a nonexistent iPhone NMEA source")
        s.connection = .kenwoodBluetooth
        check(state(result(s), "audio") == .unavailable, "Native Kenwood Bluetooth has no audio")
        s.packetCount = 2; s.lastPacketAt = now.addingTimeInterval(-10)
        check(state(result(s), "packets") == .passed, "Recent session packets establish live packet reception")
        s.lastPacketAt = now.addingTimeInterval(-180)
        check(state(result(s), "packets") == .passed, "Reception remains recent beyond two minutes")
        s.lastPacketAt = now.addingTimeInterval(-600)
        check(state(result(s), "packets") == .passed, "Ten-minute reception boundary matches Health")
        s.lastPacketAt = now.addingTimeInterval(-600.001)
        check(state(result(s), "packets") == .waiting, "Old packets do not establish fresh reception")
        for connection in [DiagnosticConnection.ferriteUSB, .ferriteBluetooth] {
            var packets = RadioDiagnosticSnapshot(connection: connection)
            packets.activity = .packets; packets.running = true; packets.connected = true; packets.packetCount = 1
            packets.lastPacketAt = now.addingTimeInterval(-600)
            check(state(result(packets), "packets") == .passed, "Radtel diagnostics share the ten-minute boundary")
            packets.lastPacketAt = now.addingTimeInterval(-600.001)
            check(state(result(packets), "packets") == .waiting, "Radtel diagnostics expire just after ten minutes")
        }
        s.lastPacketAt = now.addingTimeInterval(10)
        check(state(result(s), "packets") == .waiting, "Future timestamps are not treated as fresh")
        s.settingsFailed = true; s.settingsAt = now
        check(state(result(s), "settings") == .attention, "A failed latest read overrides an earlier verified read")
        s.settingsFailed = false; s.needsRecovery = true
        check(state(result(s), "settings") == .attention, "Recovery is visible")
        s.needsRecovery = false; s.settingsBusy = true
        check(state(result(s), "settings") == .waiting, "Do not interrupt ongoing settings reads")
        s.settingsBusy = false
        check(state(result(s), "settings") == .passed, "A completed settings read is identified")
        s.settingsAt = now.addingTimeInterval(-400)
        check(state(result(s), "settings") == .unknown, "Old verified settings are not shown as current control verification")
        s.fixAt = now.addingTimeInterval(-2)
        check(state(result(s, .gps), "gps") == .passed, "Fresh GPS fixes are recognized")
        s.fixAt = now.addingTimeInterval(-40)
        check(state(result(s, .gps), "gps") == .waiting, "Stale GPS fixes are not green")
        s.connection = .kenwoodUSB; s.otherOwner = true
        check(state(result(s), "ownership") == .attention, "Ownership conflicts are explained without stopping sessions")
        s.controlModeBlocked = true
        check(state(result(s), "control-mode") == .attention && result(s).text().contains("Review Radio Control Recovery"), "D-STAR control recovery gets the transport-aware recovery guidance")
        s.audioDeviceDetected = false
        check(state(result(s), "audio") == .attention, "Missing USB audio is distinguished from Bluetooth's unsupported audio")
        s.connection = .rtlSDR; s.runtimePresent = false
        check(state(result(s), "runtime") == .attention, "Missing bundled runtime is reported")
        s.runtimePresent = true; s.stream = .failed
        check(state(result(s), "audio") == .attention, "Stream failures are reported")
        s.stream = .receiving
        check(state(result(s), "audio") == .passed, "Observed samples establish a live stream")
        check(state(result(s), "settings") == .unavailable, "SDRs are never offered Kenwood control commands")
        s.connection = .sdrplay
        check(state(result(s), "runtime") == .passed, "Runtime presence is distinct from service compatibility")

        var nativeGPS = RadioDiagnosticSnapshot(connection: .ferriteUSB)
        nativeGPS.detected = true; nativeGPS.running = true; nativeGPS.connected = true; nativeGPS.activity = .gps
        nativeGPS.ferrite = .init(firmware: "v0.9.8", identityVerified: true, stateAt: now)
        nativeGPS.gpsRecords = 3; nativeGPS.fixAt = now.addingTimeInterval(-2)
        check(state(result(nativeGPS, .gps), "gps") == .passed, "Native binary GPS fix is recognized")
        check(state(result(nativeGPS, .gps), "gps-details") == .unavailable, "Unsupported satellite/UTC fields are not invented")
        nativeGPS.fixAt = now.addingTimeInterval(-31)
        check(state(result(nativeGPS, .gps), "gps") == .waiting, "Stale native GPS is not current")
        nativeGPS.fixAt = now.addingTimeInterval(1)
        check(state(result(nativeGPS, .gps), "gps") == .waiting, "Future native GPS is not current")
        nativeGPS.fixAt = nil; nativeGPS.connection = .ferriteBluetooth
        let waitingGPS = result(nativeGPS, .gps)
        check(waitingGPS.text().contains("3 binary GPS records") && !waitingGPS.text().contains("3 NMEA"), "Binary GPS records are not labeled NMEA sentences")
        check(state(waitingGPS, "gps") == .waiting, "Bluetooth Link without a fix is waiting, not unsupported")
        nativeGPS.activity = .packets
        check(state(result(nativeGPS, .gps), "gps") == .unavailable, "KISS cannot provide Link GPS on the same endpoint")

        let events = RadioDiagnosticEvents()
        for _ in 0..<150 { events.record(.connectRequested, for: .bbLink, at: now) }
        check(events.events.count == 120 && events.recent(for: .bbLink).count == 40, "Event memory and per-report size are bounded")
        events.record(.settingsFailed, for: .kenwoodUSB, at: now)
        check(events.recent(for: .bbLink).allSatisfy { $0.connection == .bbLink }, "Reports filter unrelated transports")

        let suite = "DiagnosticsQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let radio = PacketRadio()
        let link = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false,
            setupSettle: .zero, setupTimeout: .milliseconds(25), now: { now })
        link.callsign = "SECRET-7"; link.path = "PRIVATE-1"
        link.connect(.init(id: radio.id, name: "/Users/private/SECRET-DEVICE"), allowTransmit: false)
        let packet = try! APRSOutboundPacket.beacon(from: "SECRET-8", path: "", latitude: 39.123456, longitude: -105.654321,
                                                 symbol: "[", comment: "PRIVATE-MESSAGE")
        radio.onEvent?(.bytes(KISSFrame.data(packet.ax25)))
        let commandCount = radio.commands.count, exits = radio.exits, dataPackets = radio.dataPackets
        let snapshot = link.diagnosticSnapshot()
        let report = RadioDiagnosticReport(snapshot: snapshot, symptom: .packets, at: now,
            events: RadioDiagnosticEvents.shared.recent(for: .bbLink))
        check(snapshot.packetCount == 1 && state(report, "packets") == .passed, "Snapshot inspects the active packet session")
        check(radio.commands.count == commandCount && radio.exits == exits && radio.dataPackets == dataPackets,
              "Checks and report creation send no commands, Exit KISS or RF packets")
        for secret in ["SECRET-7", "SECRET-8", "PRIVATE-1", "SECRET-DEVICE", "/Users/private", "PRIVATE-MESSAGE", "39.123456", "105.654321"] {
            check(!report.text().contains(secret), "Report excludes \(secret)")
        }
        check(report.text().contains("First packet decoded") && !report.events.contains { $0.connection != .bbLink }, "Payload-free lifecycle events are useful and scoped")
        let frozen = report.text()
        link.stop()
        check(report.text() == frozen, "The preview/export snapshot does not change after a disconnect")
        check(state(result(link.diagnosticSnapshot()), "packets") == .waiting, "Stopped sessions cannot pass using retained packet history")
        let restored = BBLinkAPRSSession(transport: PacketRadio(), preferences: prefs, startTimers: false, now: { now })
        check(restored.packetCount == 1 && restored.diagnosticSnapshot().packetCount == 0, "Restored history never proves live reception")
        let failingRadio = PacketRadio()
        failingRadio.hook = { [weak failingRadio] command in
            if command == "TN" { failingRadio?.dropped.insert(command) }
        }
        let failingLink = BBLinkAPRSSession(transport: failingRadio, preferences: prefs, startTimers: false,
            setupSettle: .zero, setupTimeout: .milliseconds(5), now: { now })
        failingLink.connect(.init(id: failingRadio.id, name: "PRIVATE-ADAPTER"), allowTransmit: false)
        await failingLink.packetSetup.read()
        let failureReport = result(failingLink.diagnosticSnapshot(), .settings)
        check(failingLink.diagnosticFailedCommand == .TN && failureReport.text().contains("Last command: TN"), "A real simulated TN timeout is retained without command arguments or raw error text")
        check(failingRadio.dataPackets == 0, "Settings failure instrumentation adds no RF submission")
        print("Radio diagnostics: \(checks) checks passed; no hardware connection or RF transmission.")
    }
}
