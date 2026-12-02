import Combine
import Foundation

enum FerriteSquelchError: Error, LocalizedError {
    case blocked, changed, uncertain
    var errorDescription: String? {
        switch self {
        case .blocked: "Squelch needs a VFO band with scanning/APRS off on that band, VOX and latched Monitor off, keypad unlocked and the handheld on Home. Skywave temporarily selects the chosen band, then restores the original active band. Close other control clients and leave its keys alone during the operation."
        case .changed: "The radio screen, settings or squelch changed, or the read expired. Read squelch again; no automatic retry was made."
        case .uncertain: "The squelch operation or active-band restoration could not be verified. Check the handheld's screen, active band and squelch level, then return it to Home before reading again. No automatic adjustment retry or rollback was made."
        }
    }
}

enum FerriteSquelchKey {
    static let menu: [UInt8] = [6,2]
    static let back: [UInt8] = [9,2]
    static func allows(_ bytes: [UInt8]) -> Bool {
        bytes == menu || bytes == back || (bytes.count == 2 && bytes[0] == 0x81 && (1...9).contains(abs(Int(Int8(bitPattern: bytes[1])))))
    }
}

/// Strictly the standard UI schema's Home/Quick pages, never a terminal command.
/// Raw UI text can contain personal data; it is parsed in memory and never logged.
struct FerriteSquelchPage: Equatable {
    struct Row: Equatable { let number: Int; let name: String; let value: String; let selected: Bool; let grey: Bool }
    let screen: String
    let rows: [Row]
    let monitoredSlots: Set<Int>
    init(_ text: String, slot: Int) throws {
        let lines = try text.split(separator: "\n").map { try Self.tokens(String($0)) }
        let screens = lines.filter { $0.first == "screen" }
        let states = lines.filter { $0.first == "state" }
        let bars = lines.filter { $0.first == "bar" }
        guard (0..<3).contains(slot), screens.count == 1, let screen = screens[0].dropFirst().first,
              ["Home","Quick"].contains(screen), states.count == 1, bars.count == 1,
              !lines.contains(where: { ["popup","qmenu","ask"].contains($0.first ?? "") }) else { throw FerriteSquelchError.blocked }
        func field(_ key: String, in tokens: [String], equals value: String) -> Bool {
            tokens.filter { $0.hasPrefix(key+"=") } == [key+"="+value]
        }
        let state = states[0], bar = bars[0]
        guard field("active", in: state, equals: ["A","B","C"][slot]),
              field("locked", in: state, equals: "0"), field("keyed", in: state, equals: "-"),
              field("remote", in: state, equals: "0"), field("mode", in: state, equals: "off"),
              field("fm", in: state, equals: "0"), field("leave", in: state, equals: "0"),
              field("lock", in: bar, equals: "0"), field("vox", in: bar, equals: "0") else { throw FerriteSquelchError.blocked }
        self.screen = screen
        monitoredSlots = Set(lines.filter { $0.first == "card" && $0.contains(where: { $0.hasPrefix("state=MON") }) }
            .compactMap { $0.count > 1 ? ["A","B","C"].firstIndex(of: $0[1]) : nil })
        rows = try lines.filter { $0.first == "row" }.map {
            guard $0.count >= 4, let n = Int($0[1]), (0...9).contains(n),
                  $0.dropFirst(4).allSatisfy({ ["sel","dot","grey"].contains($0) }) else { throw FerriteSquelchError.changed }
            return Row(number: n, name: $0[2], value: $0[3], selected: $0.dropFirst(4).contains("sel"), grey: $0.dropFirst(4).contains("grey"))
        }
        if screen == "Quick" {
            guard rows.count == 10, Set(rows.map(\.number)).count == 10,
                  rows.first?.number == 1, rows.first?.name == "Squelch", rows.first?.selected == true,
                  rows.first?.grey == false, rows.dropFirst().allSatisfy({ !$0.selected }), level != nil else { throw FerriteSquelchError.changed }
        } else if !rows.isEmpty { throw FerriteSquelchError.changed }
    }
    var level: Int? {
        guard screen == "Quick", let value = rows.first?.value else { return nil }
        if value == "0 (open)" { return 0 }
        guard value.count == 1, let n = Int(value), (0...9).contains(n) else { return nil }
        return n
    }
    private static func tokens(_ text: String) throws -> [String] {
        var result: [String] = [], token = "", quoted = false, escaped = false, started = false
        for c in text {
            if c.isNewline || c.asciiValue.map({ $0 < 32 }) == true { throw FerriteSquelchError.changed }
            if escaped {
                guard c == "\\" || c == "\"" else { throw FerriteSquelchError.changed }
                token.append(c); escaped = false
            } else if quoted && c == "\\" { escaped = true }
            else if c == "\"" { quoted.toggle(); started = true }
            else if c == " " && !quoted {
                if started { result.append(token); token = ""; started = false }
            } else { token.append(c); started = true }
        }
        guard !quoted, !escaped else { throw FerriteSquelchError.changed }
        if started { result.append(token) }
        return result
    }
}

struct FerriteSquelchReading: Identifiable {
    let id = UUID()
    let sessionID: UUID
    let context: UUID
    let radioID: UUID
    let hardwareIdentity: String
    let endpointID: String
    let input: FerriteTuneInput
    let before: FerriteSlotReadback
    let fingerprint: FerriteTuningFingerprint
    let page: FerriteSquelchPage
    let expiresAt: Date
    var level: Int { page.level! }
}

struct FerriteSquelchReview: Identifiable {
    let id = UUID()
    let reading: FerriteSquelchReading
    let level: Int
}

@MainActor final class FerriteSquelchModel: ObservableObject {
    @Published private(set) var reading: FerriteSquelchReading?
    @Published private(set) var review: FerriteSquelchReview?
    @Published private(set) var busy = false
    @Published private(set) var applying = false
    @Published private(set) var result: String?
    private weak var session: FerriteRadioSession?
    private var task: Task<Void,Never>?
    private var revision = UUID()
    init(session: FerriteRadioSession) { self.session = session }
    func cancelReview() { if !applying { review = nil } }
    func dismiss() {
        guard !applying else { return }
        revision = UUID(); session?.invalidateTuning(); task?.cancel(); reading = nil; review = nil
    }
    func read(slot: Int) {
        guard !busy, let session else { return }
        dismiss(); result = nil; busy = true
        let token = revision
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let value = try await session.readSquelch(slot: slot)
                if !Task.isCancelled, self.revision == token { self.reading = value }
            } catch { if self.revision == token { self.result = error.localizedDescription } }
            self.busy = false; self.task = nil
        }
    }
    func prepare(level: Int) {
        guard !busy, let reading, (0...9).contains(level), Date.now < reading.expiresAt else {
            result = FerriteSquelchError.changed.localizedDescription; return
        }
        review = .init(reading: reading, level: level); result = nil
    }
    func apply(_ value: FerriteSquelchReview) {
        guard !busy, review?.id == value.id, let session else { return }
        review = nil; reading = nil; busy = true; applying = true; result = nil
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await session.applySquelch(value)
                self.result = "Verified · Band \(value.reading.input.slotLabel) · Squelch \(value.level == 0 ? "0 (open)" : String(value.level)) · Handheld returned to Home"
            } catch { self.result = error.localizedDescription }
            self.busy = false; self.applying = false; self.task = nil
        }
    }
    func connectionEnded() { revision = UUID(); reading = nil; review = nil; task?.cancel() }
}

enum FerriteReceiveMode: UInt8, CaseIterable, Identifiable, Sendable {
    case fm = 0, nfm = 1, am = 2, nam = 7
    var id: UInt8 { rawValue }
    var label: String { switch self { case .fm: "FM"; case .nfm: "NFM"; case .am: "AM"; case .nam: "Narrow AM" } }
}

enum FerriteTuningError: Error, LocalizedError {
    case invalidFrequency, unavailable, changed, expired, blocked(String), refused, unverified
    var errorDescription: String? {
        switch self {
        case .invalidFrequency: "Enter a decimal MHz frequency in 18–630 or 756–1300 MHz, in 10 Hz increments. HF and broadcast tuning use separate radio tools."
        case .unavailable: "Connect this radio and wait for current live state before reviewing tuning."
        case .changed: "The radio, connection or slot settings changed. Review the tuning again."
        case .expired: "This tuning review expired. Review it again before applying."
        case .blocked(let reason): reason
        case .refused: "The radio refused this tuning change. Its current mode or restrictions may prevent it. Refresh the state and review again."
        case .unverified: "Tuning may have changed, but the result could not be verified. Check the handheld and reconnect/read its state before another review. No automatic retry was made."
        }
    }
}

struct FerriteTuneInput: Equatable, Sendable {
    let slot: Int
    let frequency10Hz: UInt32
    let mode: FerriteReceiveMode
    init(slot: Int, mhz: String, mode: FerriteReceiveMode) throws {
        let s = mhz.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (0..<3).contains(slot), parts.count <= 2, let first = parts.first, !first.isEmpty,
            first.utf8.allSatisfy({ (48...57).contains($0) }), first.count <= 4, let whole = UInt64(first) else { throw FerriteTuningError.invalidFrequency }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 6, fraction.utf8.allSatisfy({ (48...57).contains($0) }),
            fraction.count <= 5 || fraction.last == "0" else { throw FerriteTuningError.invalidFrequency }
        let digits = String(fraction.prefix(5)) + String(repeating: "0", count: max(0, 5 - fraction.count))
        let value = whole * 100_000 + (UInt64(digits) ?? 0)
        guard (1_800_000...63_000_000).contains(value) || (75_600_000...130_000_000).contains(value) else { throw FerriteTuningError.invalidFrequency }
        self.slot = slot; frequency10Hz = UInt32(value); self.mode = mode
    }
    var frequencyText: String { String(format: "%.6f", Double(frequency10Hz) / 100_000) }
    var slotLabel: String { ["A", "B", "C"][slot] }
    /// Exactly one atomic VFO frequency/mode edit. No active-slot, power, tone,
    /// offset, memory-record, scan or PTT bits are sent.
    var slotPayload: [UInt8] {
        [UInt8(slot), 0x23] + (0..<4).map { UInt8(truncatingIfNeeded: frequency10Hz >> ($0 * 8)) } + [mode.rawValue]
    }
}

/// Link SLOT's 19-byte readback, not the 29-byte live-state slot record.
struct FerriteSlotReadback: Equatable, Sendable {
    let slot: Int
    let active: Bool
    let channel: UInt16?
    let frequency10Hz: UInt32
    let mode: UInt8
    let power: UInt8
    let rxTone: UInt16
    let txTone: UInt16
    let offset: Int32
    let flags: UInt8
    func sameSettings(as other: Self) -> Bool {
        slot == other.slot && channel == other.channel && frequency10Hz == other.frequency10Hz && mode == other.mode &&
        power == other.power && rxTone == other.rxTone && txTone == other.txTone && offset == other.offset && flags == other.flags
    }
    init(_ b: [UInt8]) throws {
        guard b.count == 19, b[0] < 3, b[1] <= 1, [0, 1, 2, 6, 7].contains(b[8]), b[9] <= 2, b[18] & ~7 == 0 else { throw FerriteError.malformed }
        func u16(_ n: Int) -> UInt16 { UInt16(b[n]) | UInt16(b[n + 1]) << 8 }
        func u32(_ n: Int) -> UInt32 { UInt32(b[n]) | UInt32(b[n + 1]) << 8 | UInt32(b[n + 2]) << 16 | UInt32(b[n + 3]) << 24 }
        slot = Int(b[0]); active = b[1] == 1; channel = u16(2) == 65535 ? nil : u16(2)
        frequency10Hz = u32(4); mode = b[8]; power = b[9]; rxTone = u16(10); txTone = u16(12)
        offset = Int32(bitPattern: u32(14)); flags = b[18]
    }
}

struct FerriteTuningFingerprint: Equatable, Sendable {
    struct Slot: Equatable, Sendable {
        let channel: UInt16
        let frequency: UInt64
        let mode: UInt8
        let power: UInt8
        let flags: UInt8
    }
    let activeSlot: Int
    let radioFlags: UInt8
    let slots: [Slot]
    func sameSettings(as other: Self) -> Bool { radioFlags == other.radioFlags && slots == other.slots }
    init(_ state: FerriteLiveState) {
        activeSlot = state.activeSlot; radioFlags = state.flags & 6
        slots = state.slots.map { .init(channel: $0.channel, frequency: $0.frequencyHz, mode: $0.mode, power: $0.power, flags: $0.flags & 0xF3) }
    }
}

struct FerriteTuningReview: Identifiable, Sendable {
    let id = UUID()
    let sessionID: UUID
    let context: UUID
    let radioID: UUID
    let hardwareIdentity: String
    let endpointID: String
    let input: FerriteTuneInput
    let before: FerriteSlotReadback
    let fingerprint: FerriteTuningFingerprint
    let expiresAt: Date
}

/// A session owns one review/controller. Both platforms share this workflow.
/// Input edits and dismissal cancel only review preparation, never an in-flight
/// write; Stop closes the transport and treats an unverified write as uncertain.
@MainActor final class FerriteTuningModel: ObservableObject {
    @Published private(set) var review: FerriteTuningReview?
    @Published private(set) var busy = false
    @Published private(set) var applying = false
    @Published private(set) var result: String?
    private weak var session: FerriteRadioSession?
    private var task: Task<Void, Never>?
    private var revision = UUID()
    init(session: FerriteRadioSession) { self.session = session }
    func cancelReview() {
        guard !applying else { return }
        session?.invalidateTuning()
        revision = UUID(); review = nil; task?.cancel(); task = nil
        // A pending read is allowed to finish. The session serializes the next
        // request; no cancelled preparation can reach the write path.
    }
    func prepare(_ input: FerriteTuneInput) {
        guard !busy, let session else { return }
        cancelReview(); result = nil; busy = true
        let token = revision
        task = Task { [weak self, weak session] in
            guard let self, let session else { return }
            do {
                let value = try await session.prepareTuning(input)
                guard !Task.isCancelled, self.revision == token else { self.busy = false; return }
                self.review = value; self.busy = false; self.task = nil
            } catch {
                if self.revision == token { self.result = error.localizedDescription }
                self.busy = false; self.task = nil
            }
        }
    }
    func apply(_ value: FerriteTuningReview) {
        guard !busy, review?.id == value.id, let session else { return }
        review = nil; busy = true; applying = true; result = nil
        task = Task { [weak self, weak session] in
            guard let self, let session else { return }
            do {
                try await session.applyTuning(value)
                self.result = "Verified · Slot \(value.input.slotLabel) · \(value.input.frequencyText) MHz · \(value.input.mode.label) · VFO"
            } catch { self.result = error.localizedDescription }
            self.busy = false; self.applying = false; self.task = nil
        }
    }
    func observed(_ state: FerriteLiveState) {
        guard let review, !applying else { return }
        if review.fingerprint != FerriteTuningFingerprint(state) || Date.now >= review.expiresAt {
            self.review = nil; result = "Radio state changed or the review expired. Review the tuning again."
        }
    }
    func connectionEnded() {
        revision = UUID(); review = nil
        if applying { result = FerriteTuningError.unverified.localizedDescription }
        task?.cancel()
    }
}
