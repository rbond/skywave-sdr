import AppKit
import Foundation
import SwiftUI
@testable import SkywaveSDR

@_cdecl("aprs_activity_symbol_check_main") func aprsActivitySymbolCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = 0
                @MainActor func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); checks += 1 }
                let date = Date(timeIntervalSince1970: 1_800_000_000)
                let car = APRSPacket(tnc2: "N0PEER>APRS:!4000.00N/07500.00W>car", time: date)!
                let person = APRSPacket(tnc2: "N0PEER>APRS:!4000.00N/07500.00W[person", time: date.addingTimeInterval(1))!
                let status = APRSPacket(tnc2: "N0PEER>APRS:>still active", time: date.addingTimeInterval(2))!
                let message = APRSPacket(tnc2: "N0PEER>APRS::N0DEST   :hello{1", time: date.addingTimeInterval(3))!
                var history = APRSStationHistory()
                for packet in [car, person, status, message] { history.receive(packet) }
                check(history.stations["N0PEER"]?.positionSymbol == "/[", "Station rows retain the latest position's symbol after messages/status")
                check(APRSActivitySymbolSource.symbol(for: car) == "/>", "An older packet retains its own car symbol")
                check(APRSActivitySymbolSource.symbol(for: person) == "/[", "A newer position packet shows its person symbol")
                check(APRSActivitySymbolSource.symbol(for: status) == nil && APRSActivitySymbolSource.symbol(for: message) == nil,
                      "Non-position packets cannot borrow a later or earlier station symbol")
                let legacy = RemoteAPRSPacket(id: car.id, time: date, source: car.source, line: "N0PEER>APRS:!truncated preview", message: nil)
                let oldJSON = try JSONEncoder().encode(legacy)
                let oldObject = try JSONSerialization.jsonObject(with: oldJSON) as! [String: Any]
                check(oldObject["reportedSymbol"] == nil, "Legacy snapshots need no new symbol key")
                let decoded = try JSONDecoder().decode(RemoteAPRSPacket.self, from: oldJSON)
                check(decoded.reportedSymbol == nil && APRSActivitySymbolSource.symbol(for: decoded) == nil,
                      "Older peers retain an honest unavailable icon; truncated preview lines are not decoded")
                var modern = legacy; modern.reportedSymbol = car.symbol
                let roundtrip = try JSONDecoder().decode(RemoteAPRSPacket.self, from: JSONEncoder().encode(modern))
                check(roundtrip.valid && APRSActivitySymbolSource.symbol(for: roundtrip) == "/>", "Optional packet symbol survives the paired-phone archive")
                modern.reportedSymbol = "car"
                check(!modern.valid && APRSActivitySymbolSource.symbol(for: modern) == nil, "Malformed symbol metadata is rejected")
                var complete = legacy
                complete.reception = APRSReceptionHeader(packet: car).portable
                complete.dataBody = car.body
                check(APRSActivitySymbolSource.symbol(for: complete) == "/>", "A verified complete body can supply a symbol without the new optional key")
                complete.dataBody = status.body
                check(APRSActivitySymbolSource.symbol(for: complete) == nil, "A complete status body never inherits a station symbol")
                for (code, expected) in [("-", "/-"), (">", "/>"), ("[", "/[")] {
                    let packet = try APRSOutboundPacket.beacon(from: "N0DEMO", path: "", latitude: 40, longitude: -75, symbol: code, comment: "preview")
                    check(APRSPacket(tnc2: packet.tnc2)?.symbol == expected, "Beacon preview matches the unchanged \(code) packet encoding")
                }
                let suite = "APRSActivitySymbols.\(UUID())", prefs = UserDefaults(suiteName: suite)!
                defer { prefs.removePersistentDomain(forName: suite) }
                let service = MacAPRSISService(preferences: prefs, observesLifecycle: false)
                service.tools.beginSession()
                service.tools.receive(car.received(on: .init(kind: .aprsIS)))
                service.tools.receive(status.received(on: .init(kind: .aprsIS)))
                let snapshot = service.snapshot()
                check(snapshot.packets.first(where: { $0.id == car.id })?.reportedSymbol == "/>"
                      && snapshot.packets.first(where: { $0.id == status.id })?.reportedSymbol == nil,
                      "Production Mac relay emits each packet's own optional symbol")
                service.tools.endSession()
                let out = URL(fileURLWithPath: ".build/aprs-activity-symbol-check", isDirectory: true)
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                @MainActor func render<V: View>(_ view: V, name: String, width: CGFloat = 320, height: CGFloat = 260, dark: Bool = false) async throws -> Data {
                    let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light)
                        .frame(width: width, height: height, alignment: .topLeading)
                        .padding(12).background(dark ? Color.black : Color.white))
                    let size = CGSize(width: width + 24, height: height + 24)
                    let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); window.orderFront(nil)
                    try await Task.sleep(for: .milliseconds(200)); host.layoutSubtreeIfNeeded()
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = bitmap.representation(using: .png, properties: [:])!
                    try png.write(to: out.appendingPathComponent(name + ".png"))
                    check(png.count > 1_000, "\(name) renders actual native controls")
                    window.contentView = nil; window.close(); return png
                }
                let a = try await render(APRSActivitySymbol(symbol: "/>"), name: "car", height: 60)
                let b = try await render(APRSActivitySymbol(symbol: "/["), name: "person", height: 60)
                check(a != b, "Bundled car/person artwork renders distinctly, rather than unavailable placeholders")
                _ = try await render(VStack(alignment: .leading, spacing: 10) {
                    HStack { APRSActivitySymbol(symbol: car.symbol, packet: true); Text("N0PEER · position packet") }
                    HStack { APRSActivitySymbol(symbol: nil, packet: true); Text("N0PEER · message packet") }
                    HStack { APRSActivitySymbol(symbol: history.stations["N0PEER"]?.positionSymbol); Text("N0PEER · station") }
                    APRSBeaconSymbolPicker(symbol: .constant(">"))
                }, name: "activity-beacon-light", height: 320)
                _ = try await render(APRSBeaconSymbolPicker(symbol: .constant("[")), name: "beacon-dark", height: 160, dark: true)
                var actions = 0
                let area = APRSISSubscription.Range(center: .init(latitude: 40, longitude: -75), radiusKM: 100)
                let configuration = APRSISConfiguration(callsign: "N0DEMO-IS", subscription: .init(range: area, callsigns: ["N0PEER"]))
                let edited = APRSISSubscription(range: .init(center: area.center, radiusKM: 25), callsigns: ["N0PEER"])
                _ = try await render(APRSISFeedStatusView(configuration: configuration, hasChanges: true, problem: nil,
                    editedSubscription: edited, apply: { actions += 1 }), name: "manual-pending", height: 240)
                _ = try await render(APRSISFeedStatusView(configuration: configuration, hasChanges: true, problem: "Enter valid followed callsigns.",
                    apply: { actions += 1 }), name: "invalid-pending-dark", height: 260, dark: true)
                _ = try await render(APRSISMapAreaActions(running: true, available: true, blocker: nil, selected: false,
                    notice: "Feed update requested · 25 km radius. Other changes not applied.", error: nil, connectProblem: nil,
                    choose: { actions += 1 }, connect: { actions += 1 }), name: "map-connected", height: 160)
                _ = try await render(APRSISMapAreaActions(running: false, available: true, blocker: nil, selected: true,
                    notice: "Area selected · 25 km radius", error: nil, connectProblem: nil,
                    choose: { actions += 1 }, connect: { actions += 1 }), name: "map-disconnected", height: 230)
                check(actions == 0, "Rendering controls never applies a filter, connects or grants radio permission")
                print("PASS: \(checks) Activity symbol and feed-control assertions; per-packet/station provenance, legacy paired metadata, beacon preview encoding and native 320-point controls. No network, notification or radio.")
            } catch { preconditionFailure("Activity symbol validation failed: \(error)") }
            finished = true
        }
        while !finished { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
