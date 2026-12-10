import AppKit
import Foundation
@testable import SkywaveSDR

@MainActor private final class ServiceMemoryCredentials: APRSISCredentialStorage {
    let passcode = try! APRSISPasscode("12345")
    var reads = 0
    func load(baseCallsign: String) throws -> APRSISPasscode? { reads += 1; return passcode }
    func save(_ passcode: APRSISPasscode, baseCallsign: String) throws {}
    func remove(baseCallsign: String) throws {}
}

@MainActor private final class ServiceInternetWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var callsign = ""
    var packets: [APRSISOutboundPacket] = []
    var starts = 0
    var controls = 0
    func start(host: String, port: UInt16) { starts += 1 }
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) { callsign = configuration.callsign; completion(nil) }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) { callsign = configuration.callsign; completion(nil) }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) { controls += 1; completion(nil) }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        packets.append(packet); completion(.success(()))
    }
    func cancel() {}
    func line(_ text: String) { onEvent?(.bytes(Data((text + "\r\n").utf8))) }
    func connected(verified: Bool = true) {
        onEvent?(.ready); line("# javAPRSSrvr service-QA")
        line("# logresp \(callsign) \(verified ? "verified" : "unverified"), server SERVICE-QA")
    }
    func personal(_ text: String, from: String = "N0PEER") {
        line("\(from)>APRS,TCPIP*::\(callsign.padding(toLength: 9, withPad: " ", startingAt: 0)):\(text)")
    }
}

@MainActor private protocol InternetService: AnyObject {
    var client: APRSISSession { get }
    var transmitter: APRSISTransmitController { get }
    var tools: APRSLocalToolsStore { get }
    var inbox: APRSMessageInbox { get }
    var settings: APRSISSettings { get set }
    func connect() throws
    func stop(reason: String)
    func applyMapArea(range: APRSISSubscription.Range) throws
}
extension MacAPRSISService: InternetService {}
extension PhoneAPRSISService: InternetService {}

@MainActor private final class ServiceCompletion { var done = false }

@_cdecl("aprs_is_transmit_service_check_main") func internetTransmitServiceMain() -> Int32 {
    MainActor.assumeIsolated {
        let completion = ServiceCompletion()
        Task { @MainActor in
            do { try await runServiceChecks(); completion.done = true }
            catch { preconditionFailure("APRS-IS service integration failed: \(error)") }
        }
        let deadline = Date().addingTimeInterval(20)
        while !completion.done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        precondition(completion.done, "APRS-IS service integration timed out")
        return 0
    }
}

@MainActor private func runServiceChecks() async throws {
    var checks = 0
    func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); checks += 1 }
    func rejects(_ message: String, _ action: () throws -> Void) {
        do { try action(); preconditionFailure(message) } catch { checks += 1 }
    }
    func spin() async { for _ in 0..<50 { await Task.yield() } }
    let suite = "APRSISTransmitServicesQA." + UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    preferences.set("N0RF-9", forKey: "aprsStationCallsign")
    preferences.set("WIDE2-1", forKey: "aprsTransmitPath")
    preferences.set("N0RF-7", forKey: "bbLinkCallsign")
    preferences.set("WIDE1-1", forKey: "bbLinkPath")
    let protected = ["aprsStationCallsign", "aprsTransmitPath", "bbLinkCallsign", "bbLinkPath"]
    let beforeRadio = protected.map { preferences.string(forKey: $0) }
    let macWire = ServiceInternetWire(), phoneWire = ServiceInternetWire()
    let macClient = APRSISSession(transportFactory: { macWire }, automaticMonitoring: false, minimumPacketInterval: .zero)
    let phoneClient = APRSISSession(transportFactory: { phoneWire }, automaticMonitoring: false, minimumPacketInterval: .zero)
    let macMemory = ServiceMemoryCredentials(), phoneMemory = ServiceMemoryCredentials()
    let mac = MacAPRSISService(client: macClient, preferences: preferences, observesLifecycle: false,
        credentials: APRSISCredentialStore(storage: macMemory))
    let phone = PhoneAPRSISService(client: phoneClient, preferences: preferences,
        credentials: APRSISCredentialStore(storage: phoneMemory))
    check(macMemory.reads == 0 && phoneMemory.reads == 0 && macWire.starts == 0 && phoneWire.starts == 0,
          "Default production services do not read credentials or connect while receive-only")
    let cases: [(any InternetService, ServiceInternetWire, ServiceMemoryCredentials, String)] = [
        (mac, macWire, macMemory, "N0MAC-IS"), (phone, phoneWire, phoneMemory, "N0PHONE-I"),
    ]
    for (service, wire, memory, call) in cases {
        service.settings.callsign = call; service.settings.useArea = false; service.settings.callsigns = "N0PEER"
        service.settings.accessMode = .transmit
        try service.connect(); wire.connected()
        check(service.client.transmitReady && service.transmitter.ready && service.tools.isReceiving && memory.reads > 0,
              "The production service resolves an injected base-call credential and reaches verified transmit readiness")
        let position = try APRSPositionFix(source: .manual, provider: "Manual QA", latitude: 40, longitude: -75,
            timestamp: .now, receivedAt: .now)
        let beacon = try service.transmitter.prepareBeacon(position: position, symbol: "A#", comment: "QA")
        try await service.transmitter.submitBeacon(beacon)
        check(wire.packets.count == 1 && wire.packets[0].kind == .beacon && wire.packets[0].source == call,
              "Reviewed production-service beacon reaches only its typed Internet writer")
        check(service.client.packetCount == 0 && service.tools.history.stations.isEmpty && service.inbox.records.isEmpty,
              "Outgoing beacon is not echoed into received packet, station or inbox counts")
        let own = service.transmitter.submittedBeacon(for: call)
        check(own?.source == call && own?.symbol == "A#" && own?.position == APRSPosition(latitude: 40, longitude: -75),
              "Production service exposes a display-only local submission with the actual outgoing position")

        if let mac = service as? MacAPRSISService {
            let snapshot = mac.snapshot()
            check(snapshot.valid && snapshot.internet?.submittedBeacon == own && snapshot.stations.isEmpty && snapshot.packets.isEmpty,
                  "Through Mac relays the bounded submitted position without making up received stations or packets")
            var document = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as! [String: Any]
            var internet = document["internet"] as! [String: Any]
            internet.removeValue(forKey: "submittedBeacon"); document["internet"] = internet
            let legacy = try JSONDecoder().decode(RemoteAPRSState.self, from: JSONSerialization.data(withJSONObject: document))
            check(legacy.valid && legacy.internet?.submittedBeacon == nil,
                  "A legacy Mac Internet snapshot without the optional submitted position remains compatible")
            let object = RemoteAPRSStation(id: "OBJECT · " + call, source: call, heardAt: .now,
                latitude: 42, longitude: -76, positionAt: .now, detail: "Object from the same reporter", weather: "")
            let objectSnapshot = RemoteAPRSState(revision: 1, receiver: snapshot.receiver, status: snapshot.status,
                connected: true, callsign: call, path: "", beaconBlocker: snapshot.beaconBlocker,
                stations: [object], packets: [], origin: "aprsIS", internet: snapshot.internet)
            check(objectSnapshot.valid && objectSnapshot.receivedPositionTime(forStation: call) == nil
                && APRSMapFilter().submittedBeacon(own, latestReceivedAt: objectSnapshot.receivedPositionTime(forStation: call), at: .now) == own,
                  "A newer object from the same reporter cannot hide that reporter's submitted station position")
            var mismatched = snapshot
            mismatched.internet?.submittedBeacon = .init(source: "N0OTHER-I", position: .init(latitude: 40, longitude: -75), symbol: "/>", submittedAt: .now)
            check(!mismatched.valid, "A relayed submission cannot claim a different current station identity")
        }
        let review = try service.transmitter.prepareMessage(to: "N0PEER-I", text: "service test")
        let starts = wire.starts
        try service.applyMapArea(range: .init(center: .init(latitude: 41, longitude: -74), radiusKM: 25))
        check(wire.starts == starts && service.transmitter.reviewProblem(review) == nil,
              "Live incoming-feed changes retain the verified socket and reviewed outgoing station")
        let id = try service.transmitter.confirmSend(review); await spin()
        check(wire.packets.last?.kind == .message && service.transmitter.records.first?.id == id
            && service.transmitter.records.first?.delivery == .awaitingAcknowledgement,
              "Actual service outbox waits for a recipient acknowledgement after Internet submission")
        check(service.client.packetCount == 0 && service.inbox.records.isEmpty,
              "Outgoing messages also leave received accounting untouched")
        wire.personal("ack\(review.identifier)", from: review.to); await spin()
        check(service.transmitter.records.first?.delivery == .acknowledged && service.client.packetCount == 1,
              "Incoming ACK through the real service reception pipeline updates only the matching Internet outbox")
        service.transmitter.automaticAcknowledgements = true
        wire.personal("received personal message{Z1"); await spin()
        check(wire.packets.last?.kind == .acknowledgement && service.inbox.records.contains { $0.direction == .received && $0.text == "received personal message" },
              "Receive-only legacy inbox and explicit Internet ACK controller cooperate without RF send callbacks")
        let pending = try service.transmitter.prepareMessage(to: "N0PEER", text: "stop test")
        _ = try service.transmitter.confirmSend(pending); await spin()
        let invalidated = try service.transmitter.prepareMessage(to: "N0PEER", text: "review invalidation")
        if let phone = service as? PhoneAPRSISService { phone.setForeground(false) }
        else { service.stop(reason: "Simulated Mac stop/sleep") }
        let submitted = wire.packets.count
        check(!service.client.running && !service.transmitter.ready && !service.transmitter.hasPending
            && !service.transmitter.automaticAcknowledgements && service.client.authenticationStatus == .receiveOnly,
              "Stop/background clears active authorization, reviews, retries and per-connection ACK opt-in")
        rejects("Stopped service rejects its pending review") { _ = try service.transmitter.confirmSend(invalidated) }
        if let phone = service as? PhoneAPRSISService {
            phone.setForeground(true)
            check(!phone.client.running && !phone.transmitter.hasPending, "Returning to foreground never reconnects or resumes outgoing attempts")
        }
        await spin(); check(wire.packets.count == submitted, "No extra writes occur after service stop/background")
        let reads = memory.reads
        service.settings.accessMode = .receiveOnly
        try service.connect(); wire.connected()
        check(!service.transmitter.ready && memory.reads == reads, "Receive-only reconnect does not access the injected credential or enable sending")
        rejects("Receive-only production service rejects message preparation") { _ = try service.transmitter.prepareMessage(to: "N0PEER", text: "blocked") }
        service.stop(reason: "Switch access")
        service.settings.accessMode = .transmit
        try service.connect(); wire.connected(verified: false)
        check(service.client.connected && !service.transmitter.ready
            && service.client.authenticationStatus == .passcodeRejected, "Rejected login can receive but cannot use Internet transmit controls")
        service.stop(reason: "End QA")
    }
    check(mac.transmitter.records.count > 0 && phone.transmitter.records.count > 0
        && mac.transmitter.records.allSatisfy { $0.from == "N0MAC-IS" }
        && phone.transmitter.records.allSatisfy { $0.from == "N0PHONE-I" },
          "Mac and direct-phone outgoing history remain separate even with shared test preferences")
    for (service, wire, _, call) in cases {
        service.settings.accessMode = .transmit
        try service.connect(); wire.connected()
        let automatic = service.transmitter.automatic
        automatic.draft.latitude = "40"; automatic.draft.longitude = "-75"
        automatic.draft.intervalMinutes = 1; automatic.draft.sessionMinutes = 15
        let review = try automatic.prepareReview()
        let before = wire.packets.count
        check(!automatic.armed && wire.packets.count == before,
              "Production service preparing an automatic session never sends or arms it")
        try automatic.start(review, confirmed: true); await spin()
        check(automatic.armed && automatic.submitted == 1 && wire.packets.count == before + 1
            && wire.packets.last?.source == call && wire.packets.last?.kind == .beacon,
              "Explicitly armed production Mac and phone sessions submit only through their typed Internet writer")
        check(service.transmitter.beaconHistory.records.contains { $0.source == call && $0.origin == .automatic && $0.status == .submitted },
              "The real service persists an automatic submission in its own outgoing beacon history")
        if let phone = service as? PhoneAPRSISService { phone.setForeground(false) }
        else { service.stop(reason: "Simulated Mac sleep during automatic session") }
        let after = wire.packets.count
        check(!automatic.armed && !automatic.tracking && !service.client.running,
              "Production background/sleep shutdown disarms automatic sessions and stops device tracking")
        if let phone = service as? PhoneAPRSISService { phone.setForeground(true) }
        await spin(); automatic.tick(); await spin()
        check(!automatic.armed && wire.packets.count == after && !service.client.running,
              "Production services never restart automatic beaconing or reconnect on foreground return")
    }
    let snapshot = mac.snapshot()
    check(snapshot.beaconBlocker != nil && snapshot.origin == "aprsIS" && snapshot.path.isEmpty,
          "Through Mac Internet snapshot retains a read-only blocker and no RF path")
    let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as! [String: Any]
    check(json["passcode"] == nil && json["credentials"] == nil,
          "Paired snapshot exposes station/status but no credential fields")
    let savedMacSettings = mac.settings
    mac.settings.callsign = "n0mac-is"; mac.settings.useArea = true; mac.settings.latitude = "invalid"
    check(!mac.client.running && mac.snapshot().valid && mac.snapshot().internet?.submittedBeacon?.source == "N0MAC-IS",
          "Disconnected lowercase station with an invalid edited receive area keeps its canonical submitted marker and a valid relay")
    mac.settings.callsign = "N0OTHER-I"
    check(mac.snapshot().valid && mac.snapshot().internet?.submittedBeacon == nil,
          "Switching account identity cannot relay another callsign's saved submission")
    mac.settings = savedMacSettings
    check(protected.map { preferences.string(forKey: $0) } == beforeRadio,
          "Internet beacons/messages leave existing radio identity and path preferences unchanged")
    print("PASS: \(checks) actual Mac and exact-phone APRS-IS transmit-service integration checks; injected credentials/writers, received accounting, live filters, incoming ACK pipeline, automatic sessions/history/lifecycle, RO/rejected access, separate outboxes and read-only legacy relay. No Keychain, public network or RF.")
}
