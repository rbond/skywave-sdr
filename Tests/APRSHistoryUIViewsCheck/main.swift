import AppKit
import Foundation
import SwiftUI
@testable import SkywaveSDR

@_cdecl("aprs_history_ui_check_main") func aprsHistoryUICheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory); NSApp.finishLaunching()
        var finished = false
        var result: Int32 = 1
        Task { @MainActor in
            defer { finished = true }
            do {
                var checks = 0
                @MainActor func check(_ value: @autoclosure () -> Bool, _ message: String) {
                    guard value() else { fatalError(message) }
                    checks += 1
                }
                let output = URL(fileURLWithPath: ".build/aprs-history-ui-check", isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                let suite = "APRSHistoryUIQA.\(UUID())", preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                let inbox = APRSMessageInbox(historyURL: nil, preferences: preferences)
                let tools = APRSLocalToolsStore(origin: .aprsIS, inbox: inbox, preferences: preferences,
                    observesLifecycle: false, notify: { _, _ in }, requestNotifications: { false }, storageNamespace: "history-ui-qa")
                let date = Date.now
                tools.beginSession()
                for index in 0..<120 {
                    let packet = APRSPacket(tnc2: "N\(index)QA>APRS:>History packet \(index), synthetic offline fixture", time: date.addingTimeInterval(Double(index)))!
                        .received(on: .init(kind: .aprsIS))
                    tools.receive(packet)
                }
                tools.endSession()
                check(tools.history.recent.count == 120 && tools.history.stations.count == 120,
                      "The overflowing history fixture uses actual retained Internet packets")

                @MainActor func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
                @MainActor func capture(_ host: NSView, _ name: String) throws {
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let data = bitmap.representation(using: .png, properties: [:])!
                    try data.write(to: output.appendingPathComponent(name + ".png"))
                    check(data.count > 4_000, "\(name) contains rendered native controls")
                }
                let host = NSHostingView(rootView: NavigationStack {
                    APRSDirectHistoryView(link: tools)
                        .navigationTitle("APRS-IS History")
                }.defaultAppStorage(preferences)
                    .environment(\.colorScheme, .light).background(Color.white))
                let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 660, height: 620),
                    styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host
                window.appearance = NSAppearance(named: .aqua)
                window.alphaValue = 0.01; window.makeKeyAndOrderFront(nil)
                defer { window.contentView = nil; window.close() }
                try await Task.sleep(for: .milliseconds(450))
                window.setContentSize(.init(width: 660, height: 620)); host.layoutSubtreeIfNeeded()
                check(host.bounds.size == CGSize(width: 660, height: 620), "History retains its actual Mac sheet viewport")
                try capture(host, "history-top")
                let scrolls = descendants(host).compactMap { $0 as? NSScrollView }
                guard let scroll = scrolls.first(where: { ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 100 }),
                      let document = scroll.documentView else { fatalError("History must have a native scrolling viewport with overflowing saved packets") }
                check(document.bounds.width <= scroll.contentView.bounds.width + 1,
                      "History uses one vertically scrollable column without horizontal clipping")
                let start = scroll.contentView.bounds.origin
                document.scroll(NSPoint(x: 0, y: document.isFlipped ? document.bounds.height : 0))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for: .milliseconds(150)); host.layoutSubtreeIfNeeded()
                check(scroll.contentView.bounds.origin != start, "Saved packet history actually scrolls to later rows")
                try capture(host, "history-bottom")
                document.scroll(NSPoint(x: 0, y: document.isFlipped ? 0 : document.bounds.height))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for: .milliseconds(150)); host.layoutSubtreeIfNeeded()
                @MainActor func press(_ title: String) {
                    // Fixed 660x620 regression viewport; these points are inside the visible
                    // production buttons in history-top.png. Send real local window events:
                    // default SwiftUI buttons are drawn views, not AppKit NSButton instances.
                    let topY: CGFloat
                    switch title {
                    case "Export Recent Packets…": topY = tools.history.recent.isEmpty ? 189 : 226
                    case "Export Stations as CSV…": topY = tools.history.recent.isEmpty ? 234 : 271
                    default: fatalError("Unexpected test action")
                    }
                    let point = NSPoint(x: 100, y: host.isFlipped ? topY : host.bounds.height - topY)
                    let location = host.convert(point, to: nil)
                    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        let event = NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                        window.sendEvent(event)
                    }
                }
                @MainActor func savePanel() async throws -> NSSavePanel {
                    for _ in 0..<100 {
                        if let panel = window.attachedSheet as? NSSavePanel { return panel }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    fatalError("Export must open a native Save panel")
                }
                press("Export Recent Packets…")
                let packetPanel = try await savePanel()
                check(packetPanel.nameFieldStringValue.hasPrefix("Skywave-APRS-packets"),
                      "Recent Packets opens a real Save panel with the packet filename")
                check(packetPanel.allowedContentTypes.contains(.plainText),
                      "Packet export presents the plain-text save format")
                packetPanel.cancel(nil)
                try await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
                check(window.attachedSheet == nil, "Cancel closes packet export without reopening History")
                press("Export Stations as CSV…")
                let csvPanel = try await savePanel()
                check(csvPanel.nameFieldStringValue.hasPrefix("Skywave-APRS-stations"),
                      "Stations opens a real Save panel with the station filename after a canceled packet export")
                check(csvPanel.allowedContentTypes.contains(.commaSeparatedText),
                      "Station export presents the CSV save format")
                csvPanel.cancel(nil)
                try await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
                check(window.attachedSheet == nil, "Cancel closes CSV export without changing the archive")
                press("Export Recent Packets…")
                let reopened = try await savePanel()
                check(reopened.nameFieldStringValue.hasPrefix("Skywave-APRS-packets")
                      && reopened.allowedContentTypes.contains(.plainText),
                      "Export can reopen and switch back from CSV to packet format")
                reopened.cancel(nil)
                try await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
                check(tools.history.stations.count == 120 && tools.history.recent.count == 120,
                      "Scrolling, opening both exports and cancellation preserve every retained station and packet")
                try capture(host, "history-after-exports")
                tools.clearSavedHistory()
                try await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
                press("Export Recent Packets…")
                try await Task.sleep(for: .milliseconds(200))
                check(window.attachedSheet == nil, "Empty history disables packet export")
                press("Export Stations as CSV…")
                try await Task.sleep(for: .milliseconds(200))
                check(window.attachedSheet == nil, "Empty history disables station export")
                try capture(host, "history-empty")
                print("PASS: \(checks) native APRS history UI assertions; overflowing vertical scrolling, native mouse-triggered packet/CSV Save panels with correct filenames/types, cancellation/reopening and empty-history actions. Only synthetic retained data; no export files, radios, Internet connections or transmit routes used. Actual save writes/snapshot stability and native iPhone export remain manual checks.")
                result = 0
            } catch { print("FAIL: APRS history UI validation: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
