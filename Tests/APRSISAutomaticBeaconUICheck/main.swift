import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class AutomaticUIWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var call = ""
    var packets: [APRSISOutboundPacket] = []
    func start(host: String, port: UInt16) {}
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) { call = configuration.callsign; completion(nil) }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) { call = configuration.callsign; completion(nil) }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) { completion(nil) }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        packets.append(packet); completion(.success(()))
    }
    func cancel() {}
    func connect() {
        onEvent?(.ready)
        onEvent?(.bytes(Data("# aprsc automatic-UI\r\n".utf8)))
        onEvent?(.bytes(Data("# logresp \(call) verified, server UI-QA\r\n".utf8)))
    }
}
@MainActor private final class AutomaticUIProvider: APRSDevicePositionTracking {
    var starts = 0, stops = 0
    var update: (@MainActor (Result<APRSPositionFix, Error>) -> Void)?
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix, Error>) -> Void) { self.update = update; starts += 1 }
    func stop() { update = nil; stops += 1 }
}
@MainActor private final class AutomaticUIState {
    var date = Date(), instant = ContinuousClock.now
    var problem: String?
    var factories = 0
    func advance(_ seconds: Double) { date.addTimeInterval(seconds); instant = instant.advanced(by: .seconds(seconds)) }
}

@_cdecl("aprs_is_automatic_ui_check_main") func automaticUICheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false, result: Int32 = 1
        Task { @MainActor in
            defer { finished = true }
            do {
                var checks = 0
                func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); checks += 1 }
                let name = "AutomaticBeaconUIQA." + UUID().uuidString, preferences = UserDefaults(suiteName: name)!
                defer { preferences.removePersistentDomain(forName: name) }
                let folder = URL(fileURLWithPath: ".build/aprs-is-automatic-ui-check", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let state = AutomaticUIState(), wire = AutomaticUIWire(), provider = AutomaticUIProvider()
                let session = APRSISSession(transportFactory: { wire }, now: { state.date }, automaticMonitoring: false,
                    minimumPacketInterval: .zero, packetNow: { state.instant })
                let automatic = APRSISAutomaticBeaconing(preferences: preferences, namespace: "automatic-ui", context: {
                    try session.transmitContext()
                }, problem: { session.transmitReady ? state.problem : "Connect with Transmit Ready." },
                   send: { packet, _, context, deadline in try await session.send(packet, context: context, deadline: deadline) },
                   providerFactory: { state.factories += 1; return provider }, now: { state.date }, clock: { state.instant }, timers: false)
                func settle() async { for _ in 0..<100 { await Task.yield() } }
                @MainActor func render<V: View>(_ view: V, _ name: String, width: CGFloat = 320, height: CGFloat = 560,
                                                large: Bool = false, dark: Bool = false) async throws {
                    let host = NSHostingView(rootView: view
                        .environment(\.dynamicTypeSize, large ? .accessibility3 : .large)
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .frame(width: width, height: height, alignment: .topLeading)
                        .background(dark ? Color.black : Color.white))
                    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height),
                        styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); window.orderFront(nil)
                    defer { window.contentView = nil; window.close() }
                    try await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
                    check(host.bounds.size == CGSize(width: width, height: height), "\(name) retains the intended viewport")
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = bitmap.representation(using: .png, properties: [:])!
                    try png.write(to: folder.appendingPathComponent(name + ".png"))
                    check(png.count > 4_000, "\(name) contains settled native controls")
                }
                try await render(APRSISAutomaticBeaconPanel(automatic: automatic), "receive-only-320", height: 280)
                check(!automatic.armed && !automatic.tracking && wire.packets.isEmpty && state.factories == 0,
                      "Opening automatic controls neither requests GPS nor sends or grants permission")
                let configuration = APRSISConfiguration(callsign: "N0UIAUTO", subscription: .init(callsigns: ["N0PEER"]), accessMode: .transmit)
                try session.start(configuration: configuration, version: "UI-QA", passcode: APRSISPasscode("12345")); wire.connect()
                automatic.draft.latitude = "40"; automatic.draft.longitude = "-75"; automatic.draft.symbol = "A#"
                automatic.draft.comment = "Native automatic UI"; automatic.draft.intervalMinutes = 1
                // Access the production editor content without changing its collapsed default in the app.
                try await render(APRSISAutomaticBeaconPanel(automatic: automatic).configuration,
                                 "fixed-configuration-320", height: 900)
                let review = try automatic.prepareReview()
                try await render(APRSISAutomaticBeaconReviewView(automatic: automatic, review: review),
                                 "fixed-review-mac", width: 560, height: 740)
                check(wire.packets.isEmpty && !automatic.armed, "Editor and review rendering never submit the example packet")
                try automatic.start(review, confirmed: true); await settle()
                check(automatic.armed && automatic.submitted == 1 && wire.packets.count == 1,
                      "Explicit fake review confirmation establishes a real armed controller state")
                try await render(APRSISAutomaticBeaconStatusView(automatic: automatic), "armed-status-320", height: 360)
                try await render(APRSISAutomaticBeaconStatusView(automatic: automatic), "armed-status-accessibility-320", height: 520, large: true, dark: true)
                state.problem = "A beacon is already being submitted."; automatic.tick()
                try await render(APRSISAutomaticBeaconStatusView(automatic: automatic), "writer-paused-status-320", height: 400)
                check(automatic.armed && wire.packets.count == 1 && automatic.status.contains("paused"),
                      "Transient paused status renders without another send")
                automatic.stop(); state.problem = nil; automatic.draft.source = .device
                automatic.startPositionUpdates()
                let fresh = try APRSPositionFix(source: .device, provider: "fake-native-UI", latitude: 40, longitude: -75,
                    timestamp: state.date, receivedAt: state.date, accuracy: 10, speed: 5, course: 0)
                provider.update?(.success(fresh))
                try await render(APRSISAutomaticBeaconStatusView(automatic: automatic), "gps-tracking-status-320", height: 300)
                try await render(APRSISAutomaticBeaconPanel(automatic: automatic).configuration,
                                 "gps-configuration-320", height: 1_000)
                try await render(APRSISAutomaticBeaconPanel(automatic: automatic).configuration,
                                 "gps-configuration-accessibility-320", height: 1_200, large: true, dark: true)
                check(automatic.tracking && !automatic.armed && state.factories == 1 && provider.starts == 1 && wire.packets.count == 1,
                      "Rendering GPS controls preserves the explicit preview without starting automatic sends")
                state.advance(61)
                provider.update?(.success(try APRSPositionFix(source: .device, provider: "fake-native-UI", latitude: 40, longitude: -75,
                    timestamp: state.date, receivedAt: state.date, accuracy: 10, speed: 5, course: 0)))
                let gpsReview = try automatic.prepareReview()
                try await render(APRSISAutomaticBeaconReviewView(automatic: automatic, review: gpsReview),
                                 "gps-review-mac", width: 560, height: 740)
                try automatic.start(gpsReview, confirmed: true); await settle()
                state.advance(61); automatic.tick()
                try await render(APRSISAutomaticBeaconStatusView(automatic: automatic), "gps-paused-status-320", height: 420, dark: true)
                check(automatic.armed && automatic.status.contains("paused") && wire.packets.count == 2,
                      "Stale GPS renders paused without falling back to saved coordinates")
                automatic.stop()
                check(!automatic.armed && !automatic.tracking && provider.update == nil,
                      "Stopping the rendered session releases its fake position provider")
                check(session.packetCount == 0 && session.totalPacketCount == 0,
                      "Native automatic controls do not fabricate received packets")
                print("PASS: \(checks) native automatic APRS-IS UI assertions; 320-point normal/accessibility configuration and armed/paused/GPS status, native Mac reviews, explicit-only fake sends and no GPS/receive side effects. Fake provider/writer only; no real location, Keychain, public network or RF. Physical iPhone/VoiceOver remains manual.")
                result = 0
            } catch { print("FAIL: native automatic UI: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
