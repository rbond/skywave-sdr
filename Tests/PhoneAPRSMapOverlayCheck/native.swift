import AppKit
import Combine
import Foundation
@testable import SkywaveSDR

@MainActor private final class PhoneOverlayWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var opens = 0, closes = 0
    var controls: [String] = []
    func start(host: String, port: UInt16) { precondition(host == "example.invalid" && port == 14580); opens += 1 }
    func login(configuration: APRSISConfiguration, version: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        controls.append(try! configuration.loginLine(version: version)); completion(nil)
    }
    func updateSubscription(_ subscription: APRSISSubscription, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        controls.append(try! subscription.controlLine()); completion(nil)
    }
    func cancel() { closes += 1 }
    func line(_ text: String) { onEvent?(.bytes(Data((text + "\r\n").utf8))) }
    func connect() {
        onEvent?(.ready); line("# javAPRSSrvr phone-overlay-QA")
        line("# logresp N0LOC-IP unverified, server PHONE-QA")
    }
}

@MainActor private final class PhoneRadtelWire: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    var opens = 0, closes = 0
    var frames: [[UInt8]] = []
    func connect() { opens += 1; onEvent?(.opened) }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) { frames.append(bytes); completion(true) }
    func disconnect(completion: @escaping () -> Void) { closes += 1; completion() }
}

@_cdecl("phone_aprs_overlay_check_main")
func phoneAPRSOverlayCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = 0
                @MainActor func check(_ value: @autoclosure @MainActor () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
                @MainActor func wait(_ label: String, _ predicate: @MainActor () -> Bool) async throws {
                    for _ in 0..<400 { if predicate() { return }; try await Task.sleep(for: .milliseconds(5)) }
                    preconditionFailure("Phone overlay check timed out: \(label)")
                }
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                @MainActor func encoded<T: Encodable>(_ value: T) -> Data { try! encoder.encode(value) }
                let suite = "PhoneOverlayQA.\(UUID())", preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                var date = Date(), wires: [PhoneOverlayWire] = [], alerts: [APRSWatchAlert] = []
                let watch = APRSWatchlist(preferences: preferences, now: { date }, notify: { alerts.append($0) }, requestPermission: { true })
                try watch.add("N0PEER"); await watch.setEnabled(true)
                let client = APRSISSession(transportFactory: { let wire = PhoneOverlayWire(); wires.append(wire); return wire }, now: { date }, automaticMonitoring: false)
                let service = PhoneAPRSISService(client: client, preferences: preferences, watchlist: watch)
                service.settings.callsign = "N0LOC-IP"; service.settings.useArea = false; service.settings.callsigns = "N0PEER"
                service.settings.useCustomServer = true; service.settings.host = "example.invalid"; service.settings.port = "14580"
                let bbOverlay = PhoneAPRSISMapOverlay(service: service), radtelOverlay = PhoneAPRSISMapOverlay(service: service)
                check(!bbOverlay.enabled && !radtelOverlay.enabled && bbOverlay.history.recent.isEmpty && radtelOverlay.history.recent.isEmpty,
                    "Direct radio views start with independent, disabled overlay coordinators")
                bbOverlay.setEnabled(true)
                check(bbOverlay.enabled && !radtelOverlay.enabled && wires.isEmpty && !client.running,
                    "Showing the B.B. Link overlay neither connects Internet nor enables the Radtel overlay")
                bbOverlay.setEnabled(false)

                let registry = RadioRegistry(preferences: preferences)
                let bbWire = PacketRadio()
                let bbLink = BBLinkAPRSSession(transport: bbWire, preferences: preferences, startTimers: false, now: { date }, watchlist: watch, registry: registry)
                bbLink.callsign = "N0BB-3"; bbLink.path = "WIDE2-1"
                bbLink.connect(.init(id: bbWire.id, name: "Fake B.B. Link"), allowTransmit: true)
                try await wait("B.B. Link connected") { bbLink.radioConnected }
                bbLink.review(latitude: 34, longitude: -84, symbol: "[", comment: "B.B. Link route sentinel")
                check(bbLink.preview != nil && bbLink.transmitEnabled && bbWire.dataPackets == 0,
                    "The production B.B. Link radio has its own enabled, unsubmitted beacon review")

                let hub = FerriteRadioHub(defaults: preferences, registry: registry)
                let endpoint = RadioEndpoint(id: "ble:\(UUID())", kind: .bluetoothLE, label: "Fake Radtel BLE")
                let radioID = try registry.identify(endpoint: endpoint, driver: .ferrite, identity: "7172737475767778797a7b7c", name: "Radtel", evidence: .reportedHardware)
                hub.updateCandidates([endpoint], kind: .bluetoothLE)
                let radtelWire = PhoneRadtelWire()
                let radtel = RadtelAPRS(radioID: radioID, hub: hub, preferences: preferences,
                    makeBluetooth: { _ in radtelWire }, now: { date }, isForeground: { true }, requiresForegroundTransmit: true,
                    minimumBeaconInterval: 0, packetWriteInterval: .milliseconds(10))
                radtel.beaconDraft = .init(callsign: "N0RDT-9", path: "WIDE1-1", latitude: "34", longitude: "-84")
                radtel.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true, allowMessageTransmit: true, selectAPRSInputSource: false)
                try await wait("Radtel BLE connected") { radtel.connected }
                radtel.reviewBeacon()
                check(radtel.requiresForegroundTransmit && radtel.usesBluetooth && radtel.beaconPreview != nil
                    && radtel.beaconTransmitEnabled && radtel.messageTransmitEnabled && radtelWire.frames.isEmpty,
                    "The production Radtel BLE engine uses its phone foreground policy and independent RF review/permissions")

                let rf = try APRSOutboundPacket.beacon(from: "N0PEER", path: "", latitude: 34, longitude: -84, symbol: ">", comment: "Phone RF baseline")
                bbWire.onEvent?(.bytes(KISSFrame.data(rf.ax25)))
                radtelWire.onEvent?(.bytes(KISSFrame.data(rf.ax25)))
                try await wait("Both radio histories") { bbLink.history.stations["N0PEER"] != nil && radtel.tools.history.stations["N0PEER"] != nil }
                var submitted = 0
                let pending = try bbLink.inbox.sendMessage(from: bbLink.callsign, to: "N0PEER", path: bbLink.path,
                    text: "RF inbox sentinel", route: bbLink.transmitRoute, send: { _ in submitted += 1 })
                try await wait("Pending radio sender settled") { submitted == 1 && bbLink.inbox.records.first { $0.id == pending }?.detail != nil }
                let bbReview = bbLink.preview?.id, bbRoute = bbLink.transmitRoute
                let radtelReview = radtel.beaconPreview?.id, radtelRoute = radtel.transmitRoute
                let bbHistory = encoded(bbLink.history), rdHistory = encoded(radtel.tools.history)
                let bbInbox = encoded(bbLink.inbox.records), rdInbox = encoded(radtel.inbox.records)
                let bbCount = bbLink.sessionPacketCount, rdCount = radtel.packetCount
                let rfWatch = watch.lastHeard, rfAlerts = alerts, leaseIDs = Set(registry.leases.map(\.id))
                let bbCommands = bbWire.commands.count
                let keys = ["bbLinkCallsign", "bbLinkPath", "aprsStationCallsign", "aprsTransmitPath", "aprsAllowKISSTransmit", "aprsAcknowledgeMessages", "radtelAPRSRadioID"]
                let radioSettings = keys.map { preferences.object(forKey: $0).map { String(describing: $0) } }
                @MainActor func isolate(_ label: String) {
                    check(bbLink.running && bbLink.radioConnected && radtel.connected && radtelWire.opens == 1 && radtelWire.closes == 0
                        && bbWire.commands.count == bbCommands && bbWire.dataPackets == 0 && radtelWire.frames.isEmpty,
                        "\(label): overlays never start, stop, configure or transmit through either direct radio")
                    check(bbLink.preview?.id == bbReview && bbLink.transmitEnabled && bbLink.transmitRoute == bbRoute
                        && radtel.beaconPreview?.id == radtelReview && radtel.beaconTransmitEnabled && radtel.messageTransmitEnabled
                        && radtel.transmitRoute == radtelRoute && submitted == 1,
                        "\(label): original RF reviews, permissions, routes and pending submission remain intact")
                    check(encoded(bbLink.history) == bbHistory && encoded(radtel.tools.history) == rdHistory
                        && encoded(bbLink.inbox.records) == bbInbox && encoded(radtel.inbox.records) == rdInbox
                        && bbLink.sessionPacketCount == bbCount && radtel.packetCount == rdCount,
                        "\(label): Internet display data never enters a radio archive, inbox or receive counter")
                    check(watch.lastHeard == rfWatch && alerts == rfAlerts && Set(registry.leases.map(\.id)) == leaseIDs
                        && keys.map { preferences.object(forKey: $0).map { String(describing: $0) } } == radioSettings,
                        "\(label): watch evidence, physical-radio leases and saved RF settings remain unchanged")
                }

                try service.connect(); wires[0].connect()
                let wire = wires[0]
                date += 2
                wire.line("N0PEER>APRS,TCPIP*,qAC,SERVER:!4000.00N/07500.00W>New phone Internet coordinate")
                wire.line("N0NET>APRS,WIDE1-1*:!4100.00N/07600.00W>Actual Internet input")
                check(client.connected && bbOverlay.history.recent.isEmpty && radtelOverlay.history.recent.isEmpty,
                    "Both overlays can stay disabled while the independent phone feed receives")
                bbOverlay.setEnabled(true)
                try await wait("B.B. Link overlay snapshot") { bbOverlay.history.stations.count == 2 }
                check(!radtelOverlay.enabled && radtelOverlay.history.recent.isEmpty,
                    "Enabling one direct map does not alter the other map's display choice")
                var all = APRSMapFilter(); all.maxAge = .any
                var rfOnly = all; rfOnly.input = .rf
                let combined = bbOverlay.mappedStations(radio: bbLink.history, filter: all, at: date)
                let radioOnly = bbOverlay.mappedStations(radio: bbLink.history, filter: rfOnly, at: date)
                check(combined.first { $0.id == "N0PEER" }?.position == .init(latitude: 40, longitude: -75)
                    && combined.first { $0.id == "N0PEER" }?.positionReceivedVia?.kind == .aprsIS
                    && combined.first { $0.id == "N0NET" }?.lastRFHeardAt == nil,
                    "Combined phone maps use the selected actual Internet coordinate without claiming RF reach")
                check(radioOnly.count == 1 && radioOnly[0].position == .init(latitude: 34, longitude: -84)
                    && radioOnly[0].positionReceivedVia?.kind == .bbLink,
                    "Radio-only filtering retains the older B.B. Link coordinate after a newer Internet report")
                let inspection = bbOverlay.receptionPackets(radio: bbLink.history)
                check(inspection.count == bbLink.history.recent.count + service.tools.history.recent.count
                    && inspection.contains { $0.receivedVia?.kind == .bbLink } && inspection.contains { $0.receivedVia?.kind == .aprsIS },
                    "Inspection receives bounded original copies from both inputs without rewriting their paths or input")
                isolate("Enable overlay")

                let netArchive = encoded(service.tools.history)
                bbOverlay.setEnabled(false); radtelOverlay.setEnabled(true)
                try await wait("Radtel overlay snapshot") { radtelOverlay.history.stations.count == 2 }
                check(!bbOverlay.enabled && bbOverlay.history.recent.isEmpty && radtelOverlay.enabled
                    && encoded(service.tools.history) == netArchive && wire.controls.count == 1 && wire.closes == 0,
                    "Independent on/off choices neither reconnect nor clear the direct phone Internet archive")
                let radtelRF = radtelOverlay.mappedStations(radio: radtel.tools.history, filter: rfOnly, at: date)
                check(radtelRF.count == 1 && radtelRF[0].positionReceivedVia?.kind == .radtelBluetooth
                    && radtelRF[0].position == .init(latitude: 34, longitude: -84),
                    "Radtel's radio-only projection keeps its own BLE observation and coordinates")
                var snapshots = 0
                let snapshotObservation = radtelOverlay.$history.dropFirst().sink { _ in snapshots += 1 }
                date += 1
                wire.line("N0NET>APRS,TCPIP*,qAC,SERVER:!4130.00N/07630.00W>First burst position")
                wire.line("N0NET>APRS,TCPIP*,qAC,SERVER:!4145.00N/07645.00W>Second burst position")
                wire.line("N0NET>APRS,TCPIP*,qAC,SERVER:!4200.00N/07700.00W>Live phone overlay")
                try await wait("Post-mutation coalesced snapshot") { radtelOverlay.history.stations["N0NET"]?.position?.latitude == 42 }
                check(radtelOverlay.stations(radio: radtel.tools.history).contains { $0.id == "N0NET" && $0.position?.latitude == 42 },
                    "Phone overlay snapshots capture completed source mutations after their pre-change notification")
                try await Task.sleep(for: .milliseconds(120))
                check(snapshots == 1, "A burst of actual Internet receptions coalesces into one completed phone map snapshot")
                snapshotObservation.cancel()
                date += 1
                wire.line("N0LATE>APRS,TCPIP*,qAC,SERVER:!4300.00N/07800.00W>Queued phone overlay")
                radtelOverlay.setEnabled(false)
                try await Task.sleep(for: .milliseconds(180))
                check(!radtelOverlay.enabled && radtelOverlay.history.recent.isEmpty && service.tools.history.stations["N0LATE"] != nil,
                    "A queued refresh cannot repopulate a disabled map while the phone feed keeps receiving")
                isolate("Live, late and disabled updates")

                do {
                    let dropped = PhoneAPRSISMapOverlay(service: service); dropped.setEnabled(true)
                    date += 1; wire.line("N0DROP>APRS,TCPIP*,qAC,SERVER:!4400.00N/07900.00W>Released phone observer")
                }
                try await Task.sleep(for: .milliseconds(150))
                check(client.connected && wires.count == 1 && wire.opens == 1 && wire.closes == 0 && wire.controls.count == 1,
                    "Releasing a phone map observer cannot start, stop or alter the independent Internet connection")
                isolate("Observer release")
                bbOverlay.setEnabled(true)
                service.setForeground(false)
                try await wait("Background stopped status") { !bbOverlay.status.isEmpty && !client.running }
                check(!client.running && bbOverlay.enabled && !bbOverlay.history.stations.isEmpty,
                    "Phone background policy ends live Internet reception while an overlay can retain saved display positions")
                let opens = wires.count
                service.setForeground(true); client.checkTimeouts(at: date.addingTimeInterval(3_600))
                check(wires.count == opens && !client.running,
                    "Returning to the foreground or observing saved positions never reconnects APRS-IS")
                bbOverlay.setEnabled(false)
                isolate("Internet lifecycle remains independent")

                bbLink.transmit()
                check(bbWire.dataPackets == 1 && radtelWire.frames.isEmpty && wire.controls.count == 1,
                    "An explicit later B.B. Link confirmation still uses the original RF writer after all overlay changes")
                radtel.transmitBeacon(radtelReview!, confirmsRadioSettings: true)
                check(radtel.beaconSending || radtel.beaconHandoffs == 1,
                    "The original Radtel review remains valid: \(radtel.beaconResult ?? "no result")")
                try await wait("Original Radtel reviewed sender") { radtel.beaconHandoffs == 1 }
                check(radtelWire.frames.count == 1 && bbWire.dataPackets == 1 && wire.controls.count == 1,
                    "An explicit later Radtel confirmation still uses its own original BLE writer")
                bbLink.stop(); await radtel.stopAndWait(); service.stop()
                print("PASS: \(checks) production phone APRS overlay coordinator/isolation checks; exact phone files, production shared radio engines, fake B.B. Link/Radtel BLE/Internet transports and no physical RF or APRS server.")
                finished = true
            } catch { preconditionFailure("Phone overlay check failed: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
