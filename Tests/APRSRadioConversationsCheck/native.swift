import AppKit
import SwiftUI
@testable import SkywaveSDR

@_cdecl("aprs_radio_conversations_ui_check_main") func aprsRadioConversationsUICheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false, result: Int32 = 1
        Task { @MainActor in
            defer { finished = true }
            do {
                var checks = 0
                func check(_ value: @autoclosure () -> Bool, _ detail: String) { precondition(value(), detail); checks += 1 }
                let directory = URL(fileURLWithPath: ".build/aprs-radio-conversations-check", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let suite = "RadioConversationUIQA." + UUID().uuidString, preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                let radio = UUID(), local = "N0SELF-7", peer = "N0PEER-9"
                let scope = APRSRadioConversationScope.radtel(radio)
                let inbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "radtel-ui.messages")
                for text in ["Personal radio message one", "Another message in the same exact peer thread"] {
                    let packet = APRSPacket(tnc2: "\(peer)>APRS::\(local.padding(toLength: 9, withPad: " ", startingAt: 0)):\(text){42")!
                        .received(on: .init(kind: .radtelUSB, radioID: radio))
                    inbox.receive(packet, localCallsign: local, path: "", acknowledge: false, send: nil)
                }
                let bulletin = APRSPacket(tnc2: "\(peer)>APRS::BLN1     :Local bulletin")!.received(on: .init(kind: .radtelUSB, radioID: radio))
                inbox.receive(bulletin, localCallsign: local, path: "", acknowledge: false, send: nil)
                let queued = APRSMessageRecord(id: UUID(), time: .now, lastHeard: .now, source: local, addressee: peer,
                    text: "Reviewed message waiting for its first submission", identifier: "24", kind: .text,
                    direction: .sent, delivery: .waiting, attempts: 0, copies: 1,
                    transmitRoute: .init(via: .init(kind: .radtelUSB, radioID: radio), callsign: local, path: "WIDE2-1"), detail: "Waiting for the original sender.")
                let records = [queued] + inbox.records
                let thread = APRSRadioConversationProjection.conversations(records: records, localCallsign: local, scope: scope).first!
                check(inbox.conversations.unreadCount(in: thread) == 2, "The production inbox owns two unread fixture message IDs")
                var replies = 0, cancellations = 0
                @MainActor func render(_ name: String, dark: Bool = false, large: Bool = false, selected: Bool = false,
                                       readOnly: Bool = false, hasStation: Bool = true) async throws {
                    let view = APRSRadioConversationsView(records: records, readStatus: inbox.conversations,
                        localCallsign: hasStation ? local : nil, scope: scope, initialPeer: selected ? peer : "",
                        reply: readOnly ? nil : { _ in replies += 1 }, cancel: readOnly ? nil : { _ in cancellations += 1 })
                    let host = NSHostingView(rootView: view.padding(12).environment(\.colorScheme, dark ? .dark : .light)
                        .environment(\.dynamicTypeSize, large ? .accessibility3 : .large)
                        .frame(width: 320, height: large ? 1_600 : 1_100, alignment: .topLeading)
                        .background(dark ? Color.black : Color.white))
                    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 320, height: large ? 1_600 : 1_100), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0; window.orderFront(nil)
                    defer { window.contentView = nil; window.close() }
                    try await Task.sleep(for: .milliseconds(300)); host.layoutSubtreeIfNeeded()
                    check(host.bounds.width == 320, "\(name) preserves the narrow viewport")
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let data = bitmap.representation(using: .png, properties: [:])!
                    try data.write(to: directory.appendingPathComponent(name + ".png"))
                    check(data.count > 5_000, "\(name) contains rendered production conversation controls")
                    if selected { check(inbox.conversations.unreadCount(in: thread) == 0, "Opening the selected production thread marks it read") }
                }
                try await render("radio-threads-320-light")
                try await render("radio-threads-320-dark-accessibility", dark: true, large: true)
                check(inbox.conversations.unreadCount(in: thread) == 2, "Browsing the thread list leaves unopened messages unread")
                try await render("radio-thread-320-light", selected: true)
                inbox.conversations.resetReadStatus()
                try await render("radio-thread-320-dark-accessibility", dark: true, large: true, selected: true)
                try await render("radio-thread-320-receive-only", selected: true, readOnly: true)
                try await render("radio-threads-320-no-station", readOnly: true, hasStation: false)
                let otherInbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "other-radio-ui.messages")
                check(otherInbox.conversations.unreadCount(in: thread) == 2, "Another inbox never inherits these read markers")
                let reopened = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "radtel-ui.messages")
                check(reopened.conversations.unreadCount(in: thread) == 0, "The production inbox restores its own read namespace")
                check(replies == 0 && cancellations == 0 && !inbox.hasPending && inbox.acknowledgementStatus.isEmpty,
                      "Rendering/browsing never calls a composer, sender, cancel route or automatic ACK")
                print("PASS: \(checks) native RF conversation UI assertions; 320-point light/dark/accessibility lists and threads, queued delivery, receive-only/no-station states and production per-inbox read persistence. No transport or actual send. Physical iPhone gestures/keyboard/VoiceOver remain manual checks.")
                result = 0
            } catch { print("FAIL: RF conversation UI: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
