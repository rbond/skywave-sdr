import AppKit
import Foundation
import SwiftUI
import Vision
@testable import SkywaveSDR

enum FixtureCapitalization { case characters }
extension View {
    func textInputAutocapitalization(_ value: FixtureCapitalization) -> some View { self }
}

@MainActor private final class FixturePhoneWire: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    var frames: [[UInt8]] = []
    func connect() { onEvent?(.opened) }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) { frames.append(bytes); completion(true) }
    func disconnect(completion: @escaping () -> Void) { completion() }
}

// Test-only injection of the existing wall-clock review timestamp.
extension APRSDirectMessageReview {
    init(link: BBLinkAPRSSession, recipient: String, text: String, reviewedAt: Date, submit: @escaping () -> Void) {
        self.link = link; self.recipient = recipient; self.text = text; self.submit = submit
        _created = State(initialValue: reviewedAt)
    }
}

@_cdecl("aprs_phone_messages_layout_check_main") func aprsPhoneMessagesLayoutCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false, result: Int32 = 1
        Task { @MainActor in
            defer { finished = true }
            do {
                var checks = 0
                func check(_ value: @autoclosure () -> Bool, _ label: String) { precondition(value(), label); checks += 1 }
                func wait(_ label: String, until condition: () -> Bool) async throws {
                    for _ in 0..<800 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
                    preconditionFailure(label)
                }
                let suite = "PhoneMessageLayoutQA." + UUID().uuidString, prefs = UserDefaults(suiteName: suite)!
                defer { prefs.removePersistentDomain(forName: suite) }
                let directory = URL(fileURLWithPath: ".build/aprs-phone-messages-layout-check", isDirectory: true)
                var submitted = 0, prepared = 0, cancelled = 0
                func normalized(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
                @MainActor func render<V: View>(_ content: V, name: String, width: CGFloat = 320,
                    height: CGFloat = 1_950, large: Bool = false, page: Bool = true, ocr: Bool = true,
                    update: (() -> Void)? = nil) async throws -> String {
                    let host = NSHostingView(rootView: content.environment(\.colorScheme, large ? .dark : .light)
                        .environment(\.dynamicTypeSize, large ? .accessibility3 : .large)
                        .frame(width: width, height: height, alignment: .topLeading)
                        .background(large ? Color.black : Color.white))
                    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0; window.orderFront(nil)
                    defer { window.contentView = nil; window.close() }
                    try await Task.sleep(for: .milliseconds(300)); update?()
                    try await Task.sleep(for: .milliseconds(150)); host.layoutSubtreeIfNeeded()
                    check(host.bounds.width == width, "\(name) retains its viewport width")
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let data = bitmap.representation(using: .png, properties: [:])!
                    try data.write(to: directory.appendingPathComponent(name + ".png"))
                    check(data.count > 5_000, "\(name) has native rendered content")
                    if !ocr { return "" }
                    let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
                    try VNImageRequestHandler(cgImage: bitmap.cgImage!, options: [:]).perform([request])
                    let rows = request.results ?? []
                    let text = rows.map { normalized($0.topCandidates(1).first?.string ?? "") }.joined()
                    if page {
                        var positions: [CGFloat] = []
                        for heading in ["connectionandstation", "conversations", "compose", "connectionspecificsettings"] {
                            let row = rows.filter { normalized($0.topCandidates(1).first?.string ?? "").contains(heading) }
                                .max { $0.boundingBox.midY < $1.boundingBox.midY }
                            check(row != nil, "\(name) displays \(heading)")
                            positions.append(row!.boundingBox.midY)
                        }
                        check(zip(positions, positions.dropFirst()).allSatisfy { $0.0 > $0.1 }, "\(name) uses the shared section order")
                        check(text.contains("reviewmessage") && !text.contains("sendmessage"), "\(name) presents Review before Send")
                    }
                    return text
                }

                let bluetoothWire = PacketRadio()
                let bluetooth = BBLinkAPRSSession(transport: bluetoothWire, preferences: prefs, startTimers: false,
                    setupSettle: .zero, setupTimeout: .milliseconds(100))
                bluetooth.callsign = "N0LAY-7"; bluetooth.path = "WIDE1-1"
                bluetooth.connect(.init(id: bluetoothWire.id, name: "Fixture Kenwood"), allowTransmit: true)
                try await wait("Fake Bluetooth ready") { bluetooth.radioConnected }
                check(bluetooth.beaconBlocker == nil && bluetoothWire.dataPackets == 0, "Reviewed Bluetooth route is ready without a data packet")
                let readyReview = APRSDirectMessageReview(link: bluetooth, recipient: "N0PEER-9", text: "Frozen Bluetooth review", submit: { submitted += 1 })
                let readyText = try await render(readyReview, name: "bluetooth-review-ready", width: 560, height: 760, page: false)
                check(readyText.contains("frozenbluetoothreview") && readyText.contains("onesubmissionattempt") && readyText.contains("sendmessage"),
                    "Actual Bluetooth review retains frozen text, single-attempt policy and explicit Send")
                let staleText = try await render(readyReview, name: "bluetooth-review-route-changed", width: 560, height: 760, page: false,
                    update: { bluetooth.callsign = "N0LAY-8" })
                check(staleText.contains("sendingroutechanged"), "Changing station invalidates the actual installed Bluetooth review")
                let expired = APRSDirectMessageReview(link: bluetooth, recipient: "N0PEER-9", text: "Expired Bluetooth review",
                    reviewedAt: .now.addingTimeInterval(-61), submit: { submitted += 1 })
                let expiredText = try await render(expired, name: "bluetooth-review-expired", width: 560, height: 760, page: false)
                check(expiredText.contains("reviewexpired"), "Existing Bluetooth wall-clock expiry is preserved in the common review")
                let backgroundText = try await render(APRSDirectMessageReview(link: bluetooth, recipient: "N0PEER-9", text: "Background review", submit: { submitted += 1 }),
                    name: "bluetooth-review-background", width: 560, height: 760, page: false, update: { bluetooth.setForeground(false) })
                check(backgroundText.contains("returntoskywave"), "Foreground loss remains a Bluetooth review blocker")
                check(bluetoothWire.dataPackets == 0 && !bluetooth.automaticAcknowledgements, "Review rendering and invalidation do not submit or arm ACKs")
                bluetooth.stop()

                let hub = FerriteRadioHub(defaults: prefs), wire = FixturePhoneWire()
                let endpoint = RadioEndpoint(id: "ble:" + UUID().uuidString, kind: .bluetoothLE, label: "Fixture Radtel")
                let radio = try hub.registry.identify(endpoint: endpoint, driver: .ferrite, identity: "7172737475767778797a7b7c", name: "Fixture Radtel", evidence: .reportedHardware)
                var foreground = true
                let receiver = RadtelAPRS(radioID: radio, hub: hub, preferences: prefs,
                    usbProvider: .init(available: { _ in false }, make: { _, _ in fatalError("USB unavailable in phone fixture") }),
                    makeBluetooth: { _ in wire }, isForeground: { foreground }, requiresForegroundTransmit: true)
                receiver.beaconDraft.callsign = "N0LAY-7"; receiver.beaconDraft.path = "WIDE1-1"
                receiver.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: false, allowMessageTransmit: true)
                try await wait("Fake Radtel ready") { receiver.connected }
                let phone = RadtelPhoneMessagesView(receiver: receiver, recipient: .constant("N0PEER-9"))
                let frozen = RadtelPhoneMessagesView.Review(draft: try .init(recipient: "N0PEER-9", text: "Frozen phone message"),
                    station: receiver.beaconDraft.callsign, path: receiver.beaconDraft.path, route: receiver.transmitRoute,
                    connection: receiver.connectionID, access: receiver.messageAccessID)
                check(phone.reviewProblem(frozen) == nil, "Phone review accepts its exact current connection, route, station and access")
                let phoneText = try await render(phone, name: "radtel-phone-320")
                check(phoneText.contains("fourattempts"), "Phone header retains its four-attempt policy")
                _ = try await render(phone, name: "radtel-phone-320-accessibility", large: true, page: false, ocr: false)
                receiver.setMessageAccess(false)
                check(phone.reviewProblem(frozen) != nil, "Phone review is invalidated when transmit access changes")
                receiver.setMessageAccess(true); receiver.beaconDraft.callsign = "N0LAY-8"
                check(phone.reviewProblem(frozen) != nil, "Phone review cannot move to an edited station")
                foreground = false; receiver.setForeground(false)
                check(receiver.messageSender() == nil && phone.reviewProblem(frozen) != nil && wire.frames.isEmpty,
                    "Phone background policy still disables reviewed sending without writing a packet")
                await receiver.stopAndWait()

                let model = RemoteAPRSModel(), context = UUID()
                let setup = APRSSetupSummary(callsign: "N0LAY-7", path: "WIDE1-1", transport: "Through Mac → Radtel USB", connected: true, transmitAccess: "Messages enabled")
                let state = RemoteAPRSState(revision: 1, receiver: "Radtel USB · Through Mac", status: "Receiving", connected: true,
                    callsign: "N0LAY-7", path: "WIDE1-1", beaconBlocker: nil, stations: [], packets: [], origin: "radtel",
                    radtel: .init(context: context, radioID: radio, connectionID: UUID(), setup: setup, messageBlocker: nil, messages: []))
                model.setConversationScope("fixture-mac-account"); model.accept(state)
                let remote = RemoteAPRSMessagesView(model: model, prepare: { _, _ in prepared += 1 }, send: { submitted += 1 }, cancel: { _ in cancelled += 1 })
                let remoteText = try await render(remote, name: "through-mac-320")
                check(remoteText.contains("fourattempts"), "Through Mac header retains the Mac radio's retry policy")
                _ = try await render(remote, name: "through-mac-320-accessibility", large: true, page: false, ocr: false)
                let id = UUID(), token = UUID()
                let preview = RemoteRadtelMessagePreview(id: id, token: token, context: context, station: state.callsign,
                    path: state.path, recipient: "N0PEER-9", text: "Frozen relay message", expiresAt: .now.addingTimeInterval(60),
                    route: .init(via: .init(kind: .radtelUSB, radioID: radio), callsign: state.callsign, path: state.path))
                model.beginMessage(id)
                check(model.acceptMessagePreview(preview) && remote.reviewProblem(preview) == nil, "Through Mac accepts only its current reviewed token/context")
                check(model.confirmMessage() == token && model.confirmMessage() == nil && remote.reviewProblem(preview) != nil,
                    "Through Mac consumes a review once, with no replay after Send")
                let expiredID = UUID()
                let expiredPreview = RemoteRadtelMessagePreview(id: expiredID, token: UUID(), context: context, station: state.callsign,
                    path: state.path, recipient: "N0PEER-9", text: "Expired relay message", expiresAt: .now.addingTimeInterval(-1))
                model.beginMessage(expiredID); check(model.acceptMessagePreview(expiredPreview), "Expired test preview reaches the existing view guard")
                check(remote.reviewProblem(expiredPreview) != nil && model.confirmMessage() == nil, "Expired relay review cannot be confirmed")
                model.cancelReview(); check(remote.reviewProblem(preview) != nil, "Cancelling the relay review invalidates its old token")
                check(submitted == 0 && prepared == 0 && cancelled == 0 && wire.frames.isEmpty && bluetoothWire.dataPackets == 0,
                    "Layout/review checks never invoke a send, prepare, retry cancellation or radio write")
                print("PASS: \(checks) phone/Bluetooth shared Messages assertions; exact production adapters, narrow normal section order and dark/accessibility renders, Bluetooth frozen review/route/foreground/expiry, phone access/station/background guards and relay token single use/expiry. Fake transports only; physical iPhone keyboard/touch/VoiceOver and Send gestures remain manual.")
                result = 0
            } catch { print("FAIL: phone/Bluetooth Messages: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
