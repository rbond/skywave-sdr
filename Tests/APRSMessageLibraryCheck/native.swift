import AppKit
import SwiftUI
@testable import SkywaveSDR

@_cdecl("aprs_message_library_check_main") func aprsMessageLibraryCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = 0
                func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
                func wait(_ predicate: () -> Bool) async throws {
                    for _ in 0..<300 { if predicate() { return }; try await Task.sleep(for: .milliseconds(10)) }
                    preconditionFailure("Message library integration timed out")
                }
                let suite = "APRSMessageLibraryQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
                defer { prefs.removePersistentDomain(forName: suite) }
                let library = APRSMessageLibrary(preferences: prefs)
                let radio = PacketRadio(); radio.usesAdapterStatus = false
                let link = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false,
                    setupSettle: .zero, setupTimeout: .milliseconds(100))
                link.callsign = "N0USER-1"; link.path = ""
                link.connect(.init(id: radio.id, name: "TH-D74 QA"), allowTransmit: false)
                try await wait { link.radioConnected }
                await link.packetSetup.read()
                link.setBeaconAccess(true)
                check(link.beaconBlocker == nil, "Simulated connection is verified and transmit enabled")
                let commands = radio.commands, exits = radio.exits
                let incoming = try APRSOutboundPacket.message(from: "N0PEER-9", to: link.callsign, path: "",
                    text: "Reply navigation fixture", identifier: "R1")
                radio.onEvent?(.bytes(KISSFrame.data(incoming.ax25)))
                check(link.inbox.records.contains { $0.direction == .received && $0.source == "N0PEER-9" },
                      "The message render includes a real received row and Reply action without radio writes")
                let contact = try library.saveContact(name: "Trail team", callsign: "N0PEER-7", favorite: true)
                let quick = try library.saveQuickMessage(title: "Meet at trailhead", text: "Meet at the trailhead.")
                let frozen = try APRSMessageDraft(recipient: contact.callsign, text: quick.text)
                _ = try library.saveContact(id: contact.id, name: "Trail team", callsign: "N0PEER-9", favorite: true)
                _ = try library.saveQuickMessage(id: quick.id, title: quick.title, text: "New draft text.")
                check(frozen.recipient == "N0PEER-7" && frozen.text == "Meet at the trailhead.", "Reviewed draft does not follow later library edits")
                @MainActor func render<V: View>(_ view: V, _ name: String, width: CGFloat = 640, height: CGFloat = 640) async throws {
                    let host = NSHostingView(rootView: view.defaultAppStorage(prefs))
                    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0; window.orderFront(nil)
                    try await Task.sleep(for: .milliseconds(350))
                    window.setContentSize(.init(width: width, height: height)); host.layoutSubtreeIfNeeded()
                    check(host.bounds.width == width && host.bounds.height == height, "\(name) preserves window dimensions")
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/message-library-check/\(name).png"))
                    window.contentView = nil; window.close()
                }
                try await render(APRSMessageLibraryView(library: library), "contacts")
                try await render(APRSMessageLibraryView(library: library, tab: .quickMessages), "quick-messages")
                try await render(APRSContactEditor(library: library, contact: library.contacts.first), "edit-contact", width: 500, height: 380)
                try await render(APRSContactEditor(library: library, initialCallsign: "N0NEW-7"), "new-contact", width: 500, height: 380)
                try await render(APRSQuickMessageEditor(library: library, message: library.quickMessages.first), "edit-quick", width: 500, height: 440)
                try await render(APRSQuickMessageEditor(library: library, initialText: frozen.text), "new-quick", width: 500, height: 440)
                try await render(APRSDirectMessagesView(link: link, recipient: .constant("N0PEER-9"), library: library)
                    .formStyle(.grouped), "bluetooth-messages", height: 720)
                try await render(APRSMessageAidsView(library: library, recipient: .constant("N0PEER-9"), text: .constant("My existing draft."))
                    .padding(), "draft-aids", width: 520, height: 200)
                try await render(APRSMessageAidsView(library: library, recipient: .constant("N0PEER-9"), text: .constant(""), mode: .filter)
                    .padding(), "receive-only-aids", width: 520, height: 200)
                check(radio.commands == commands && radio.exits == exits && radio.dataPackets == 0,
                    "CRUD, frozen draft creation and all library views neither change radio settings nor send data, even with transmit enabled")
                // This is an explicit submission to the simulated transport. Rendering
                // does not click or test the SwiftUI review/confirmation interactions.
                try link.sendMessage(to: frozen.recipient, text: frozen.text)
                try await wait { radio.dataPackets == 1 }
                var decoder = KISSStreamDecoder()
                let frames = decoder.append(radio.dataFrames[0])
                check(frames.count == 1 && frames[0].command == 0, "One explicit send produces one KISS data frame")
                let packet = APRSPacket(ax25: frames[0].payload, time: .now)!
                let sent = APRSMessage.parse(packet)!
                check(sent.addressee == frozen.recipient && sent.text == frozen.text && packet.source == "N0USER-1",
                    "Existing sender encodes the frozen recipient/body and station exactly")
                check(!packet.body.contains("Trail team") && !packet.body.contains(quick.title), "Local labels/titles never enter the transmitted packet")
                try library.deleteContact(contact.id); try library.deleteQuickMessage(quick.id)
                link.stop()
                try await Task.sleep(for: .milliseconds(50))
                check(radio.dataPackets == 1 && !link.running, "Library deletion and connection cleanup create no additional transmissions")
                print("PASS: \(checks) native message-library assertions; Mac layouts, no-radio-write browsing/CRUD, frozen draft and exact simulated KISS submission. No physical radio or RF; UI interactions require manual validation.")
                finished = true
            } catch { preconditionFailure("Message library integration failed: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
