import AppKit
import SwiftUI
@testable import SkywaveSDR

@_cdecl("aprs_data_views_check_main") func aprsDataViewsCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = 0
                func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
                let suite = "APRSDataQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
                defer { prefs.removePersistentDomain(forName: suite) }
                let radio = PacketRadio(); radio.usesAdapterStatus = false
                var date = Date.now
                let link = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false, now: { date })
                let service = MacKenwoodBluetoothAPRS(link: link, preferences: prefs, ownership: KenwoodUseMonitor(preferences: prefs), observesSleep: false)
                link.connect(.init(id: radio.id, name: "TH-D74 QA"), allowTransmit: false)
                let commands = radio.commands, exits = radio.exits
                @MainActor func receive(_ body: String, source: String = "N0SENS-7") throws {
                    let packet = APRSOutboundPacket(source: try APRSAddress(source), path: [], body: body)
                    radio.onEvent?(.bytes(KISSFrame.data(packet.ax25))); date += 1
                }
                func message(_ address: String, _ text: String) -> String { ":" + address.padding(toLength: 9, withPad: " ", startingAt: 0) + ":" + text }
                try receive(message("N0SENS-7", "PARM.Battery,Temp,,,,Door"))
                try receive(message("N0SENS-7", "UNIT.V,deg.C,,,,Open"))
                try receive(message("N0SENS-7", "EQNS.0,.1,0,0,1,-40"))
                try receive(message("N0SENS-7", "BITS.01111111,Weather station"))
                for n in 0..<8 { try receive("T#00\(n),\(120+n),\(60+n),000,000,000,10110000") }
                try receive(message("BLN1", "Net starts at 1900 local"), source: "N0BULL")
                try receive(message("BLN2WX", "Rain at the field"), source: "N0BULL")
                try receive(message("BLNA", "Club event tomorrow"), source: "N0BULL")
                try receive("T#bad", source: "N0BAD")
                let data = APRSDataSnapshot(packets: link.history.recent)
                check(data.telemetry.count == 1 && data.telemetry[0].samples.count == 8 && data.bulletins.count == 3 && data.issues.count == 1,
                    "Live native Bluetooth decoder feeds shared telemetry/bulletin interpretation")
                @MainActor func render<V: View>(_ view: V, _ name: String, width: CGFloat = 680, height: CGFloat = 740) async throws {
                    let host = NSHostingView(rootView: view.defaultAppStorage(prefs))
                    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0; window.orderFront(nil)
                    try await Task.sleep(for: .milliseconds(350))
                    window.setContentSize(.init(width: width, height: height)); host.layoutSubtreeIfNeeded()
                    check(host.bounds.width == width && host.bounds.height == height, "\(name) retains window dimensions")
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/aprs-data-check/\(name).png"))
                    window.contentView = nil; window.close()
                }
                try await render(APRSDataView(packets: link.history.recent, panel: .telemetry, context: "Native Bluetooth QA · retained data"), "telemetry")
                try await render(APRSTelemetryDetail(station: data.telemetry[0], recent: link.history.recent), "telemetry-detail", height: 1800)
                try await render(APRSDataView(packets: link.history.recent, panel: .bulletins, context: "Native Bluetooth QA · retained data"), "bulletins")
                try await render(APRSDataView(packets: [], panel: .telemetry, context: "No retained packets"), "empty-telemetry")
                try await render(APRSDataView(packets: [], panel: .bulletins, context: "No retained packets"), "empty-bulletins")
                check(radio.commands == commands && radio.exits == exits && radio.dataPackets == 0 && !link.transmitEnabled,
                    "Receiving/browsing data neither changes radio settings nor ACKs/transmits")
                let relay = service.remoteSnapshot()
                let roundtrip = try JSONDecoder().decode(RemoteAPRSState.self, from: JSONEncoder().encode(relay))
                let remote = APRSDataSnapshot(packets: roundtrip.packets.compactMap(\.dataPacket))
                check(roundtrip.valid && remote.telemetry[0].samples.count == 8 && remote.bulletins.count == 3, "Complete native Bluetooth data survives production relay Codable format")
                try await render(APRSDataView(packets: roundtrip.packets.compactMap(\.dataPacket), panel: .telemetry, context: "Through Mac · last 60 entries"), "through-mac-telemetry")
                var entry = roundtrip.packets.first { $0.dataBody?.hasPrefix("T#00") == true }!
                check(entry.dataPacket?.id == entry.id && entry.dataPacket?.time == entry.time, "Relay reconstruction preserves record identity and reception time")
                let original = entry
                entry.dataBody = nil
                check(entry.dataPacket == nil, "Legacy or omitted full body never falls back to truncated line")
                entry = original; entry.reception = nil
                check(entry.dataPacket == nil, "Missing header facts never invent a route")
                entry = original; entry.dataBody = "}N0OTHER>APRS:T#123,1"
                check(entry.dataPacket == nil, "Inconsistent encapsulation facts cannot fabricate a complete packet")
                entry = original; entry.dataBody = String(repeating: "a", count: 513)
                check(!entry.valid && entry.dataPacket == nil, "Oversized full body rejected by shared wire validation")
                struct OldPacket: Decodable { let id: UUID; let line: String }
                let old = try JSONDecoder().decode(OldPacket.self, from: JSONEncoder().encode(original))
                check(old.id == original.id && old.line == original.line, "Old clients ignore the new optional field")
                let long = APRSPacket(source: "N0SENS", destination: "APRS", path: Array(repeating: "N0DIGI", count: 8), body: "T#123,1,2,3,4,5,11111111" + String(repeating: "x", count: 480), time: date)!
                let longEntry = RemoteAPRSPacket(id: long.id, time: date, source: long.source, line: "truncated", message: nil,
                    reception: APRSReceptionHeader(packet: long), dataBody: long.body)
                check(longEntry.valid && longEntry.dataPacket?.body == long.body, "Full body remains usable even when full TNC2 exceeds preview length")

                func state(_ stations: [RemoteAPRSStation], _ packets: [RemoteAPRSPacket]) -> RemoteAPRSState {
                    .init(revision: 7, receiver: "TH-D74", status: "Connected", connected: true, callsign: "N0USER", path: "", beaconBlocker: nil,
                        stations: stations, packets: packets, origin: "usb", packetsPerMinute: 1)
                }
                let trail = (0..<8).map { RemoteAPRSTrailPoint(latitude: 45.12345678901234, longitude: -89.12345678901234, time: date.addingTimeInterval(Double($0))) }
                let stations = (0..<80).map { index in RemoteAPRSStation(id: String(format: "%02d",index) + String(repeating: "X",count: 78), source: "N0TEST", heardAt: date,
                    latitude: 45.12345678901234, longitude: -89.12345678901234, positionAt: date,
                    detail: String(repeating: "\\\"",count: 90), weather: String(repeating: "\\\"",count: 40), trail: trail) }
                let packets = (0..<60).map { _ in RemoteAPRSPacket(id: UUID(), time: date, source: "N0TEST", line: String(repeating: "\\\"",count: 256), message: String(repeating: "\\\"",count: 128)) }
                let base = state(stations,packets), baseFrame = try SkywaveRemote.frame(.aprs(base))
                let enriched = state(stations, packets.map { row in var row = row; row.dataBody = String(repeating: "\\\"", count: 256); return row })
                check(enriched.valid && (try? SkywaveRemote.frame(.aprs(enriched))) == nil, "Body-only optional enrichment can exceed the total frame budget")
                let lean = enriched.boundingReceptionMetadata(), frame = try SkywaveRemote.frame(.aprs(lean))
                check(lean.packets.allSatisfy { $0.dataBody == nil } && frame.count == baseFrame.count && lean.packets.map(\.id) == base.packets.map(\.id) && lean.connected,
                    "Budget fallback drops optional data, preserving exact core history/control frame size")
                link.stop()
                print("PASS: \(checks) native APRS data assertions; live receive/no RF, layouts, original packet provenance, legacy/full-body wire compatibility and total-frame fallback. No physical radio or OS notifications; interactive phone UI remains manual.")
                finished = true
            } catch { preconditionFailure("Native APRS data validation failed: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
