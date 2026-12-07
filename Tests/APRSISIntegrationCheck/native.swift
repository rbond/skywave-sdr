import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class InternetWire: APRSISTransport {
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
        onEvent?(.ready); line("# javAPRSSrvr integration-QA")
        line("# logresp N0LOC-9 unverified, server QA-SERVER")
    }
}

private final class IntegrationSDR: ScanRadio, @unchecked Sendable {
    var starts = 0
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { starts += 1 }
    func stop() {}
    func tune(_ frequency: UInt32) {}
    func tune(_ frequency: UInt32, mode: ReceiverMode?) {}
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { 0 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (94_900_000, .broadcastFM, 0, false) }
    func setMode(_ mode: ReceiverMode) {}
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) {}
    func clearAudioTap() {}
    func snapshot() -> RadioSnapshot { .init(devices: [], status: "Fake SDR stopped", tunedFrequency: 94_900_000, mode: .broadcastFM) }
}

@_cdecl("aprs_is_integration_check_main")
func aprsISIntegrationCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = 0
                func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
                let suite = "APRSISNativeQA.\(UUID())", preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                var clock = Date(), wires: [InternetWire] = [], alerts: [APRSWatchAlert] = []
                let watch = APRSWatchlist(preferences: preferences, now: { clock }, notify: { alerts.append($0) }, requestPermission: { true })
                try watch.add("N0PEER"); await watch.setEnabled(true)
                preferences.set("N0RF-3", forKey: "aprsStationCallsign")
                preferences.set(true, forKey: "aprsAllowKISSTransmit")
                preferences.set(true, forKey: "aprsAcknowledgeMessages")
                preferences.set("saved-radio-port", forKey: "aprsSerialPortID")
                let client = APRSISSession(transportFactory: { let wire = InternetWire(); wires.append(wire); return wire },
                    now: { clock }, automaticMonitoring: false)
                let service = MacAPRSISService(client: client, preferences: preferences, watchlist: watch)
                check(!service.settings.useCustomServer && service.settings.server == "noam.aprs2.net:14580"
                    && !client.running && wires.isEmpty,
                    "First-use Internet settings select the filtered public endpoint without connecting")
                check(service.settings.callsign == "N0RF-IS" && service.settings.callsign != "N0RF-3"
                    && preferences.string(forKey: "aprsStationCallsign") == "N0RF-3",
                    "First-use Internet login gets a distinct IS suffix without changing the saved RF station")
                var draft = service.settings
                draft.useArea = false; draft.callsigns = "N0PEER"
                draft.host = "ignored invalid host\r\n"; draft.port = "not-a-port"
                let defaultEndpoint = try draft.configuration
                check(defaultEndpoint.host == "noam.aprs2.net" && defaultEndpoint.port == 14580
                    && defaultEndpoint.callsign == "N0RF-IS" && wires.isEmpty,
                    "Disabled custom-server controls cannot override or invalidate the default endpoint")
                draft.useCustomServer = true; draft.host = " Custom.Example "; draft.port = " 23456 "
                let customEndpoint = try draft.configuration
                check(customEndpoint.host == "custom.example" && customEndpoint.port == 23456 && wires.isEmpty,
                    "Enabled custom-server controls use the validated endpoint without opening it")
                var invalidCustom = draft; invalidCustom.host = "https://custom.example/path"
                check(invalidCustom.problem != nil && wires.isEmpty,
                    "An invalid enabled custom endpoint cannot become a connection draft")
                service.settings = draft
                do {
                    let restoredClient = APRSISSession(transportFactory: { preconditionFailure("Restoring an Internet draft opened a socket") }, automaticMonitoring: false)
                    let restored = MacAPRSISService(client: restoredClient, preferences: preferences, watchlist: watch, observesLifecycle: false)
                    check(restored.settings == draft && !restoredClient.running && !client.running && wires.isEmpty,
                        "Saving and restoring Internet drafts preserves their values without connecting either session")
                }
                check(preferences.string(forKey: "aprsStationCallsign") == "N0RF-3"
                    && preferences.bool(forKey: "aprsAllowKISSTransmit") && preferences.bool(forKey: "aprsAcknowledgeMessages")
                    && preferences.string(forKey: "aprsSerialPortID") == "saved-radio-port",
                    "Internet default/custom draft edits leave saved RF identity, port and permissions unchanged")
                // Align the displayed draft with the explicitly injected test
                // endpoint; this does not start or update the session.
                draft.callsign = "N0LOC-9"; draft.useArea = true; draft.latitude = "34"; draft.longitude = "-84"
                draft.radiusKM = 100; draft.host = "example.invalid"; draft.port = "14580"
                service.settings = draft
                let registry = RadioRegistry(preferences: preferences)
                let ownership = KenwoodUseMonitor(preferences: preferences, registry: registry)
                let rfRadio = PacketRadio(); rfRadio.usesAdapterStatus = false
                let rfLink = BBLinkAPRSSession(transport: rfRadio, preferences: preferences, startTimers: false)
                rfLink.callsign = "N0RF-3"; rfLink.path = ""
                let kenwood = MacKenwoodBluetoothAPRS(link: rfLink, preferences: preferences, ownership: ownership, observesSleep: false)
                kenwood.connect(.init(id: rfRadio.id, name: "TH-D74 fake"), allowTransmit: false)
                for _ in 0..<100 where !rfLink.radioConnected { await Task.yield() }
                check(kenwood.active && rfLink.radioConnected, "The independent fake Kenwood receiver is active before Internet work")
                let radio = IntegrationSDR()
                let session = RadioSession(radio: radio, preferences: preferences, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
                    transmissionFolder: folder.appendingPathComponent("recordings"), kenwoodBluetoothAPRS: kenwood, registry: registry, aprsIS: service)
                let server = IPhoneRemoteServer(session: session)
                let protectedKeys = ["aprsInputSource", "aprsKenwoodWindowInput", "aprsLocalWindowInput", "aprsSerialPortID", "aprsAllowKISSTransmit", "aprsAcknowledgeMessages", "radtelAPRSRadioID"]
                let originalRFSettings = protectedKeys.map { preferences.object(forKey: $0).map { String(describing: $0) } }
                let rfCommands = rfRadio.commands.count, leases = Set(registry.leases.map(\.id))
                let stopped = server.aprsSnapshot(source: .aprsIS, supportsRadtel: true, supportsAPRSIS: true)
                check(stopped.valid && stopped.origin == "aprsIS" && !stopped.connected && wires.isEmpty,
                    "Viewing a stopped production Internet snapshot cannot connect or acquire a radio")
                let oldPeer = server.aprsSnapshot(source: .aprsIS, supportsRadtel: true, supportsAPRSIS: false)
                check(oldPeer.valid && oldPeer.origin != "aprsIS" && oldPeer.internet == nil && wires.isEmpty,
                    "Peers without APRS-IS capability never receive its unsupported origin or session payload")
                let configuration = APRSISConfiguration(callsign: "N0LOC-9", host: "example.invalid", port: 14580,
                    subscription: .init(range: .init(center: .init(latitude: 34, longitude: -84), radiusKM: 100), callsigns: ["N0PEER"]))
                try service.start(configuration: configuration)
                check(wires.count == 1 && !service.tools.isReceiving && !client.connected,
                    "TCP startup alone does not claim logged-in Internet packet reception")
                let first = wires[0]; first.connect()
                check(client.connected && service.tools.isReceiving && first.controls.count == 1
                    && first.controls[0].contains(" pass -1 "), "The production manager begins reception only after receive-only login")
                clock += 60; first.line("# server keepalive")
                check(client.lastLineAt == clock && client.lastPacketAt == nil && service.tools.sessionPacketCount == 0,
                    "Server comments establish connection liveness without fabricating APRS reception")

                let path = ["WIDE1-1*", "qAI", "IGATE"] + (1...13).map { "SERVER\($0)" }
                let position = "N0PEER>APRS," + path.joined(separator: ",") + ":!3400.00N/08400.00W>Internet position"
                first.line(position); clock += 1
                first.line("N0PEER>APRS,TCPIP*,qAC,OTHER:!3400.00N/08400.00W>Internet position")
                check(service.tools.history.recent.count == 2 && service.tools.sessionPacketCount == 2
                    && APRSPacketGroup.grouped(service.tools.history.recent).first?.copies == 2,
                    "Manager input retains every original reception while shared display grouping coalesces copies")
                check(service.tools.history.recent.allSatisfy { $0.receivedVia?.kind == .aprsIS }
                    && service.tools.history.stations["N0PEER"]?.lastRFHeardAt == nil
                    && service.tools.history.stations["N0PEER"]?.lastInternetHeardAt == clock
                    && alerts.isEmpty && watch.lastHeard.isEmpty,
                    "The actual network boundary establishes Internet provenance without RF watch/freshness evidence")
                let message = try APRSOutboundPacket.message(from: "N0PEER", to: "N0LOC-9", path: "", text: "Received on Internet", identifier: "1")
                first.line(message.tnc2)
                check(service.inbox.records.first?.receivedVia?.kind == .aprsIS && service.inbox.records.first?.direction == .received
                    && first.controls.count == 1 && rfRadio.dataPackets == 0,
                    "Incoming messages use the network inbox without submitting any Internet or RF acknowledgement")

                var rfSubmissions = 0
                let pending = try rfLink.inbox.sendMessage(from: rfLink.callsign, to: "N0PEER", path: "", text: "RF outbox sentinel",
                    route: rfLink.transmitRoute, send: { _ in rfSubmissions += 1 })
                for _ in 0..<100 where rfSubmissions == 0 { await Task.yield() }
                let rfRecord = rfLink.inbox.records.first { $0.id == pending }!
                let originalRFInbox = preferences.data(forKey: "directAPRSMessages")
                let acknowledgement = try APRSOutboundPacket.acknowledgement(from: "N0PEER", to: rfLink.callsign, path: "", identifier: rfRecord.identifier!)
                first.line(acknowledgement.tnc2)
                check(rfLink.inbox.records.first { $0.id == pending }?.delivery == .waiting && rfSubmissions == 1
                    && preferences.data(forKey: "directAPRSMessages") == originalRFInbox,
                    "An Internet ACK with matching RF endpoints/ID cannot complete, cancel or rewrite the separate RF outbox")
                let snapshot = server.aprsSnapshot(source: .aprsIS, supportsRadtel: true, supportsAPRSIS: true)
                check(snapshot.valid && snapshot.connected && snapshot.internet != nil && snapshot.service == nil
                    && snapshot.packetConnection == nil && snapshot.connectionHealth == nil && snapshot.kenwoodBands == nil
                    && snapshot.kenwoodMessages == nil && snapshot.radtel == nil && snapshot.path.isEmpty && snapshot.beaconBlocker != nil,
                    "Production phone snapshots carry no radio setup, sender, message composer context or transmit control payload")
                check(snapshot.packets.allSatisfy { $0.receivedVia?.kind == .aprsIS }
                    && snapshot.stations.allSatisfy { $0.lastRFHeardAt == nil && $0.positionReceivedVia?.kind == .aprsIS }
                    && (try! SkywaveRemote.frame(.aprs(snapshot))).count <= SkywaveRemote.maximumFrameSize + 4,
                    "The bounded phone wire retains actual network/position input and fits the established frame limit")
                service.tools.flushHistory()
                check(service.tools.storageError == nil, "Production Mac service persists its extended q-path archive")

                let host = NSHostingView(rootView: APRSISMapView(service: service).defaultAppStorage(preferences))
                let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1280, height: 950), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0; window.orderFront(nil)
                try await Task.sleep(for: .milliseconds(350)); host.layoutSubtreeIfNeeded()
                check(host.bounds.width == 1280 && host.bounds.height == 950, "Internet map fits its native test window")
                if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ".build/aprs-is-integration/map.png"))
                }
                window.contentView = nil; window.close()
                check(client.connected && first.cancellations == 0 && wires.count == 1 && first.controls.count == 1,
                    "Opening and closing the Mac Internet window preserves the same app-owned receive-only connection")

                let oldCallback = first.onEvent
                first.onEvent?(.closed("simulated network loss"))
                check(client.phase == .reconnecting && !service.tools.isReceiving && client.nextRetryAt != nil,
                    "Network loss ends current-session evidence and enters bounded retry state")
                clock = client.nextRetryAt!; client.checkTimeouts()
                check(wires.count == 2, "A retry deadline opens exactly one replacement fake Internet connection")
                oldCallback?(.bytes(Data((position + "\r\n").utf8)))
                let retained = service.tools.packetCount
                wires[1].connect()
                check(client.connected && client.packetCount == 0 && service.tools.sessionPacketCount == 0
                    && client.lastPacketAt == nil && service.tools.lastLivePacketAt == nil && service.tools.packetCount == retained,
                    "Reconnect preserves archives while clearing current packet evidence and ignoring old socket callbacks")
                let oldManagerCallback = client.onPacket
                service.stop()
                oldCallback?(.ready); oldCallback?(.bytes(Data((position + "\r\n").utf8)))
                oldManagerCallback?(APRSPacket(tnc2: position)!)
                clock += 3_600; client.checkTimeouts()
                check(!client.running && !service.tools.isReceiving && client.nextRetryAt == nil
                    && wires.count == 2 && service.tools.packetCount == retained,
                    "Stop invalidates socket/manager callbacks and reconnect deadlines without replaying history")
                check(kenwood.active && rfLink.radioConnected && rfRadio.commands.count == rfCommands && rfRadio.dataPackets == 0
                    && rfSubmissions == 1 && rfLink.inbox.records.first { $0.id == pending }?.delivery == .waiting
                    && Set(registry.leases.map(\.id)) == leases && radio.starts == 0,
                    "Internet startup, reception, UI close, retries and Stop preserve the other radio connection, ownership and pending work")
                check(protectedKeys.map { preferences.object(forKey: $0).map { String(describing: $0) } } == originalRFSettings,
                    "The Internet session does not overwrite saved radio source, port or transmit/ACK preferences")

                try service.start(configuration: configuration); wires[2].connect()
                NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
                clock += 3_600; client.checkTimeouts()
                check(!client.running && !service.tools.isReceiving && wires.count == 3 && client.nextRetryAt == nil,
                    "Mac sleep explicitly ends Internet reception and cannot silently reconnect")
                check(wires.allSatisfy { $0.controls.allSatisfy { $0.hasPrefix("user ") && $0.contains(" pass -1 ") } },
                    "Every outbound network operation in the manager flow is a fixed receive-only login")
                kenwood.stop()
                print("PASS: \(checks) native APRS-IS manager/server/UI safety checks; fake Internet/radio transports, isolated preferences and no physical RF or APRS server connection.")
                finished = true
            } catch { preconditionFailure("APRS-IS integration check failed: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
