import Combine
import Foundation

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
