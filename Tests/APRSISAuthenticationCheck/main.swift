import Foundation

@MainActor private final class TestClock {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval) { date = date.addingTimeInterval(seconds) }
}

@MainActor private final class LoginTransport: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var logins: [String] = []
    var filters: [String] = []
    var cancellations = 0
    var automaticLoginCompletion = true
    var loginCompletions: [@MainActor @Sendable (String?) -> Void] = []
    func start(host: String, port: UInt16) {}
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        login(configuration: configuration, version: version, passcode: nil, completion: completion)
    }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do {
            logins.append(try configuration.loginLine(version: version, passcode: passcode))
            if automaticLoginCompletion { completion(nil) } else { loginCompletions.append(completion) }
        }
        catch { completion(error.localizedDescription) }
    }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do { filters.append(try subscription.controlLine()); completion(nil) }
        catch { completion(error.localizedDescription) }
    }
    func cancel() { cancellations += 1 }
    func identify() { onEvent?(.ready); line("# aprsc authentication-QA") }
    func line(_ value: String) { onEvent?(.bytes(Data((value + "\r\n").utf8))) }
}

@MainActor private final class LegacyLoginTransport: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var logins = 0
    func start(host: String, port: UInt16) {}
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) { logins += 1; completion(nil) }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) { completion(nil) }
    func cancel() {}
}

@MainActor private final class Fixture {
    let clock = TestClock()
    var wires: [LoginTransport] = []
    var packets: [APRSPacket] = []
    lazy var session = APRSISSession(transportFactory: { [unowned self] in
        let wire = LoginTransport(); wires.append(wire); return wire
    }, now: { [unowned self] in clock.date }, automaticMonitoring: false)
    var wire: LoginTransport { wires.last! }
    func start(_ configuration: APRSISConfiguration, passcode: APRSISPasscode? = nil) throws {
        session.onPacket = { [unowned self] in packets.append($0) }
        try session.start(configuration: configuration, version: "auth-QA", passcode: passcode)
    }
    func accept(_ text: String = "verified", callsign: String = "N0QA-IS") {
        wire.line("# logresp \(callsign) \(text), server T2QA")
    }
}

@main @MainActor struct APRSISAuthenticationChecks {
    static func main() throws {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        func rejects(_ message: String, _ action: () throws -> Void) {
            do { try action(); preconditionFailure(message) } catch { checks += 1 }
        }
        let passcode = try APRSISPasscode("12345")
        check(passcode.stringValue == "12345", "Entered credentials retain their login value")
        check(try APRSISPasscode("0").stringValue == "0", "The lower credential boundary is accepted")
        check(try APRSISPasscode("32767").stringValue == "32767", "The upper credential boundary is accepted")
        check(try APRSISPasscode(" 00123\n").stringValue == "123", "Pasted surrounding whitespace and decimal leading zeros normalize")
        check(!String(describing: passcode).contains("12345") && !String(reflecting: passcode).contains("12345"), "Normal and debug descriptions redact the credential")
        for invalid in ["", "-1", "+1", "32768", "99999", "000001", "12 34", "12\r\nuser BAD", "１２３", "1.5"] {
            rejects("Malformed credentials cannot enter login text") { _ = try APRSISPasscode(invalid) }
        }

        let range = APRSISSubscription.Range(center: .init(latitude: 33.7, longitude: -84.4), radiusKM: 50)
        let feed = APRSISSubscription(range: range)
        var readOnly = APRSISConfiguration(callsign: "n0qa-is", subscription: feed)
        var transmit = readOnly; transmit.accessMode = .transmit
        check(readOnly.accessMode == .receiveOnly && APRSISSettings().accessMode == .receiveOnly, "New preferences and configurations are receive only")
        check(try readOnly.loginLine(version: "QA", passcode: passcode).contains(" pass -1 "), "Receive Only cannot accidentally use a provided credential")
        check(try transmit.validated().accessMode == .transmit, "Normalization preserves the explicit transmit selection")
        rejects("Transmit configuration needs an explicit credential") { _ = try transmit.loginLine(version: "QA") }
        let login = try transmit.loginLine(version: "QA", passcode: passcode)
        check(login.hasPrefix("user N0QA-IS pass 12345 ") && login.hasSuffix("\r\n") && login.utf8.count <= 512, "Verified login uses normalized Internet SSID and bounded TNC2 control line")
        rejects("Transmit versions cannot inject extra protocol commands") { _ = try transmit.loginLine(version: "QA\r\nBAD", passcode: passcode) }
        rejects("Alphabetic Internet suffix does not weaken RF address rules") { _ = try APRSAddress("N0QA-IS") }
        check(try APRSISCallsign.normalized("N0QA-IS") == "N0QA-IS", "Alphabetic suffix remains valid for Internet login")

        let encoder = JSONEncoder(), decoder = JSONDecoder()
        func legacy<T: Encodable>(_ value: T) throws -> Data {
            var object = try JSONSerialization.jsonObject(with: encoder.encode(value)) as! [String: Any]
            object.removeValue(forKey: "accessMode")
            return try JSONSerialization.data(withJSONObject: object)
        }
        let oldConfiguration = try decoder.decode(APRSISConfiguration.self, from: legacy(transmit))
        check(oldConfiguration.accessMode == .receiveOnly && oldConfiguration.callsign == transmit.callsign, "Legacy configuration migrates without enabling transmit")
        var settings = APRSISSettings(); settings.callsign = "N0QA-IS"; settings.latitude = "33.7"; settings.longitude = "-84.4"
        settings.radiusKM = 50; settings.accessMode = .transmit
        let oldSettings = try decoder.decode(APRSISSettings.self, from: legacy(settings))
        check(oldSettings.accessMode == .receiveOnly && oldSettings.callsign == settings.callsign && oldSettings.radiusKM == 50, "Legacy settings retain station/feed fields and default to Receive Only")
        check(try decoder.decode(APRSISSettings.self, from: encoder.encode(settings)) == settings, "Explicit transmit settings round trip without a credential")
        let saved = String(data: try encoder.encode(settings), encoding: .utf8)!
        check(!saved.contains("12345") && !saved.lowercased().contains("passcode"), "Saved settings never include passcode data")
        let active = try settings.configuration
        var changed = settings; changed.accessMode = .receiveOnly
        rejects("Changing transmit access requires reconnecting") { _ = try changed.liveConfiguration(matching: active) }
        changed = settings; changed.radiusKM = 100
        check(try changed.liveConfiguration(matching: active).accessMode == .transmit, "Live feed edits retain the current access selection")
        check(try settings.applying(subscription: .init(range: nil, callsigns: ["N0PEER"])).accessMode == .transmit, "Loading a feed never changes station access")

        let ro = Fixture(); try ro.start(readOnly)
        check(!ro.session.transmitReady && ro.session.authenticationStatus == .receiveOnly, "Receive-only Start has no transmit readiness")
        ro.wire.identify(); ro.accept()
        check(ro.session.connected && !ro.session.transmitReady && ro.session.authenticationStatus == .receiveOnly, "A server-reported verified response cannot override Receive Only")
        ro.session.stop()
        check(!ro.session.connected && !ro.session.transmitReady, "Stopping clears a receive-only session")

        let missing = Fixture()
        rejects("No credential cannot open a transmit login") { try missing.start(transmit) }
        check(missing.wires.isEmpty && !missing.session.transmitReady, "Missing credential fails before opening any transport")
        let tx = Fixture(); try tx.start(transmit, passcode: passcode)
        check(!tx.session.transmitReady && tx.session.authenticationStatus == .verifying, "Explicit transmit waits for server verification")
        tx.wire.identify()
        check(tx.wire.logins.count == 1 && tx.wire.logins[0].contains(" pass 12345 ") && !tx.session.transmitReady, "Sending a login is not authorization")
        tx.accept()
        check(tx.session.connected && tx.session.transmitReady && tx.session.authenticationStatus == .transmitReady, "Only matching verified login unlocks transmit readiness")
        check(tx.session.authenticationStatus.label == "Transmit Ready", "User-facing readiness is explicit")
        tx.wire.line("N0PEER>APRS:>authentication fixture")
        check(tx.packets.count == 1 && tx.packets[0].receivedVia?.kind == .aprsIS, "Verified authentication preserves ordinary Internet reception")
        try tx.session.updateSubscription(.init(range: .init(center: range.center, radiusKM: 100)))
        check(tx.wire.filters.count == 1 && tx.session.transmitReady && tx.wires.count == 1, "Live feed change preserves verification and current socket")
        let stale = tx.wire.onEvent
        tx.session.stop()
        check(!tx.session.transmitReady && tx.session.authenticationStatus == .receiveOnly && tx.session.configuration == nil, "Stop removes connection identity and readiness")
        stale?(.bytes(Data("# logresp N0QA-IS verified, server LATE\r\n".utf8)))
        check(!tx.session.transmitReady && tx.session.phase == .stopped, "Late verification cannot restore stopped authorization")
        rejects("A later Start cannot reuse a previous run's credential") { try tx.start(transmit) }
        check(tx.wires.count == 1, "An erased run credential never creates a new login")

        let rejected = Fixture(); try rejected.start(transmit, passcode: passcode); rejected.wire.identify(); rejected.accept("unverified")
        check(rejected.session.connected && !rejected.session.transmitReady && rejected.session.authenticationStatus == .passcodeRejected, "An unverified transmit login stays receive-capable with rejected status")
        check(rejected.session.authenticationStatus.label == "Passcode Rejected", "Rejected credential has clear user-facing state")
        rejected.wire.line("N0PEER>APRS:>still receiving")
        check(rejected.packets.count == 1, "Credential rejection does not discard otherwise valid reception")
        try rejected.session.updateSubscription(.init(range: .init(center: range.center, radiusKM: 75)))
        check(!rejected.session.transmitReady && rejected.session.authenticationStatus == .passcodeRejected, "Applying a feed cannot elevate rejected credentials")
        rejected.session.stop()

        let mismatch = Fixture(); try mismatch.start(transmit, passcode: passcode); mismatch.wire.identify(); mismatch.accept(callsign: "N0QA-IP")
        check(!mismatch.session.transmitReady && mismatch.session.phase == .attention, "A different SSID's verified response fails closed")
        let malformed = Fixture(); try malformed.start(transmit, passcode: passcode); malformed.wire.identify(); malformed.accept("unknown")
        check(!malformed.session.transmitReady && malformed.session.phase == .attention, "Unknown server verification cannot authorize a login")

        let reconnect = Fixture(); try reconnect.start(transmit, passcode: passcode); reconnect.wire.identify(); reconnect.accept()
        let oldWire = reconnect.wire.onEvent
        reconnect.wire.onEvent?(.closed("QA disconnect"))
        check(!reconnect.session.transmitReady && reconnect.session.phase == .reconnecting, "Disconnect revokes readiness before reconnect")
        oldWire?(.bytes(Data("# logresp N0QA-IS verified, server OLD\r\n".utf8)))
        check(!reconnect.session.transmitReady, "Old transport cannot authorize a reconnect")
        reconnect.clock.advance(2); reconnect.session.checkTimeouts()
        check(reconnect.wires.count == 2 && reconnect.session.authenticationStatus == .verifying && !reconnect.session.transmitReady, "Each replacement socket starts unverified")
        reconnect.wire.identify()
        check(reconnect.wire.logins.count == 1 && reconnect.wire.logins[0].contains(" pass 12345 "), "An active reconnect run retains its credential for the replacement login")
        reconnect.accept(); check(reconnect.session.transmitReady, "Replacement socket requires its own matching verified response")
        reconnect.session.stop()

        let delayed = Fixture(); try delayed.start(transmit, passcode: passcode)
        delayed.wire.automaticLoginCompletion = false; delayed.wire.identify(); delayed.accept()
        check(delayed.session.transmitReady && delayed.wire.loginCompletions.count == 1,
              "A server verification can precede the local socket completion")
        delayed.wire.loginCompletions.removeFirst()(nil)
        check(delayed.session.transmitReady && delayed.session.phase == .connected,
              "A later successful login write completion cannot reset verified readiness")
        delayed.session.stop()
        let delayedError = Fixture(); try delayedError.start(transmit, passcode: passcode)
        delayedError.wire.automaticLoginCompletion = false; delayedError.wire.identify(); delayedError.accept()
        delayedError.wire.loginCompletions.removeFirst()("QA transport write failed")
        check(!delayedError.session.transmitReady && delayedError.session.phase == .reconnecting,
              "A real current-run transport error revokes readiness even after a server response")
        delayedError.session.stop()
        let cancelled = Fixture(); try cancelled.start(transmit, passcode: passcode)
        cancelled.wire.automaticLoginCompletion = false; cancelled.wire.identify()
        let cancelledCompletion = cancelled.wire.loginCompletions.removeFirst()
        cancelled.session.stop(); cancelledCompletion("QA late write error")
        check(cancelled.session.phase == .stopped && !cancelled.session.transmitReady,
              "A stale write error cannot reconnect or authorize a stopped run")

        let legacyWire = LegacyLoginTransport()
        var legacyError: String?
        legacyWire.login(configuration: transmit, version: "QA", passcode: passcode) { legacyError = $0 }
        check(legacyError != nil && legacyWire.logins == 0, "An older transport cannot silently accept credentialed login")
        legacyWire.login(configuration: readOnly, version: "QA", passcode: nil) { legacyError = $0 }
        check(legacyError == nil && legacyWire.logins == 1, "Existing receive-only transport conformers keep working")
        readOnly.callsign = "N0QA-7"
        check(try readOnly.validated().callsign == "N0QA-7", "Numeric device SSIDs remain supported")
        print("PASS: \(checks) APRS-IS authentication assertions; explicit/default access, legacy preferences, credential bounds/redaction, verified/rejected/mismatched login, same-socket feed changes, stale callbacks, reconnect and Stop. Fake transports only; no data-packet writes, public network or RF.")
    }
}
