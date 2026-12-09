import AppKit
import Foundation
import Security
@testable import SkywaveSDR

@MainActor private final class MemoryCredentials: APRSISCredentialStorage {
    var values: [String: APRSISPasscode] = [:]
    var reads: [String] = []
    var saves: [String] = []
    var removals: [String] = []
    var unavailable = false
    func load(baseCallsign: String) throws -> APRSISPasscode? {
        reads.append(baseCallsign)
        if unavailable { throw APRSISCredentialError.keychain }
        return values[baseCallsign]
    }
    func save(_ passcode: APRSISPasscode, baseCallsign: String) throws {
        if unavailable { throw APRSISCredentialError.keychain }
        saves.append(baseCallsign); values[baseCallsign] = passcode
    }
    func remove(baseCallsign: String) throws {
        if unavailable { throw APRSISCredentialError.keychain }
        removals.append(baseCallsign); values.removeValue(forKey: baseCallsign)
    }
}

@MainActor private final class StationWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var logins: [String] = []
    var controls: [String] = []
    var cancellations = 0
    func start(host: String, port: UInt16) {}
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        login(configuration: configuration, version: version, passcode: nil, completion: completion)
    }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do { logins.append(try configuration.loginLine(version: version, passcode: passcode)); completion(nil) }
        catch { completion(error.localizedDescription) }
    }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do { controls.append(try subscription.controlLine()); completion(nil) }
        catch { completion(error.localizedDescription) }
    }
    func cancel() { cancellations += 1 }
    func line(_ value: String) { onEvent?(.bytes(Data((value + "\r\n").utf8))) }
    func identify() { onEvent?(.ready); line("# aprsc station-setup-QA") }
    func accept(_ call: String, verified: Bool = true) {
        line("# logresp \(call) \(verified ? "verified" : "unverified"), server STATION-QA")
    }
}

@MainActor private final class StationWires {
    var values: [StationWire] = []
    func make() -> StationWire { let wire = StationWire(); values.append(wire); return wire }
    var last: StationWire { values.last! }
}

@MainActor private protocol StationService: AnyObject {
    var client: APRSISSession { get }
    var settings: APRSISSettings { get set }
    var activeConfiguration: APRSISConfiguration? { get }
    var credentials: APRSISCredentialStore { get }
    var tools: APRSLocalToolsStore { get }
    var inbox: APRSMessageInbox { get }
    var feedPresets: APRSISFeedPresetStore { get }
    var connectBlocker: String? { get }
    var liveFeedProblem: String? { get }
    func connect() throws
    func applyFeed() throws
    func applyMapArea(range: APRSISSubscription.Range) throws
    func loadFeedPreset(id: UUID) throws
    func stop(reason: String)
}
extension MacAPRSISService: StationService {}
extension PhoneAPRSISService: StationService {}

@_cdecl("aprs_is_station_setup_check_main") func aprsISStationSetupCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        do { try runChecks(); return 0 }
        catch { preconditionFailure("Station setup integration failed: \(error)") }
    }
}

@MainActor private func runChecks() throws {
    var checks = 0
    func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
    func rejects(_ message: String, _ action: () throws -> Void) {
        do { try action(); preconditionFailure(message) } catch { checks += 1 }
    }
    let encoder = JSONEncoder(), decoder = JSONDecoder(), secret = "24680"
    let macAttributes = try APRSISKeychainCredentialStorage(scope: .mac).attributes(baseCallsign: " n0qa-is ")
    let phoneAttributes = try APRSISKeychainCredentialStorage(scope: .phone).attributes(baseCallsign: "N0QA-7")
    check(macAttributes[kSecAttrAccount as String] as? String == "N0QA"
          && phoneAttributes[kSecAttrAccount as String] as? String == "N0QA", "Keychain accounts normalize only the shared base callsign")
    check(macAttributes[kSecAttrService as String] as? String != phoneAttributes[kSecAttrService as String] as? String,
          "Mac and phone credentials have distinct service scopes")
    check(macAttributes[kSecAttrSynchronizable as String] as? Bool == false
          && phoneAttributes[kSecAttrSynchronizable as String] as? Bool == false,
          "Both device scopes explicitly disable credential synchronization")
    check(macAttributes[kSecValueData as String] == nil && phoneAttributes[kSecValueData as String] == nil,
          "Inspecting Keychain policy exposes no credential data and performs no Security call")

    for label in ["Mac", "phone"] {
        let suite = "APRSISStationSetupQA." + UUID().uuidString, prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let backing = MemoryCredentials()
        let credentials = APRSISCredentialStore(storage: backing), wires = StationWires()
        let session = APRSISSession(transportFactory: { wires.make() }, automaticMonitoring: false)
        let settingsKey = label == "Mac" ? MacAPRSISService.settingsKey : PhoneAPRSISService.settingsKey
        var old = APRSISSettings(); old.callsign = label == "Mac" ? "N0MAC-IS" : "N0PHN-IP"
        old.useArea = false; old.callsigns = "N0PEER"; old.useCustomServer = true; old.host = "example.invalid"
        var legacy = try JSONSerialization.jsonObject(with: encoder.encode(old)) as! [String: Any]
        legacy.removeValue(forKey: "accessMode")
        prefs.set(try JSONSerialization.data(withJSONObject: legacy), forKey: settingsKey)
        let service: any StationService = label == "Mac"
            ? MacAPRSISService(client: session, preferences: prefs, observesLifecycle: false, credentials: credentials)
            : PhoneAPRSISService(client: session, preferences: prefs, credentials: credentials)
        check(service.settings == old && service.settings.accessMode == .receiveOnly,
              "\(label): legacy persisted fields migrate intact and retain Receive Only")
        check(backing.reads.isEmpty && backing.saves.isEmpty && wires.values.isEmpty,
              "\(label): construction does not consult Keychain for Receive Only or start a connection")
        try credentials.save(secret, callsign: old.callsign)
        check(backing.saves.last == (label == "Mac" ? "N0MAC" : "N0PHN"), "\(label): saved credential is scoped to normalized base callsign")
        let reads = backing.reads.count
        try service.connect(); wires.last.identify(); wires.last.accept(old.callsign)
        check(service.client.connected && service.tools.isReceiving && !service.client.transmitReady,
              "\(label): server-verified response cannot override Receive Only")
        check(wires.last.logins.count == 1 && wires.last.logins[0].contains(" pass -1 ") && backing.reads.count == reads,
              "\(label): Receive Only neither reads nor submits the stored credential")
        service.stop(reason: "test completed")
        check(!service.client.transmitReady && !service.tools.isReceiving && service.client.configuration == nil,
              "\(label): stopping removes active readiness and reception")

        service.settings.accessMode = .transmit
        check(service.connectBlocker == nil, "\(label): selecting transmit refreshes stored metadata without connecting")
        try service.connect(); wires.last.identify()
        check(!service.client.transmitReady && service.client.authenticationStatus == .verifying,
              "\(label): submitting an issued credential is not yet verification")
        check(wires.last.logins[0].contains(" pass \(secret) "), "\(label): explicit transmit login uses the injected credential")
        wires.last.accept(old.callsign)
        check(service.client.transmitReady && service.client.authenticationStatus == .transmitReady && service.tools.isReceiving,
              "\(label): matching verified response establishes readiness and ordinary reception")
        let authorized = service.activeConfiguration!, count = wires.values.count, wire = wires.last
        service.settings.callsigns = "N0NEXT"
        try service.applyFeed()
        let expectedLiveFilter = try service.activeConfiguration!.effectiveSubscription.controlLine()
        check(wire.controls.last == expectedLiveFilter && wires.values.count == count && wire.cancellations == 0
              && service.client.transmitReady && service.activeConfiguration?.accessMode == .transmit,
              "\(label): live feed updates preserve verification, identity and the same socket")
        try service.applyMapArea(range: .init(center: .init(latitude: 33.7, longitude: -84.4), radiusKM: 25))
        check(service.client.transmitReady && service.activeConfiguration?.callsign == authorized.callsign
              && service.activeConfiguration?.accessMode == .transmit && wires.values.count == count,
              "\(label): map area requests retain active authorization")
        let preset = try service.feedPresets.save(name: "Other area", subscription: .init(range: nil, callsigns: ["N0SAVED"]))
        let before = wire.controls.count
        try service.loadFeedPreset(id: preset)
        check(service.settings.accessMode == .transmit && service.settings.callsign == authorized.callsign
              && service.settings.host == authorized.host && service.settings.callsigns == "N0SAVED"
              && wire.controls.count == before && service.client.transmitReady,
              "\(label): preset loads stage only incoming feed fields, retaining login and access")
        let presetData = try encoder.encode(service.feedPresets.presets)
        check(!String(decoding: presetData, as: UTF8.self).contains(secret)
              && !String(decoding: presetData, as: UTF8.self).contains("accessMode"),
              "\(label): presets contain no credential or authorization selection")
        let goodDraft = service.settings
        service.settings.accessMode = .receiveOnly
        rejects("\(label): live Apply cannot change the access mode") { try service.applyFeed() }
        check(service.client.transmitReady && service.client.configuration?.accessMode == .transmit,
              "\(label): unapplied settings cannot mutate the established session authorization")
        service.settings = goodDraft
        service.settings.callsign = "N0OTHER-7"
        rejects("\(label): live Apply cannot change station identity") { try service.applyFeed() }
        service.settings = goodDraft
        wire.line("N0PEER>APRS::\(old.callsign.padding(toLength: 9, withPad: " ", startingAt: 0)):hello{42")
        check(wire.logins.count == 1 && wire.controls.count == before && service.inbox.records.count == 1,
              "\(label): verified login alone never enables automatic message/ACK transmission")
        if let mac = service as? MacAPRSISService {
            let snapshot = try encoder.encode(mac.snapshot())
            check(!String(decoding: snapshot, as: UTF8.self).contains(secret), "Mac remote snapshots omit the credential")
            check(mac.snapshot().beaconBlocker != nil, "Mac remote peers remain blocked from Internet beacon transmission")
        }
        let persisted = prefs.data(forKey: settingsKey)!
        check(try decoder.decode(APRSISSettings.self, from: persisted).accessMode == .transmit,
              "\(label): explicit access selection persists across launch")
        check(!String(decoding: persisted, as: UTF8.self).contains(secret), "\(label): persisted connection settings contain no credential")
        let preferenceArchive = try PropertyListSerialization.data(fromPropertyList: prefs.persistentDomain(forName: suite) ?? [:], format: .binary, options: 0)
        check(preferenceArchive.range(of: Data(secret.utf8)) == nil, "\(label): the complete isolated preference domain contains no credential")
        let freshWires = StationWires()
        let freshSession = APRSISSession(transportFactory: { freshWires.make() }, automaticMonitoring: false)
        let freshBacking = MemoryCredentials()
        let freshCredentials = APRSISCredentialStore(storage: freshBacking)
        let restored: any StationService = label == "Mac"
            ? MacAPRSISService(client: freshSession, preferences: prefs, observesLifecycle: false, credentials: freshCredentials)
            : PhoneAPRSISService(client: freshSession, preferences: prefs, credentials: freshCredentials)
        check(restored.settings == service.settings && restored.settings.accessMode == .transmit,
              "\(label): a new service restores the explicit mode and every saved setting")
        check(restored.connectBlocker != nil && freshWires.values.isEmpty && !restored.client.transmitReady,
              "\(label): restored mode alone cannot authorize a new session or missing credential")
        try freshCredentials.save(secret, callsign: old.callsign)
        freshBacking.values.removeAll()
        rejects("\(label): a first connection rechecks cached credential existence") { try restored.connect() }
        check(restored.activeConfiguration == nil && freshWires.values.isEmpty,
              "\(label): missing credential cannot publish an active identity for a never-started service")
        let stale = wire.onEvent
        if let phone = service as? PhoneAPRSISService {
            phone.setForeground(false)
            check(!phone.foreground && !phone.client.transmitReady && phone.connectBlocker != nil,
                  "Phone backgrounding clears readiness and blocks direct connections")
            phone.setForeground(true)
            check(wires.values.count == count && !phone.client.running, "Phone foreground return cannot reconnect automatically")
        } else { service.stop(reason: "authorization ended") }
        stale?(.bytes(Data("# logresp \(old.callsign) verified, server LATE\r\n".utf8)))
        check(!service.client.transmitReady && !service.client.connected, "\(label): stale verification cannot restore a stopped session")

        try service.connect(); wires.last.identify(); wires.last.accept(old.callsign, verified: false)
        check(service.client.connected && service.tools.isReceiving && !service.client.transmitReady
              && service.client.authenticationStatus == .passcodeRejected,
              "\(label): rejected passcode remains visibly receive-only")
        service.stop(reason: "rejected login test ended")
        try service.connect(); wires.last.identify(); wires.last.accept("N0WRONG-7")
        check(service.client.phase == .attention && !service.client.transmitReady,
              "\(label): wrong server identity never authorizes or retries indefinitely")
        service.stop(reason: "mismatched identity ended")
        let base = try APRSISCredentialStore.baseCallsign(old.callsign)
        credentials.refresh(callsign: old.callsign)
        backing.values.removeValue(forKey: base)
        let transports = wires.values.count, priorConfiguration = service.activeConfiguration
        rejects("\(label): removed backing credential cannot use cached stored metadata") { try service.connect() }
        check(wires.values.count == transports && !service.client.running && credentials.state == .missing
              && service.activeConfiguration == priorConfiguration,
              "\(label): credential disappearance fails before opening a socket")
        try credentials.save(secret, callsign: old.callsign)
        backing.unavailable = true
        rejects("\(label): unavailable Keychain prevents transmit connect") { try service.connect() }
        check(wires.values.count == transports && credentials.state == .unavailable && service.connectBlocker != nil,
              "\(label): storage access errors cannot retain ready state or open a connection")
        backing.unavailable = false
        credentials.refresh(callsign: old.callsign)
        check(credentials.state == .stored && service.connectBlocker == nil && wires.values.count == transports,
              "\(label): explicit stored-code retry recovers metadata without connecting")
        backing.unavailable = true
        service.settings.accessMode = .receiveOnly
        try service.connect(); wires.last.identify(); wires.last.accept(old.callsign, verified: false)
        check(service.client.connected && !service.client.transmitReady,
              "\(label): Receive Only stays usable independently of transmit credential recovery")
        service.stop(reason: "station setup checks ended")
    }
    print("PASS: \(checks) production Mac/phone station setup assertions; legacy Receive Only, injected passcodes, verified/rejected identity, explicit live filters, preset isolation, no credential persistence/snapshot leak and lifecycle invalidation. No real Keychain, notifications, public network or RF.")
}
