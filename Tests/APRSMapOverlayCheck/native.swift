import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class OverlayInternetWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var starts = 0, cancellations = 0
    var controls: [String] = []
    func start(host: String, port: UInt16) { precondition(host == "example.invalid" && port == 14580); starts += 1 }
    func login(configuration: APRSISConfiguration, version: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        controls.append(try! configuration.loginLine(version: version)); completion(nil)
    }
    func updateSubscription(_ subscription: APRSISSubscription, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        controls.append(try! subscription.controlLine()); completion(nil)
    }
    func cancel() { cancellations += 1 }
    func line(_ text: String) { onEvent?(.bytes(Data((text + "\r\n").utf8))) }
    func connect() {
        onEvent?(.ready); line("# javAPRSSrvr overlay-QA")
        line("# logresp N0LOC-IS unverified, server QA-SERVER")
    }
}

private final class OverlayRadtelWire: SerialPacketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var incoming: [[UInt8]] = [], output: [[UInt8]] = []
    private var openCount = 0, closeCount = 0
    var opens: Int { lock.withLock { openCount } }
    var closes: Int { lock.withLock { closeCount } }
    var frames: [[UInt8]] { lock.withLock { output } }
    func open() { lock.withLock { openCount += 1 } }
    func inject(_ bytes: [UInt8]) { lock.withLock { incoming.append(bytes) } }
    func read() throws -> [UInt8]? {
        usleep(2_000)
        return lock.withLock { incoming.isEmpty ? nil : incoming.removeFirst() }
    }
    func write(_ bytes: [UInt8]) throws { lock.withLock { output.append(bytes) } }
    func close() { lock.withLock { closeCount += 1 } }
}

@_cdecl("aprs_map_overlay_check_main")
func aprsMapOverlayCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = 0
                @MainActor func check(_ condition: @autoclosure @MainActor () -> Bool, _ message: String) { checks += 1; precondition(condition(), message) }
                @MainActor func wait(_ label: String, _ condition: @MainActor () -> Bool) async throws {
                    for _ in 0..<400 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
                    preconditionFailure("Overlay check timed out: \(label)")
                }
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                @MainActor func encoded<T: Encodable>(_ value: T) -> Data { try! encoder.encode(value) }
                let suite = "APRSOverlayNativeQA.\(UUID())", preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                var date = Date(), wires: [OverlayInternetWire] = [], watchAlerts: [APRSWatchAlert] = []
                let watch = APRSWatchlist(preferences: preferences, now: { date }, notify: { watchAlerts.append($0) }, requestPermission: { true })
                try watch.add("N0PEER"); await watch.setEnabled(true)
                let client = APRSISSession(transportFactory: { let wire = OverlayInternetWire(); wires.append(wire); return wire },
                    now: { date }, automaticMonitoring: false)
                let service = MacAPRSISService(client: client, preferences: preferences, watchlist: watch, observesLifecycle: false)
                let kenwoodOverlay = MacAPRSISMapOverlay(service: service)
                let radtelOverlay = MacAPRSISMapOverlay(service: service)
                check(!kenwoodOverlay.enabled && !radtelOverlay.enabled && kenwoodOverlay.history.recent.isEmpty
                    && radtelOverlay.history.recent.isEmpty && wires.isEmpty, "Separate overlays default off without creating an Internet connection")
                kenwoodOverlay.setEnabled(true)
                check(kenwoodOverlay.enabled && !radtelOverlay.enabled && wires.isEmpty && !client.running,
                    "Enabling one stopped-feed overlay cannot enable the other map or start APRS-IS")
                kenwoodOverlay.setEnabled(false)

                let registry = RadioRegistry(preferences: preferences)
                let ownership = KenwoodUseMonitor(preferences: preferences, registry: registry)
                let kenwoodWire = PacketRadio(); kenwoodWire.usesAdapterStatus = false
                let kenwoodLink = BBLinkAPRSSession(transport: kenwoodWire, preferences: preferences, startTimers: false,
                    now: { date }, watchlist: watch)
                kenwoodLink.callsign = "N0RF-3"; kenwoodLink.path = "WIDE2-1"
                let kenwood = MacKenwoodBluetoothAPRS(link: kenwoodLink, preferences: preferences, ownership: ownership, observesSleep: false)
                kenwood.connect(.init(id: kenwoodWire.id, name: "TH-D74 fake"), allowTransmit: false)
                try await wait("Kenwood connection") { kenwoodLink.radioConnected }
                await kenwoodLink.packetSetup.read()
                kenwoodLink.setBeaconAccess(true)
                kenwoodLink.review(latitude: 34, longitude: -84, symbol: "[", comment: "RF route sentinel")
                check(kenwoodLink.preview != nil && kenwoodLink.transmitEnabled && kenwoodWire.dataPackets == 0,
                    "The fake Kenwood starts with a verified, explicitly enabled, unsubmitted RF beacon review")

                let hub = FerriteRadioHub(defaults: preferences, registry: registry)
                let port = SerialPacketPort(id: "overlay-radtel", name: "Radtel fake cable", path: "/no-physical-radio", isKenwood: false, usbVendorID: 0x1A86)
                let endpoint = RadioEndpoint(id: "usb:\(port.id)", kind: .usbSerial, label: "Radtel fake cable")
                let radioID = try registry.identify(endpoint: endpoint, driver: .ferrite, identity: "6162636465666768696a6b6c", name: "Radtel", evidence: .reportedHardware)
                let radtelWire = OverlayRadtelWire()
                let radtel = RadtelAPRS(radioID: radioID, hub: hub, preferences: preferences, discover: { [port] },
                    connect: { _, _, _ in radtelWire.open(); return radtelWire }, now: { date }, isForeground: { true },
                    minimumBeaconInterval: 0, packetWriteInterval: .milliseconds(10))
                radtel.beaconDraft = .init(callsign: "N0RDT-9", path: "WIDE1-1", latitude: "34", longitude: "-84")
                radtel.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true,
                    allowMessageTransmit: true, selectAPRSInputSource: false)
                try await wait("Radtel connection") { radtel.connected }
                radtel.reviewBeacon()
                check(radtel.beaconPreview != nil && radtel.beaconTransmitEnabled && radtel.messageTransmitEnabled
                    && radtelWire.frames.isEmpty, "The independent fake Radtel has its own reviewed RF packet and permissions")

                let rfPosition = try APRSOutboundPacket.beacon(from: "N0PEER", path: "", latitude: 34, longitude: -84, symbol: ">", comment: "RF position")
                kenwoodWire.onEvent?(.bytes(KISSFrame.data(rfPosition.ax25)))
                radtelWire.inject(KISSFrame.data(rfPosition.ax25))
                try await wait("Radtel RF position") { radtel.tools.history.stations["N0PEER"] != nil }
                check(kenwoodLink.history.stations["N0PEER"]?.positionReceivedVia?.kind == .kenwoodBluetooth
                    && radtel.tools.history.stations["N0PEER"]?.positionReceivedVia?.kind == .radtelUSB,
                    "Both radio archives retain the actual, distinct RF inputs before overlaying")

                var submissions = 0
                let pending = try kenwoodLink.inbox.sendMessage(from: kenwoodLink.callsign, to: "N0PEER", path: kenwoodLink.path,
                    text: "Pending RF sentinel", route: kenwoodLink.transmitRoute, send: { _ in submissions += 1 })
                try await wait("RF inbox first submission") {
                    submissions == 1 && kenwoodLink.inbox.records.first { $0.id == pending }?.detail != nil
                }
                let originalReview = kenwoodLink.preview?.id, originalRoute = kenwoodLink.transmitRoute
                let radtelReview = radtel.beaconPreview?.id, radtelRoute = radtel.transmitRoute
                let kenwoodArchive = encoded(kenwoodLink.history), radtelArchive = encoded(radtel.tools.history)
                let kenwoodInbox = encoded(kenwoodLink.inbox.records), radtelInbox = encoded(radtel.inbox.records)
                let rfWatch = watch.lastHeard, rfAlerts = watchAlerts, leases = Set(registry.leases.map(\.id))
                let radioCommands = kenwoodWire.commands.count
                let preferenceKeys = ["aprsStationCallsign", "aprsTransmitPath", "bbLinkCallsign", "bbLinkPath", "aprsAllowKISSTransmit", "aprsAcknowledgeMessages", "aprsInputSource", "aprsKenwoodWindowInput", "radtelAPRSRadioID"]
                let radioPreferences = preferenceKeys.map { preferences.object(forKey: $0).map { String(describing: $0) } }
                @MainActor func assertRadioIsolation(_ label: String) {
                    check(kenwood.active && kenwoodLink.radioConnected && radtel.connected && radtelWire.opens == 1 && radtelWire.closes == 0
                        && kenwoodWire.commands.count == radioCommands && kenwoodWire.dataPackets == 0 && radtelWire.frames.isEmpty,
                        "\(label): overlay operations cannot connect, disconnect, configure or submit packets through either radio")
                    check(kenwoodLink.preview?.id == originalReview && kenwoodLink.transmitEnabled && kenwoodLink.transmitRoute == originalRoute
                        && radtel.beaconPreview?.id == radtelReview && radtel.beaconTransmitEnabled && radtel.messageTransmitEnabled
                        && radtel.transmitRoute == radtelRoute && submissions == 1,
                        "\(label): original beacon reviews, permissions, routes and pending sender remain intact")
                    check(encoded(kenwoodLink.history) == kenwoodArchive && encoded(radtel.tools.history) == radtelArchive
                        && encoded(kenwoodLink.inbox.records) == kenwoodInbox && encoded(radtel.inbox.records) == radtelInbox,
                        "\(label): combined display data never enters a radio archive or inbox")
                    check(watch.lastHeard == rfWatch && watchAlerts == rfAlerts && Set(registry.leases.map(\.id)) == leases
                        && preferenceKeys.map { preferences.object(forKey: $0).map { String(describing: $0) } } == radioPreferences,
                        "\(label): RF watch evidence, radio ownership and saved radio settings remain unchanged")
                }

                let configuration = APRSISConfiguration(callsign: "N0LOC-IS", host: "example.invalid", port: 14580,
                    subscription: .init(range: .init(center: .init(latitude: 34, longitude: -84), radiusKM: 100), callsigns: ["N0PEER", "N0NET"]))
                try service.start(configuration: configuration); wires[0].connect()
                let wire = wires[0]
                date += 2
                wire.line("N0PEER>APRS,TCPIP*,qAC,SERVER:!4000.00N/07500.00W>New Internet position")
                wire.line("N0NET>APRS,WIDE1-1*:!4100.00N/07600.00W>Internet despite RF-looking path")
                check(client.connected && wires.count == 1 && wire.controls.count == 1
                    && kenwoodOverlay.history.recent.isEmpty && radtelOverlay.history.recent.isEmpty,
                    "The app-owned Internet feed can receive while both overlays remain off")
                kenwoodOverlay.setEnabled(true)
                try await wait("enabled overlay snapshot") { kenwoodOverlay.history.stations.count == 2 }
                check(!radtelOverlay.enabled && radtelOverlay.history.stations.isEmpty,
                    "Each map owns independent overlay state against the same Internet receiver")
                var all = APRSMapFilter(); all.maxAge = .any
                var radioOnly = all; radioOnly.input = .rf
                let combined = kenwoodOverlay.mappedStations(radio: kenwoodLink.history, filter: all, at: date)
                let rfOnly = kenwoodOverlay.mappedStations(radio: kenwoodLink.history, filter: radioOnly, at: date)
                check(combined.first { $0.id == "N0PEER" }?.position == .init(latitude: 40, longitude: -75)
                    && combined.first { $0.id == "N0PEER" }?.positionReceivedVia?.kind == .aprsIS
                    && combined.first { $0.id == "N0NET" }?.lastRFHeardAt == nil,
                    "The combined map selects newer actual Internet positions without claiming RF reception")
                check(rfOnly.count == 1 && rfOnly[0].id == "N0PEER" && rfOnly[0].position == .init(latitude: 34, longitude: -84)
                    && rfOnly[0].positionReceivedVia?.kind == .kenwoodBluetooth,
                    "The radio-only filter preserves older RF coordinates even when Internet has a newer position")
                let retainedInternet = encoded(service.tools.history)
                kenwoodOverlay.setEnabled(false); radtelOverlay.setEnabled(true)
                try await wait("Radtel overlay independently enabled") { radtelOverlay.history.stations.count == 2 }
                check(kenwoodOverlay.history.stations.isEmpty && !kenwoodOverlay.enabled && radtelOverlay.enabled
                    && encoded(service.tools.history) == retainedInternet && wire.controls.count == 1 && wire.cancellations == 0,
                    "Switching independent overlay states never starts, stops, edits or clears the Internet feed")
                assertRadioIsolation("Toggle on/off")

                date += 1
                wire.line("N0NET>APRS,TCPIP*,qAC,SERVER:!4200.00N/07700.00W>Live overlay update")
                try await wait("post-mutation live overlay") { radtelOverlay.history.stations["N0NET"]?.position?.latitude == 42 }
                check(radtelOverlay.mappedStations(radio: radtel.tools.history, filter: all, at: date).contains { $0.id == "N0NET" && $0.position?.latitude == 42 },
                    "The coalesced observer captures completed history mutations rather than stale pre-change data")
                date += 1
                wire.line("N0LATE>APRS,TCPIP*,qAC,SERVER:!4300.00N/07800.00W>Late overlay update")
                radtelOverlay.setEnabled(false)
                try await Task.sleep(for: .milliseconds(180))
                check(!radtelOverlay.enabled && radtelOverlay.history.stations.isEmpty
                    && service.tools.history.stations["N0LATE"] != nil && client.connected && wire.cancellations == 0,
                    "A queued observer update cannot repopulate a disabled map, while the independent Internet archive keeps receiving")
                assertRadioIsolation("Live and late updates")

                kenwoodOverlay.setEnabled(true)
                let controls = MacAPRSISOverlayControls(isOn: .init(get: { kenwoodOverlay.enabled }, set: { kenwoodOverlay.setEnabled($0) }), overlay: kenwoodOverlay)
                let host = NSHostingView(rootView: controls.padding(12))
                let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 950, height: 110), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0; window.orderFront(nil)
                try await Task.sleep(for: .milliseconds(150))
                window.setContentSize(.init(width: 950, height: 110)); host.layoutSubtreeIfNeeded()
                check(host.bounds.width == 950 && host.bounds.height == 110,
                    "Passive overlay controls fit a native radio-window row (\(host.bounds.width) × \(host.bounds.height))")
                window.contentView = nil; window.close()
                kenwoodOverlay.setEnabled(false)
                try await Task.sleep(for: .milliseconds(120))
                check(client.connected && wire.starts == 1 && wire.controls.count == 1 && wire.cancellations == 0,
                    "Closing overlay controls and releasing their observation cannot end the app-owned Internet connection")
                assertRadioIsolation("Overlay controls close")

                var sample = APRSStationHistory()
                sample.receive(APRSPacket(tnc2: "N0SAMP>APRS:!3300.00N/08300.00W>Sample position")!)
                let sampleBaseline = encoded(sample)
                let sampleOnly = APRSMapOverlay.mappedStations(radio: sample, internet: nil, filter: all, at: date)
                check(sampleOnly.map(\.id) == ["N0SAMP"] && encoded(sample) == sampleBaseline,
                    "The sample-mode nil-Internet query never mixes saved Internet observations into a sample preview")
                do {
                    let temporary = MacAPRSISMapOverlay(service: service); temporary.setEnabled(true)
                    date += 1; wire.line("N0DROP>APRS,TCPIP*,qAC,SERVER:!4400.00N/07900.00W>Released observer")
                }
                try await Task.sleep(for: .milliseconds(150))
                check(client.connected && wires.count == 1 && wire.cancellations == 0,
                    "Releasing a coordinator with a scheduled refresh has no connection side effects")
                assertRadioIsolation("Coordinator release")

                kenwoodLink.transmit()
                check(kenwoodWire.dataPackets == 1 && radtelWire.frames.isEmpty && wire.controls.count == 1,
                    "A later explicit confirmation still uses the original Kenwood RF review and never the Internet route")
                radtel.transmitBeacon(radtelReview!, confirmsRadioSettings: true)
                try await wait("Explicit Radtel confirmation") { radtel.beaconHandoffs == 1 }
                check(radtelWire.frames.count == 1 && kenwoodWire.dataPackets == 1 && wire.controls.count == 1,
                    "The independent reviewed Radtel sender remains bound to its original radio after all overlay operations")
                service.stop(); kenwood.stop(); await radtel.stopAndWait()
                print("PASS: \(checks) native APRS overlay isolation checks; fake Internet, Kenwood and Radtel transports, isolated preferences and no physical RF or APRS server connection.")
                finished = true
            } catch { preconditionFailure("Native overlay check failed: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
