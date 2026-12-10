import AppKit
import Foundation
import MapKit
import SwiftUI
import UniformTypeIdentifiers
@testable import SkywaveSDR

@_cdecl("aprs_is_beacon_history_ui_check_main") func aprsISBeaconHistoryUICheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory); NSApp.finishLaunching()
        var finished = false, result: Int32 = 1
        Task { @MainActor in
            defer { finished = true }
            do {
                var checks = 0
                @MainActor func check(_ condition: @autoclosure () -> Bool, _ message: String) {
                    precondition(condition(), message); checks += 1
                }
                let directory = URL(fileURLWithPath: ".build/aprs-is-beacon-history-ui", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let suite = "APRSISBeaconHistoryUI." + UUID().uuidString, preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                var date = Date.now.addingTimeInterval(-900)
                let history = APRSISBeaconHistoryStore(preferences: preferences, namespace: "history-ui", now: { date })
                for index in 0..<28 {
                    let packet = try APRSISOutboundPacket.beacon(from: "N0QA-IS", latitude: 39.75 + Double(index) / 10_000,
                        longitude: -104.99, symbol: "/>", comment: "Synthetic sent history \(index)")
                    let id = try history.begin(packet: packet, origin: index.isMultiple(of: 2) ? .manual : .automatic)
                    history.finish(id, status: index.isMultiple(of: 4) ? .uncertain : .submitted)
                    date += 31
                }
                let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
                let before = try encoder.encode(history.records)
                let host = NSHostingView(rootView: AnyView(APRSISBeaconHistoryView(store: history, currentCallsign: "N0QA-IS")
                    .id("normal").environment(\.colorScheme, .light).background(Color.white)))
                let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 700, height: 800),
                    styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host
                window.appearance = NSAppearance(named: .aqua)
                window.alphaValue = 0.01; window.makeKeyAndOrderFront(nil)
                defer { window.attachedSheet?.orderOut(nil); window.contentView = nil; window.close() }
                @MainActor func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
                @MainActor func settle() async throws {
                    try await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
                }
                @MainActor func capture(_ name: String) throws {
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let data = bitmap.representation(using: .png, properties: [:])!
                    try data.write(to: directory.appendingPathComponent(name + ".png"))
                    check(data.count > 5_000, "\(name) contains rendered native history controls")
                }
                @MainActor func click(x: CGFloat, topY: CGFloat) {
                    let point = NSPoint(x: x, y: host.isFlipped ? topY : host.bounds.height - topY)
                    let location = host.convert(point, to: nil)
                    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        let event = NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                        window.sendEvent(event)
                    }
                }
                @MainActor func press(_ title: String) {
                    // Fixed 700x800 viewport, actual production grouped Form. These
                    // fallbacks are verified against the captured native top image.
                    let y: CGFloat
                    switch title {
                    case "Export Attempt History as CSV…": y = 244
                    case "Export Submitted Packets as TNC2…": y = 289
                    case "Export Submitted Trail as GPX…": y = 334
                    default: preconditionFailure("Unknown history test action")
                    }
                    click(x: 160, topY: y)
                }
                @MainActor func savePanel() async throws -> NSSavePanel {
                    for _ in 0..<100 {
                        if let panel = window.attachedSheet as? NSSavePanel { return panel }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    preconditionFailure("Sent-history export must open its native Save panel")
                }
                try await settle()
                window.setContentSize(.init(width: 700, height: 800)); host.layoutSubtreeIfNeeded()
                check(host.bounds.size == CGSize(width: 700, height: 800), "History retains its intended native sheet viewport")
                check(!descendants(host).contains { $0 is MKMapView }, "Opening history leaves the optional trail map unconstructed")
                try capture("sent-history-top")
                guard let scroll = descendants(host).compactMap({ $0 as? NSScrollView })
                    .first(where: { ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 100 }),
                      let document = scroll.documentView else { preconditionFailure("Sent history must have a real overflowing scroll view") }
                let start = scroll.contentView.bounds.origin
                document.scroll(.init(x: 0, y: document.isFlipped ? document.bounds.height : 0))
                scroll.reflectScrolledClipView(scroll.contentView); try await settle()
                check(scroll.contentView.bounds.origin != start, "Sent attempts actually scroll to older rows")
                try capture("sent-history-bottom")
                document.scroll(.init(x: 0, y: document.isFlipped ? 0 : document.bounds.height))
                scroll.reflectScrolledClipView(scroll.contentView); try await settle()
                let formats: [(String, String, String)] = [
                    ("Export Attempt History as CSV…", "Skywave-APRS-IS-beacon-history", "csv"),
                    ("Export Submitted Packets as TNC2…", "Skywave-APRS-IS-submitted-beacons", "txt"),
                    ("Export Submitted Trail as GPX…", "Skywave-APRS-IS-submitted-trail", "gpx"),
                ]
                for (title, filename, ext) in formats {
                    press(title)
                    let panel = try await savePanel()
                    check(panel.nameFieldStringValue.hasPrefix(filename), "\(ext) opens the matching native export filename")
                    let types = panel.allowedContentTypes
                    if ext == "csv" { check(types.contains(.commaSeparatedText), "CSV picker requests the CSV type") }
                    else if ext == "txt" { check(types.contains(.plainText), "TNC2 picker requests plain text") }
                    else { check(types.contains { $0.conforms(to: .xml) }, "GPX picker requests an XML-compatible GPX type") }
                    panel.cancel(nil); try await settle()
                    check(window.attachedSheet == nil, "Cancelling \(ext) returns to usable sent history")
                }
                press("Export Attempt History as CSV…")
                let reopened = try await savePanel()
                check(reopened.nameFieldStringValue.hasPrefix("Skywave-APRS-IS-beacon-history"),
                      "CSV can reopen after cancelling other formats")
                reopened.cancel(nil); try await settle()
                let after = try encoder.encode(history.records)
                check(after == before, "Scrolling/export/cancel do not alter any outgoing attempt")
                check(!descendants(host).contains { $0 is MKMapView }, "Exporting never enables the optional trail map or a tile request")
                try capture("sent-history-after-exports")
                print("PASS: \(checks) native APRS-IS sent-history UI assertions; real grouped scrolling, default-off trail, CSV/TNC2/GPX Save panel filename/type/cancel/reopen and unchanged attempts. No exported files, map tiles, radio, location or APRS-IS traffic. Native Save completion/feedback, Clear/Replace gestures and physical iPhone interaction remain manual checks.")
                result = 0
            } catch { print("FAIL: sent-history UI check: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
