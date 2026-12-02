import Combine
import Foundation

enum FerriteAPRSSetupError: Error, LocalizedError {
    case unavailable, commandsUnavailable, incompatible, changed, expired, blocked(String), unverified
    var errorDescription: String? {
        switch self {
        case .unavailable: "Connect an identity-verified Ferrite Link endpoint to read APRS settings. KISS cannot answer Link requests."
        case .commandsUnavailable: "This firmware build supports APRS record reads but omits Link line commands. Skywave cannot verify routing or apply setup changes through this path. Change Link/KISS routing on the handheld."
        case .incompatible: "This firmware or APRS record is not supported for reviewed setup. No change was sent."
        case .changed: "The radio, settings, connection or review changed. Read and review again."
        case .expired: "The APRS setup review expired. Review again before applying."
        case .blocked(let reason): reason
        case .unverified: "A setup command may have applied, but its result could not be verified. No retry or rollback was sent. Reconnect and read fresh settings before another review. Check the radio if Link is unavailable."
        }
    }
}

enum FerriteAPRSMode: String, Sendable { case off = "Off", tracker = "Tracker", on = "On", kiss = "KISS", pager = "Pager" }
enum FerriteKISSPort: String, CaseIterable, Sendable { case cable = "Cable", bluetooth = "Bluetooth" }
enum FerriteCableMode: String, Sendable { case auto = "Auto", link = "Link", terminal = "Terminal" }

/// Only these exact Link command lines are available, never a terminal prompt.
enum FerriteAPRSCommand: Equatable, Sendable {
    enum Field: String, Sendable { case mode = "0 5 3", port = "0 5 8", cable = "0 9 2 3", frequency = "0 5 4" }
    case get(Field), modeOff, modeKISS, port(FerriteKISSPort), cableLink
    var line: String {
        switch self {
        case .get(let field): "get \(field.rawValue)"
        case .modeOff: "set 0 5 3 Off"
        case .modeKISS: "set 0 5 3 KISS"
        case .port(let port): "set 0 5 8 \(port.rawValue)"
        case .cableLink: "set 0 9 2 3 Link"
        }
    }
    var isRead: Bool { if case .get = self { true } else { false } }
    func value(_ bytes: [UInt8]) throws -> String {
        guard bytes.first == 0, (2...201).contains(bytes.count), let text = String(bytes: bytes.dropFirst(), encoding: .ascii),
              text.last == "\n", text.dropLast().utf8.allSatisfy({ (32...126).contains($0) }) else { throw FerriteError.malformed }
        let path: String
        switch self { case .get(let field): path = field.rawValue; case .modeOff, .modeKISS: path = Field.mode.rawValue; case .port: path = Field.port.rawValue; case .cableLink: path = Field.cable.rawValue }
        guard text.hasPrefix(path + " "), let colon = text.firstIndex(of: ":") else { throw FerriteError.malformed }
        var value = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = " (not the default)"
        if value.hasSuffix(suffix) { value.removeLast(suffix.count) }
        guard !value.isEmpty, value.count <= 40 else { throw FerriteError.malformed }
        return value
    }
}

/// Ferrite's dedicated APRS record, not its whole-radio settings image. Keep
/// every unedited byte; only the documented 0.9.8 / 129-byte schema is writable.
struct FerriteAPRSRecord: Equatable, Sendable {
    let bytes: [UInt8]
    var frequency5kHz: UInt16 { UInt16(bytes[0]) | UInt16(bytes[1]) << 8 }
    var frequencyHz: UInt64? { frequency5kHz == 0 ? nil : UInt64(frequency5kHz) * 5_000 }
    var power: Int { Int(bytes[3]) }
    var ssid: Int { Int(bytes[7]) }
    var beaconMode: UInt8 { bytes[2] & 0x7F }
    var nativeAutomaticBeacons: Bool { beaconMode >= 2 }
    var path: String {
        switch bytes[4] { case 0: "Direct RF"; case 1: "WIDE1-1"; case 2: "WIDE1-1,WIDE2-1"; case 3: Self.text(bytes[8..<24]); case 4: "APRSAT"; default: "ARISS" }
    }
    var comment: String { bytes.count >= 72 ? Self.text(bytes[29..<69]) : "Not reported" }
    var nativeTXDelay: Int? { bytes.count >= 72 ? Int(bytes[27]) * 10 : nil }
    var nativeFX25: Int? { bytes.count >= 25 ? Int(bytes[24]) : nil }
    init(_ bytes: [UInt8]) throws {
        guard [24, 25, 72, 127, 128, 129].contains(bytes.count), bytes[2] & 0x7F < 18,
              bytes[3] <= 2, bytes[4] <= 5, bytes[5] & ~0x73 == 0, (bytes[5] >> 4) & 7 <= 5,
              bytes[6] <= 1, bytes[7] <= 15 else { throw FerriteError.malformed }
        let raw = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
        guard raw == 0 || (12_800...60_000).contains(raw) else { throw FerriteError.malformed }
        try Self.validateText(Array(bytes[8..<24]), path: true)
        if bytes[4] == 3 && bytes[8] == 0 { throw FerriteError.malformed }
        if bytes.count >= 25 { guard [0, 16, 32, 64].contains(bytes[24]) else { throw FerriteError.malformed } }
        if bytes.count >= 72 {
            guard bytes[25] < 6, bytes[26] < 10, (10...100).contains(bytes[27]), bytes[28] < 3,
                  bytes[69] <= 4, bytes[70] < 8, bytes[71] <= 1 else { throw FerriteError.malformed }
            try Self.validateText(Array(bytes[29..<69]))
        }
        if bytes.count >= 127 {
            guard bytes[72] & ~0x31 == 0 else { throw FerriteError.malformed }
            try Self.validateText(Array(bytes[73..<82])); try Self.validateText(Array(bytes[82..<127]))
        }
        if bytes.count >= 128 { guard bytes[127] <= 3 else { throw FerriteError.malformed } }
        if bytes.count == 129 { guard bytes[128] <= 4 else { throw FerriteError.malformed } }
        self.bytes = bytes
    }
    private static func text(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self) }
    private static func validateText(_ bytes: [UInt8], path: Bool = false) throws {
        let prefix = Array(bytes.prefix(while: { $0 != 0 }))
        guard bytes.dropFirst(prefix.count).allSatisfy({ $0 == 0 }), prefix.allSatisfy({ (32...126).contains($0) }) else { throw FerriteError.malformed }
        if path, !prefix.isEmpty {
            let value = String(decoding: prefix, as: UTF8.self)
            let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), parts.allSatisfy({ (try? APRSAddress(String($0))) != nil }) else { throw FerriteError.malformed }
        }
    }
    func replacing(_ input: FerriteAPRSInput) throws -> Self {
        guard bytes.count == 129 else { throw FerriteAPRSSetupError.incompatible }
        var next = bytes
        next[0] = UInt8(truncatingIfNeeded: input.frequency5kHz); next[1] = UInt8(input.frequency5kHz >> 8); next[3] = UInt8(input.power)
        if input.disableNativeBeacons { next[2] = 0 }
        return try .init(next)
    }
}

struct FerriteAPRSInput: Equatable, Sendable {
    let frequency5kHz: UInt16
    let power: Int
    let disableNativeBeacons: Bool
    init(mhz: String, power: Int, disableNativeBeacons: Bool = false) throws {
        let input = try FerriteTuneInput(slot: 2, mhz: mhz, mode: .fm)
        let hz = UInt64(input.frequency10Hz) * 10
        guard (64_000_000...300_000_000).contains(hz), hz % 5_000 == 0, (0...2).contains(power) else {
            throw FerriteAPRSSetupError.blocked("Enter 64–300 MHz in 5 kHz steps and select Low, Mid or High power.")
        }
        frequency5kHz = UInt16(hz / 5_000); self.power = power; self.disableNativeBeacons = disableNativeBeacons
    }
    var frequencyText: String { String(format: "%.3f", Double(frequency5kHz) / 200) }
}

/// Basic records are available in user firmware without terminal/Link CMD.
/// They contain no current KISS mode/port or cable routing. A zero frequency
/// means region default; do not invent its resolved value from an old reading.
struct FerriteAPRSRecordReadback: Equatable, Sendable {
    let identity: FerriteIdentity
    let record: FerriteAPRSRecord
    let state: FerriteLiveState
    let readAt: Date
}

struct FerriteAPRSSnapshot: Equatable, Sendable {
    let identity: FerriteIdentity
    let record: FerriteAPRSRecord
    let mode: FerriteAPRSMode
    let port: FerriteKISSPort
    let cable: FerriteCableMode
    let frequencyHz: UInt64
    let state: FerriteLiveState
    let readAt: Date
    var basic: FerriteAPRSRecordReadback { .init(identity: identity, record: record, state: state, readAt: readAt) }
    var kissPort: FerriteKISSPort? { mode == .kiss ? port : nil }
    var writable: Bool { identity.firmware == "v0.9.8" && record.bytes.count == 129 }
    func sameSettings(_ other: Self) -> Bool {
        identity == other.identity && record == other.record && mode == other.mode && port == other.port && cable == other.cable && frequencyHz == other.frequencyHz
    }
}

enum FerriteAPRSHandoff: String, CaseIterable, Identifiable, Sendable {
    case usbKISS = "USB → KISS", bluetoothKISS = "Bluetooth → KISS", usbLink = "USB → Link", bluetoothLink = "Bluetooth → Link"
    var id: Self { self }
    var kind: RadioEndpointKind { self == .usbKISS || self == .usbLink ? .usbSerial : .bluetoothLE }
    var kiss: Bool { self == .usbKISS || self == .bluetoothKISS }
    var port: FerriteKISSPort { kind == .usbSerial ? .cable : .bluetooth }
    func commands(before: FerriteAPRSSnapshot, control: RadioEndpoint) throws -> [FerriteAPRSCommand] {
        guard kind != control.kind else {
            throw FerriteAPRSSetupError.blocked("Keep a separate verified Link connection for this change and its readback. A KISS-owned endpoint cannot switch itself back to Link. On iPhone alone, change KISS on the handheld.")
        }
        guard before.mode == .off || before.mode == .kiss else { throw FerriteAPRSSetupError.blocked("Turn native APRS / Tracker / Pager off on the handheld first. This handoff only switches Off and KISS.") }
        guard !before.record.nativeAutomaticBeacons else { throw FerriteAPRSSetupError.blocked("Disable radio automatic beacons in reviewed APRS setup before a handoff; leaving KISS must not arm a native beacon schedule.") }
        var commands: [FerriteAPRSCommand] = []
        if kiss {
            guard before.kissPort == nil || before.kissPort == port else { throw FerriteAPRSSetupError.changed }
            if before.port != port { commands.append(.port(port)) }
            if before.mode != .kiss { commands.append(.modeKISS) }
        } else {
            if before.kissPort == port { commands.append(.modeOff) }
            if kind == .usbSerial && before.cable != .link { commands.append(.cableLink) }
        }
        guard !commands.isEmpty else { throw FerriteAPRSSetupError.blocked("The radio already reports this routing. No change is needed.") }
        return commands
    }
}

struct FerriteAPRSReview: Identifiable, Sendable {
    enum Change: Equatable, Sendable { case settings(FerriteAPRSInput), handoff(FerriteAPRSHandoff) }
    let id = UUID()
    let sessionID: UUID
    let context: UUID
    let radioID: UUID
    let endpointID: String
    let before: FerriteAPRSSnapshot
    let change: Change
    let deadline: ContinuousClock.Instant
    let expiresAt: Date
}

@MainActor final class FerriteAPRSSetupModel: ObservableObject {
    @Published private(set) var snapshot: FerriteAPRSSnapshot?
    @Published private(set) var recordReadback: FerriteAPRSRecordReadback?
    @Published private(set) var review: FerriteAPRSReview?
    @Published private(set) var busy = false
    @Published private(set) var applying = false
    @Published private(set) var result: String?
    private weak var session: FerriteRadioSession?
    private var task: Task<Void, Never>?
    private var revision = UUID()
    init(session: FerriteRadioSession) { self.session = session }
    func cancelReview() {
        guard !applying else { return }
        session?.invalidateAPRSSetup(); review = nil; revision = UUID()
        task?.cancel()
    }
    func interrupt() { if applying { task?.cancel(); session?.stop() } else { cancelReview() } }
    func read() { run(nil) }
    func prepare(_ change: FerriteAPRSReview.Change) { run(change) }
    private func run(_ change: FerriteAPRSReview.Change?) {
        guard !busy, let session else { return }
        cancelReview(); busy = true; result = nil; let token = revision
        task = Task { [weak self, weak session] in
            guard let self, let session else { return }
            do {
                if let change {
                    let value = try await session.prepareAPRSSetup(change)
                    if !Task.isCancelled && self.revision == token { self.snapshot = value.before; self.recordReadback = value.before.basic; self.review = value }
                } else if session.hello?.supportsLineCommands == true {
                    let value = try await session.readAPRSSettings()
                    if !Task.isCancelled && self.revision == token { self.snapshot = value; self.recordReadback = value.basic; self.result = "Radio APRS settings read through Link. KISS routing is reported at this read, not continuously monitored." }
                } else {
                    let value = try await session.readAPRSRecordSettings()
                    if !Task.isCancelled && self.revision == token {
                        self.snapshot = nil; self.recordReadback = value
                        self.result = "APRS record read successfully. This firmware build does not expose the line commands needed by this setup path to verify routing or apply changes. Use the handheld for Link/KISS switching."
                    }
                }
            } catch { if self.revision == token { self.result = error.localizedDescription } }
            self.busy = false; self.task = nil
        }
    }
    func apply(_ value: FerriteAPRSReview) {
        guard !busy, review?.id == value.id, let session else { return }
        review = nil; busy = true; applying = true; result = nil
        task = Task { [weak self, weak session] in
            guard let self, let session else { return }
            do { let after = try await session.applyAPRSSetup(value); self.snapshot = after; self.recordReadback = after.basic; self.result = "Verified by fresh identity, APRS record and routing readback. Reception and transmit permissions remain off; start APRS explicitly when ready." }
            catch { self.result = error.localizedDescription }
            self.busy = false; self.applying = false; self.task = nil
        }
    }
    func connectionEnded() { snapshot = nil; recordReadback = nil; review = nil; task?.cancel() }
}
