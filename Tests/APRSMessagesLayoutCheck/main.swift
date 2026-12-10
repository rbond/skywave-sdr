import AppKit
import Foundation
import SwiftUI
import Vision
@testable import SkywaveSDR

@MainActor private final class LayoutBluetooth: BBLinkTransport {
    var onEvent: ((BBLinkTransportEvent) -> Void)?
    var writes = 0
    func scan() {}
    func connect(_ id: UUID) {}
    func setForeground(_ value: Bool) {}
    func disconnect(completion: @escaping () -> Void) { completion() }
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        writes += 1; completion(.success(()))
    }
}

@MainActor private final class LayoutInternet: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var writes = 0
    func start(host: String, port: UInt16) {}
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) { completion(nil) }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) { completion(nil) }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) { completion(nil) }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        writes += 1; completion(.success(()))
    }
    func cancel() {}
}

@_cdecl("aprs_messages_layout_check_main") func aprsMessagesLayoutCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false, result: Int32 = 1
        Task { @MainActor in
            defer { finished = true }
            do {
                var checks = 0
                func check(_ value: @autoclosure () -> Bool, _ message: String) {
                    precondition(value(), message); checks += 1
                }
                let suite = "APRSMessagesLayoutQA." + UUID().uuidString
                let preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                let directory = URL(fileURLWithPath: ".build/aprs-messages-layout-check", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let library = APRSMessageLibrary(preferences: preferences)
                let inbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "usb.messages")
                let bluetoothWire = LayoutBluetooth()
                let bluetooth = BBLinkAPRSSession(transport: bluetoothWire, preferences: preferences, startTimers: false)
                bluetooth.callsign = "N0LAY-7"; bluetooth.path = "WIDE1-1"
                let hub = FerriteRadioHub(defaults: preferences)
                let radtel = RadtelAPRS(radioID: UUID(), hub: hub, preferences: preferences,
                    discover: { [] }, isForeground: { true })
                radtel.beaconDraft.callsign = "N0LAY-7"
                let internetWire = LayoutInternet()
                let session = APRSISSession(transportFactory: { internetWire }, automaticMonitoring: false)
                let internet = APRSISTransmitController(session: session, preferences: preferences,
                    namespace: "layout.internet", allowed: { true })
                var fakeSends = 0, fakeReviews = 0
                let route = APRSTransmitRoute(via: .init(kind: .kenwoodUSB), callsign: "N0LAY-7",
                    path: "WIDE1-1", connection: UUID())

                func normalized(_ value: String) -> String {
                    value.lowercased().filter { $0.isLetter || $0.isNumber }
                }
                @MainActor func render<V: View>(_ view: V, name: String, width: CGFloat = 560,
                    height: CGFloat = 1_300, dark: Bool = false, large: Bool = false,
                    page: Bool = true) async throws -> [VNRecognizedTextObservation] {
                    let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light)
                        .environment(\.dynamicTypeSize, large ? .accessibility3 : .large)
                        .frame(width: width, height: height, alignment: .topLeading)
                        .background(dark ? Color.black : Color.white))
                    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height),
                        styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); window.orderFront(nil)
                    defer { window.contentView = nil; window.close() }
                    try await Task.sleep(for: .milliseconds(300))
                    window.setContentSize(.init(width: width, height: height)); host.layoutSubtreeIfNeeded()
                    check(host.bounds.width == width, "\(name) keeps its intended width")
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let data = bitmap.representation(using: .png, properties: [:])!
                    try data.write(to: directory.appendingPathComponent(name + ".png"))
                    check(data.count > 5_000, "\(name) renders native controls")
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
                    try VNImageRequestHandler(cgImage: bitmap.cgImage!, options: [:]).perform([request])
                    let rows = request.results ?? []
                    try rows.map { "\($0.boundingBox.midY): \($0.topCandidates(1).first?.string ?? "")" }
                        .joined(separator: "\n").write(to: directory.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
                    if page {
                        let titles = ["connectionandstation", "conversations", "compose", "connectionspecificsettings"]
                        var positions: [CGFloat] = []
                        for title in titles {
                            guard let row = rows.filter({ normalized($0.topCandidates(1).first?.string ?? "").contains(title) })
                                .max(by: { $0.boundingBox.midY < $1.boundingBox.midY }) else {
                                preconditionFailure("\(name) must display shared section \(title)")
                            }
                            positions.append(row.boundingBox.midY)
                        }
                        check(zip(positions, positions.dropFirst()).allSatisfy { $0.0 > $0.1 },
                              "\(name) uses Connection → Conversations → Compose → Settings")
                        let text = rows.map { normalized($0.topCandidates(1).first?.string ?? "") }.joined()
                        check(text.contains("reviewmessage"), "\(name) offers Review before any Send")
                        check(!text.contains("sendmessage"), "\(name) has no direct Send in its draft page")
                    }
                    return rows
                }

                _ = try await render(ScrollView {
                    APRSMessageView(inbox: inbox, callsign: .constant("N0LAY-7"), path: .constant("WIDE1-1"),
                        source: .kiss, settingsLocked: false, transmitBlocker: nil,
                        send: { _ in fakeSends += 1 }, transmitRoute: route, library: library,
                        conversationScope: .input(.kiss, route: route, kenwoodConnection: true)).padding(12)
                }, name: "kenwood-usb-560")
                _ = try await render(APRSDirectMessagesView(link: bluetooth, recipient: .constant("N0PEER-9"), library: library),
                    name: "kenwood-bluetooth-560")
                _ = try await render(ScrollView { RadtelMessagesView(receiver: radtel, library: library).padding(12) },
                    name: "radtel-usb-560")
                _ = try await render(ScrollView {
                    APRSISMessagesView(transmitter: internet, inbox: inbox, localCallsign: "N0LAY-I", library: library).padding(12)
                }, name: "aprs-is-560")
                _ = try await render(APRSDirectMessagesView(link: bluetooth, recipient: .constant("N0PEER-9"), library: library),
                    name: "kenwood-bluetooth-320", width: 320, dark: true, large: true)
                _ = try await render(ScrollView {
                    APRSMessageView(inbox: inbox, callsign: .constant("N0LAY-7"), path: .constant(""),
                        source: .sdr, settingsLocked: false, transmitBlocker: "Receive only", send: nil, library: library).padding(12)
                }, name: "sdr-readonly-320", width: 320, page: false)

                _ = try await render(ScrollView {
                    APRSMessagesLayout(connection: { Text("Source-owned policy") }, conversations: { Text("No messages") },
                        compose: { APRSMessageComposerFields(recipient: .constant("N0PEER-9"), text: .constant("Draft only"),
                            library: library, canReview: true, review: { fakeReviews += 1 }) }, settings: { Text("Settings remain off") }).padding(12)
                }, name: "common-compose-320", width: 320)
                let review = APRSMessageReviewPage(station: "N0LAY-7", recipient: "N0PEER-9", text: "Frozen review text",
                    routeSummary: "Send via Kenwood USB", path: "WIDE1-1", policy: "Existing four-attempt policy",
                    problem: { nil }, send: { fakeSends += 1 }, cancel: {})
                let reviewRows = try await render(review, name: "common-review-560", height: 760, page: false)
                let reviewText = reviewRows.map { normalized($0.topCandidates(1).first?.string ?? "") }.joined()
                check(reviewText.contains("frozenreviewtext") && reviewText.contains("sendmessage"),
                      "The shared review shows the frozen message and explicit Send")
                let expired = APRSMessageReviewPage(station: "N0LAY-I", recipient: "N0PEER-I", text: "Expired Internet review",
                    routeSummary: "Send via APRS-IS", problem: { "This review expired. Review again." },
                    send: { fakeSends += 1 }, cancel: {})
                let expiredRows = try await render(expired, name: "common-review-expired", height: 760, dark: true, page: false)
                check(expiredRows.contains { normalized($0.topCandidates(1).first?.string ?? "").contains("reviewexpired") },
                      "The shared review surfaces its source's expiry blocker")
                check(fakeSends == 0 && fakeReviews == 0 && bluetoothWire.writes == 0 && internetWire.writes == 0,
                      "Rendering all layouts never reviews, sends or accesses hardware")
                check(!bluetooth.automaticAcknowledgements && !radtel.automaticAcknowledgements && !internet.automaticAcknowledgements,
                      "Opening layouts never enables acknowledgement permission")
                print("PASS: \(checks) native shared Messages layout assertions; actual Mac USB/Bluetooth/Radtel/APRS-IS section order, common draft/review, narrow/read-only rendering and zero send/ACK side effects. Fake services only; physical iPhone/keyboard/VoiceOver and Send gestures remain manual checks.")
                result = 0
            } catch { print("FAIL: shared Messages layout: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
