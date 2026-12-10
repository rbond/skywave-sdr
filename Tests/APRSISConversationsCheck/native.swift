import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class ConversationUIWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var callsign = ""
    var packets: [APRSISOutboundPacket] = []
    func start(host: String, port: UInt16) {}
    func login(configuration: APRSISConfiguration, version: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        callsign = configuration.callsign; completion(nil)
    }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        callsign = configuration.callsign; completion(nil)
    }
    func updateSubscription(_ subscription: APRSISSubscription, completion: @escaping @MainActor @Sendable (String?) -> Void) { completion(nil) }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        packets.append(packet); completion(.success(()))
    }
    func cancel() {}
    func line(_ text: String) { onEvent?(.bytes(Data((text + "\r\n").utf8))) }
    func connect(verified: Bool) { onEvent?(.ready); line("# aprsc QA"); line("# logresp \(callsign) \(verified ? "verified" : "unverified"), server QA") }
}

@_cdecl("aprs_is_conversations_ui_check_main") func aprsISConversationsUICheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false, result: Int32 = 1
        Task { @MainActor in
            defer { finished = true }
            do {
                var checks = 0
                func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); checks += 1 }
                let folder = URL(fileURLWithPath: ".build/aprs-is-conversations-check", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let suite = "APRSISConversationUIQA." + UUID().uuidString, prefs = UserDefaults(suiteName: suite)!
                defer { prefs.removePersistentDomain(forName: suite) }
                let local = "N0UI-IS", peer = "N0PEER-7"
                let library = APRSMessageLibrary(preferences: prefs)
                let wire = ConversationUIWire(), session = APRSISSession(transportFactory: { wire }, automaticMonitoring: false, minimumPacketInterval: .zero)
                let transmitter = APRSISTransmitController(session: session, preferences: prefs, namespace: "conversation-ui", allowed: { true })
                let inbox = APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "conversation-ui.inbox")
                let config = APRSISConfiguration(callsign: local, subscription: .init(callsigns: [peer]), accessMode: .transmit)
                try session.start(configuration: config, version: "UI-QA", passcode: APRSISPasscode("12345")); wire.connect(verified: true)
                check(transmitter.ready, "The isolated UI fixture has an explicitly verified fake sender")
                for text in ["Personal APRS-IS message one", "Another message in the same exact peer thread"] {
                    let packet = APRSPacket(tnc2: "\(peer)>APRS,TCPIP*::\(local.padding(toLength: 9, withPad: " ", startingAt: 0)):\(text){42")!
                        .received(on: .init(kind: .aprsIS))
                    inbox.receive(packet, localCallsign: local, path: "", acknowledge: false, send: nil)
                }
                let review = try transmitter.prepareMessage(to: peer, text: "Reviewed reply awaiting acknowledgement")
                _ = try transmitter.confirmSend(review)
                let submissionDeadline = Date().addingTimeInterval(2)
                while transmitter.records.first?.delivery == .pending && Date() < submissionDeadline {
                    try await Task.sleep(for: .milliseconds(5))
                }
                check(wire.packets.count == 1 && transmitter.records.first?.delivery == .awaitingAcknowledgement,
                      "A fixture confirmation reaches only the fake Internet writer")
                check(APRSISMessageDraftValidation.problem(transmitter: transmitter, recipient: "N0PEER-I", text: "Alphabetic SSID draft") == nil,
                      "Shared APRS-IS fields preserve alphabetic SSIDs without RF contact normalization")
                check(APRSISMessageDraftValidation.problem(transmitter: transmitter, recipient: "ALL", text: "Group") != nil,
                      "The common draft fields do not authorize APRS-IS group messages")
                check(APRSISMessageDraftValidation.problem(transmitter: transmitter, recipient: peer, text: "?APRS?") != nil,
                      "The common draft fields retain the APRS-IS query restriction")
                check(APRSISMessageDraftValidation.problem(transmitter: transmitter, recipient: peer, text: String(repeating: "x", count: 68)) != nil,
                      "The common draft fields retain the 67-byte APRS limit")
                check(wire.packets.count == 1 && transmitter.records.count == 1,
                      "Validation is presentation-only and never creates a reviewed or queued send")
                let thread = APRSISConversationProjection.conversations(localCallsign: local, incoming: inbox.records, outgoing: transmitter.records).first!
                check(transmitter.conversations.unreadCount(in: thread) == 2, "The fixture has two personal unread messages")
                @MainActor func capture(_ host: NSView, _ name: String) throws {
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let data = bitmap.representation(using: .png, properties: [:])!
                    try data.write(to: folder.appendingPathComponent(name + ".png"))
                    check(data.count > 5_000, "\(name) contains rendered controls")
                }
                @MainActor func render<V: View>(_ view: V, _ name: String, dark: Bool = false, large: Bool = false, openThread: Bool = false, width: CGFloat = 320, height: CGFloat? = nil) async throws {
                    let viewportHeight: CGFloat = height ?? (large ? 2_400 : 1_900)
                    let host = NSHostingView(rootView: view.padding(12).environment(\.colorScheme, dark ? .dark : .light)
                        .environment(\.dynamicTypeSize, large ? .accessibility3 : .large)
                        .frame(width: width, height: viewportHeight, alignment: .topLeading)
                        .background(dark ? Color.black : Color.white))
                    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: viewportHeight), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0; window.orderFront(nil)
                    defer {
                        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel); sheet.orderOut(nil) }
                        window.contentView = nil; window.close()
                    }
                    try await Task.sleep(for: .milliseconds(350)); host.layoutSubtreeIfNeeded()
                    check(host.bounds.width == width, "\(name) keeps its intended viewport")
                    try capture(host, name)
                    if openThread {
                        // Fixed native 320-point fixture: the sole conversation row is
                        // visible at y424...519 in the common-layout snapshot. Exercise its actual
                        // plain SwiftUI Button rather than calling the read-marker API.
                        let point = NSPoint(x: 130, y: host.isFlipped ? 480 : host.bounds.height - 480)
                        let location = host.convert(point, to: nil)
                        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            let event = NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                            window.sendEvent(event)
                        }
                        try await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
                        check(transmitter.conversations.unreadCount(in: thread) == 0,
                              "Opening the rendered conversation row marks its incoming messages read")
                        try capture(host, name + "-selected")
                    }
                }
                try await render(APRSISMessagesView(transmitter: transmitter, inbox: inbox, localCallsign: local, library: library), "threads-320-light")
                try await render(APRSISMessagesView(transmitter: transmitter, inbox: inbox, localCallsign: local, library: library), "threads-320-dark-accessibility", dark: true, large: true)
                check(transmitter.conversations.unreadCount(in: thread) == 2,
                      "Opening/rendering the conversation list does not mark unopened threads read")
                try await render(APRSISMessagesView(transmitter: transmitter, inbox: inbox, localCallsign: local, library: library),
                    "threads-320-open", openThread: true)
                transmitter.conversations.resetReadStatus()
                try await render(APRSISMessagesView(transmitter: transmitter, inbox: inbox, localCallsign: local, library: library),
                    "threads-320-dark-accessibility-open", dark: true, large: true, openThread: true)
                let roWire = ConversationUIWire(), roSession = APRSISSession(transportFactory: { roWire }, automaticMonitoring: false)
                let readOnly = APRSISTransmitController(session: roSession, preferences: prefs, namespace: "conversation-ro-ui", allowed: { true })
                try roSession.start(configuration: .init(callsign: local, subscription: .init(callsigns: [peer])), version: "UI-QA")
                roWire.connect(verified: false)
                try await render(APRSISMessagesView(transmitter: readOnly, inbox: inbox, localCallsign: local, library: library), "threads-320-receive-only")
                check(!readOnly.ready && roWire.packets.isEmpty, "Receive-only conversation rendering cannot send")
                check(APRSISMessageDraftValidation.problem(transmitter: readOnly, recipient: peer, text: "Valid message") != nil,
                      "Common compose review remains unavailable on Receive Only")
                roSession.stop()
                try roSession.start(configuration: config, version: "UI-QA", passcode: APRSISPasscode("12345")); roWire.connect(verified: false)
                try await render(APRSISMessagesView(transmitter: readOnly, inbox: inbox, localCallsign: local, library: library), "threads-320-passcode-rejected", dark: true)
                check(roSession.authenticationStatus == .passcodeRejected && roWire.packets.isEmpty,
                      "Rejected access retains readable threads without enabling sends")
                let alphaReview = try transmitter.prepareMessage(to: "N0PEER-I", text: "Frozen common Internet review")
                check(transmitter.reviewProblem(alphaReview) == nil, "The common review uses the controller's valid frozen review")
                try await render(APRSISMessageReviewScreen(transmitter: transmitter, review: alphaReview,
                    onSubmitted: { preconditionFailure("Rendering a review cannot submit it") },
                    onCancelled: {}, onEdit: {}, onFailure: { _ in }), "internet-common-review-light", width: 540, height: 680)
                for _ in 0..<20 where transmitter.reviewProblem(alphaReview) == nil { try await Task.sleep(for: .milliseconds(25)) }
                check(transmitter.reviewProblem(alphaReview) != nil && wire.packets.count == 1,
                      "Closing the common review cancels only its unused review and never sends")
                check(prefs.object(forKey: APRSMessageLibrary.storageKey) == nil,
                      "Rendering shared Contacts and Quick Message aids does not write the isolated library")
                check(wire.packets.count == 1 && !transmitter.automaticAcknowledgements && inbox.records.count == 2,
                      "UI browsing does not add writes, ACK opt-in or receive records")
                transmitter.cancelAll(reason: "UI check complete"); session.stop(); roSession.stop()
                print("PASS: \(checks) native APRS-IS conversation UI assertions; 320-point light/dark/accessibility lists, native thread open/read, common inline compose and frozen review, readable RO/rejected states and unchanged send count from browsing. Fake transport only; physical iPhone gestures/keyboard/VoiceOver remain manual checks.")
                result = 0
            } catch { print("FAIL: APRS-IS conversation UI: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
