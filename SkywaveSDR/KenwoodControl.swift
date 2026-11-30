import Foundation

enum KenwoodAudioOutput: Int, Sendable {
    case af = 0, detect = 2
    var label: String { self == .af ? "AF" : "Detect" }
}

enum KenwoodBatteryLevel: Int, Codable, CaseIterable, Sendable {
    case empty, low, green, full, charging
    var label: String {
        switch self {
        case .empty: "Red battery outline"
        case .low: "One red/orange bar"
        case .green: "One green bar"
        case .full: "Full"
        case .charging: "Charging"
        }
    }
}

struct KenwoodBatteryReading: Equatable, Codable, Sendable {
    let level: KenwoodBatteryLevel
    let readAt: Date
}

enum KenwoodBand: Int, Codable, CaseIterable, Identifiable, Sendable {
    case a, b
    var id: Self { self }
    var label: String { self == .a ? "Band A" : "Band B" }
}

enum KenwoodTNCMode: Int, Codable, CaseIterable, Identifiable, Sendable {
    case off, aprs, kiss
    var id: Self { self }
    var label: String {
        switch self { case .off: "Off"; case .aprs: "APRS"; case .kiss: "KISS" }
    }
}

enum KenwoodPacketSpeed: Int, Codable, CaseIterable, Identifiable, Sendable {
    case baud1200, baud9600
    var id: Self { self }
    var label: String { self == .baud1200 ? "1200 bps" : "9600 bps" }
}

enum KenwoodTransmitPower: Int, Codable, CaseIterable, Sendable {
    case high, medium, low, economicLow
    var label: String {
        switch self { case .high: "High"; case .medium: "Medium"; case .low: "Low"; case .economicLow: "Economic Low" }
    }
}

struct KenwoodBandSettings: Equatable, Codable, Sendable {
    var frequency: UInt32?
    var memoryMode: Int?
    var modulation: Int?
    var squelch: Int? = nil
    var power: KenwoodTransmitPower? = nil
    var memoryChannel: Int? = nil
    var vfoFrequency: UInt32? = nil
    var vfoModulation: Int? = nil
}

struct KenwoodSettings: Equatable, Codable, Sendable {
    let model: String
    let firmware: String?
    var mode: KenwoodTNCMode
    var band: KenwoodBand
    var speed: KenwoodPacketSpeed?
    var bands: [KenwoodBand: KenwoodBandSettings]
    var beaconControl: Int?
    var kissOnUSB: Bool
    var battery: KenwoodBatteryReading? = nil
    var readAt: Date = .now
    var controlBand: Int? = nil
    var dualBand: Int? = nil
    var audioOutput: Int? = nil

    // Telemetry timestamps must not invalidate a user's settings preview before Apply.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model == rhs.model && lhs.firmware == rhs.firmware && lhs.mode == rhs.mode &&
        lhs.band == rhs.band && lhs.speed == rhs.speed && lhs.bands == rhs.bands &&
        lhs.beaconControl == rhs.beaconControl && lhs.kissOnUSB == rhs.kissOnUSB &&
        lhs.controlBand == rhs.controlBand && lhs.dualBand == rhs.dualBand && lhs.audioOutput == rhs.audioOutput
    }

    func draft() -> KenwoodSetupDraft {
        KenwoodSetupDraft(mode: mode, band: band, speed: speed ?? .baud1200,
                          frequencyMHz: bands[band]?.frequency.map(KenwoodSetupDraft.mhz) ?? "",
                          squelch: bands[band]?.squelch, powers: bands.compactMapValues(\.power))
    }
}

struct KenwoodSetupDraft: Equatable, Sendable {
    var mode = KenwoodTNCMode.kiss
    var band = KenwoodBand.a
    var speed = KenwoodPacketSpeed.baud1200
    var frequencyMHz = "144.390000"
    var squelch: Int? = nil
    var powers: [KenwoodBand: KenwoodTransmitPower] = [:]
    // Guided setup explicitly previews this source change before Apply.
    var allowVFOTransition = false

    func switchesToVFO(from current: KenwoodSettings) throws -> Bool {
        guard allowVFOTransition, mode != .off, let selected = current.bands[band],
              let source = selected.memoryMode, [1, 2].contains(source) else { return false }
        return try frequency() != selected.frequency || (mode != .off && selected.modulation != 0)
    }

    /// Make the packet data band active when configuring a single-band display.
    /// Older firmware that omits DL keeps the existing setup behavior.
    func previousActiveBand(from current: KenwoodSettings) throws -> KenwoodBand? {
        guard mode != .off, current.dualBand == 1 else { return nil }
        guard let value = current.controlBand, let active = KenwoodBand(rawValue: value) else {
            throw KenwoodControlError.message("The radio is in single-band mode but did not report its active band. Select \(band.label) on the handheld, then Read Current Settings before applying packet setup.")
        }
        return active == band ? nil : active
    }

    static func mhz(_ value: UInt32) -> String { String(format: "%u.%06u", value / 1_000_000, value % 1_000_000) }
    func frequency() throws -> UInt32 {
        let parts = frequencyMHz.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts.count == 1 || parts[1].count <= 6, let whole = UInt32(parts[0]), whole <= 524 else {
            throw APRSOperationError.invalid("Enter a frequency in MHz, such as 144.390000, with up to six decimal places.")
        }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        let hertz = whole * 1_000_000 + (UInt32(fraction + String(repeating: "0", count: 6 - fraction.count)) ?? 0)
        guard (100_000...524_000_000).contains(hertz) else { throw APRSOperationError.invalid("Enter a frequency between 0.100000 and 524.000000 MHz. The radio also checks its band limits.") }
        return hertz
    }

    func changes(from current: KenwoodSettings) throws -> [String] {
        var result: [String] = []
        let useVFO = try switchesToVFO(from: current)
        if useVFO {
            if let issue = current.configurationProblem {
                throw APRSOperationError.invalid("Cannot safely switch to VFO until a restorable recovery snapshot can be captured. " + issue)
            }
            result.append("\(band.label): \(current.bands[band]!.sourceDescription) → VFO (saved channel contents unchanged)")
        }
        for band in KenwoodBand.allCases {
            if let power = powers[band] {
                guard let old = current.bands[band]?.power else {
                    throw KenwoodControlError.message("Read \(band.label) power before changing it.")
                }
                if power != old { result.append("\(band.label) power: \(old.label) → \(power.label)") }
            }
        }
        if mode != current.mode { result.append("TNC: \(current.mode.label) → \(mode.label)") }
        if band != current.band { result.append("Data band: \(current.band.label) → \(band.label)") }
        if let active = try previousActiveBand(from: current) {
            result.append("Active band: \(active.label) → \(band.label) (keep single-band display)")
        }
        if let old = current.speed, speed != old { result.append("Packet speed: \(old.label) → \(speed.label)") }
        if let squelch {
            guard (0...5).contains(squelch) else {
                throw APRSOperationError.invalid("Select a squelch level from 0 (open) to 5.")
            }
            guard let old = current.bands[band]?.squelch else {
                throw APRSOperationError.invalid("The radio did not report squelch for \(band.label). Read Current Settings again before changing it.")
            }
            if squelch != old { result.append("\(band.label) squelch: \(old) → \(squelch)") }
        }
        if let old = current.bands[band]?.frequency {
            let value = try frequency()
            if value != old {
                result.append("\(band.label): \(Self.mhz(old)) → \(Self.mhz(value)) MHz")
                guard let memory = current.bands[band]?.memoryMode else {
                    throw APRSOperationError.invalid("This firmware did not report the frequency source. Frequency changes are unavailable.")
                }
                guard memory == 0 || useVFO else { throw APRSOperationError.invalid("Select VFO on \(band.label) on the handheld before changing its frequency, or use guided APRS/KISS setup to preview the switch.") }
            }
        }
        if mode != .off, let old = current.bands[band]?.modulation, old != 0 {
            guard current.bands[band]?.memoryMode == 0 || useVFO else { throw APRSOperationError.invalid("Select FM on \(band.label) on the handheld before enabling packet mode.") }
            result.append("\(band.label): select FM for packet radio")
        }
        if mode == .aprs {
            guard let beacon = current.beaconControl else {
                throw APRSOperationError.invalid("The radio did not report beacon control. APRS mode cannot be selected until manual beacon control can be verified.")
            }
            if beacon != 0 { result.append("Radio beacon control: Manual (no automatic beacons)") }
        }
        return result
    }
}

enum KenwoodControlError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { text } else { nil } }
}

enum DStarMode: Int, Codable, CaseIterable, Identifiable, Sendable {
    case dv = 1, dr = 7
    var id: Self { self }
    var label: String { self == .dv ? "DV" : "DR" }
    static func validateFrequency(_ frequency: UInt32, model: String?) throws {
        let valid = (136_000_000...174_000_000).contains(frequency) || (410_000_000...470_000_000).contains(frequency) ||
            (model != "TH-D74E" && (216_000_000...260_000_000).contains(frequency))
        guard valid else { throw KenwoodControlError.message("Choose a DV frequency in the radio’s supported VHF/UHF ranges.") }
    }
}

enum DStarReceiveCommand: Sendable {
    case read, tuneDV(KenwoodBand, UInt32), squelch(KenwoodBand, Int)
    var changesRadio: Bool { if case .read = self { false } else { true } }
}

enum KenwoodReceiveMode: Int, CaseIterable, Identifiable, Sendable {
    case fm = 0, am = 2, lsb = 3, usb = 4, cw = 5, nfm = 6, wfm = 8, reverseCW = 9
    var id: Self { self }
    var label: String {
        switch self { case .fm: "FM"; case .am: "AM"; case .lsb: "LSB"; case .usb: "USB"
        case .cw: "CW"; case .nfm: "NFM"; case .wfm: "Wide FM"; case .reverseCW: "Reverse CW" }
    }
}

extension KenwoodBand {
    var listeningModes: [KenwoodReceiveMode] { self == .a ? [.fm, .nfm] : KenwoodReceiveMode.allCases }
    func validateListening(_ frequency: UInt32, mode: KenwoodReceiveMode, model: String? = nil) throws {
        guard listeningModes.contains(mode) else { throw KenwoodControlError.message("\(label) does not support \(mode.label) listening. Stop and select Band B for this mode.") }
        let valid = self == .b ? (100_000...524_000_000).contains(frequency)
            : (136_000_000...174_000_000).contains(frequency) || (410_000_000...470_000_000).contains(frequency)
                || (model != "TH-D74E" && (216_000_000...260_000_000).contains(frequency))
        guard valid else { throw KenwoodControlError.message("This frequency is outside \(label)'s listening ranges. Stop and select Band B for wider coverage.") }
    }
}

struct KenwoodDeskState: Equatable, Sendable {
    let frequency: UInt32
    let mode: Int
    let memoryMode: Int
    let squelch: Int?
    var band: KenwoodBand = .b
    var battery: KenwoodBatteryReading? = nil
    var bandSettings: [KenwoodBand: KenwoodBandSettings]? = nil
    var bandSettingsReadAt: Date? = nil
}

enum KenwoodDeskCommand: Sendable {
    case tune(UInt32, KenwoodReceiveMode), mode(KenwoodReceiveMode), vfo, squelch(Int)
    var key: Int { switch self { case .vfo: 0; case .tune: 1; case .squelch: 2; case .mode: 3 } }
}

final class KenwoodDeskCommands: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [KenwoodDeskCommand] = []
    func send(_ command: KenwoodDeskCommand) {
        lock.withLock { commands.removeAll { $0.key == command.key }; commands.append(command) }
    }
    func next() -> KenwoodDeskCommand? { lock.withLock { commands.isEmpty ? nil : commands.removeFirst() } }
    func clear() { lock.withLock { commands.removeAll() } }
}

enum KenwoodPacketVerificationError: LocalizedError {
    case configuration(String)
    var errorDescription: String? { switch self { case .configuration(let text): text } }
}

/// Verified once per physical packet connection, not polled during KISS.
struct KenwoodPacketConnection: Equatable, Sendable {
    let id: UUID
    let band: KenwoodBand
    let frequency: UInt32
    let speed: KenwoodPacketSpeed
    let power: KenwoodTransmitPower?
    let verifiedAt: Date
    let mode: KenwoodTNCMode

    init(settings: KenwoodSettings, expected: KenwoodTNCMode) throws {
        guard expected != .off, settings.mode == expected else {
            throw KenwoodPacketVerificationError.configuration("The radio is not configured for \(expected.label). Stop, configure it on the Mac, then start again. Start does not change the data band or retune.")
        }
        guard expected != .kiss || settings.kissOnUSB else {
            throw KenwoodPacketVerificationError.configuration("Set Menu 983 (KISS TNC) to USB on the handheld, then start again.")
        }
        guard let frequency = settings.bands[settings.band]?.frequency,
              (100_000...524_000_000).contains(frequency), let speed = settings.speed,
              settings.bands[settings.band]?.modulation == 0 else {
            throw KenwoodPacketVerificationError.configuration("The data-band frequency, FM mode or packet speed could not be verified. Configure APRS/KISS on the Mac before starting.")
        }
        id = UUID(); band = settings.band; self.frequency = frequency; self.speed = speed
        power = settings.bands[settings.band]?.power; verifiedAt = settings.readAt; mode = expected
    }
    var summary: String { "\(band.label) · \(mode.label) · \(KenwoodSetupDraft.mhz(frequency)) MHz · \(speed.label) · TX \(power?.label ?? "unknown")" }
    var verification: String { "Verified at connection start \(verifiedAt.formatted(date: .abbreviated, time: .standard)); not polled during packet reception." }
}

/// The reply framer ignores entire binary KISS frames, including embedded CR/LF.
struct KenwoodReplyFramer {
    private var line: [UInt8] = []
    private var frame = false
    private var afterBoundary = false
    private var discarded = false
    mutating func append(_ bytes: [UInt8]) -> [String] {
        var lines: [String] = []
        for byte in bytes {
            if byte == 0xC0 {
                line.removeAll(keepingCapacity: true); discarded = false
                frame = false; afterBoundary = true
                continue
            }
            if afterBoundary {
                afterBoundary = false
                if byte & 0x0F == 0 || byte < 32 || byte >= 127 { frame = true }
            }
            if frame { continue }
            if byte == 13 || byte == 10 {
                if !discarded, !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
                line.removeAll(keepingCapacity: true); discarded = false
            } else if (32...126).contains(byte), !discarded {
                line.append(byte)
                if line.count > 256 { line.removeAll(keepingCapacity: true); discarded = true }
            } else { discarded = true }
        }
        return lines
    }
}

/// Native TH-D74 PC-command adapter. One worker owns the transport for the whole transaction.
/// Cleanup can transfer that ownership to a fresh task to restore KISS even after cancellation.
final class KenwoodControlSession: @unchecked Sendable {
    private let transport: any SerialPacketTransport
    private let timeout: Duration
    private let kissCheck: Duration
    private let transitionWait: Duration
    private let retryWait: Duration
    private var framer = KenwoodReplyFramer()
    private var leftKISS = false
    private var original: KenwoodSettings?
    private var changed = false
    private var completed = false
    private var oldFrequencies: [KenwoodBand: UInt32] = [:]
    private var oldModulations: [KenwoodBand: Int] = [:]
    private var oldSpeed: KenwoodPacketSpeed?
    private var oldBeacon: Int?
    private var oldGPSMode: [Int]?
    private var oldGPSSentences: [Int]?
    private var gpsDecoder = KenwoodGPSDecoder()
    private var captureGPSLines = false
    private var pendingGPSLines: [String] = []
    private var oldMemoryModes: [KenwoodBand: Int] = [:]
    private var configurationChanged = false
    private var oldPowers: [KenwoodBand: KenwoodTransmitPower] = [:]
    private var oldSquelches: [KenwoodBand: Int] = [:]
    private var oldIFOutput: Int?
    private var oldControlBand: Int?
    private var oldDualBand: Int?

    init(transport: any SerialPacketTransport, timeout: Duration = .seconds(1), kissCheck: Duration = .milliseconds(400),
         transitionWait: Duration = .milliseconds(350), retryWait: Duration = .milliseconds(200)) {
        self.transport = transport; self.timeout = timeout; self.kissCheck = kissCheck
        self.transitionWait = transitionWait; self.retryWait = retryWait
    }

    /// Queries may briefly leave KISS, then restore it. No packet data, PTT or beacon commands are sent.
    func run(apply draft: KenwoodSetupDraft? = nil, expected: KenwoodSettings? = nil, allowKISSExit: Bool = true,
             beforeApply: @Sendable (KenwoodSettings) throws -> Void = { _ in }) async throws -> KenwoodSettings {
        try await transaction(allowKISSExit: allowKISSExit) { snapshot in
            if let draft {
                if let expected, snapshot != expected {
                    throw KenwoodControlError.message("The radio settings changed since they were read. Read Current Settings again and review the changes before applying.")
                }
                if !(try draft.changes(from: snapshot)).isEmpty { try beforeApply(snapshot) }
                let result = try apply(draft, to: snapshot)
                return result
            }
            if leftKISS { try selectMode(.kiss, band: snapshot.band, verifyUSB: true) }
            return snapshot
        }
    }

    /// Verifies on the same reserved transport subsequently used by the packet
    /// reader. Failure/cancellation restores KISS before releasing that transport.
    func verifyPacketInput(mode: KenwoodTNCMode) async throws -> KenwoodSettings {
        try await transaction(allowKISSExit: true, closeOnSuccess: false) { snapshot in
            _ = try KenwoodPacketConnection(settings: snapshot, expected: mode)
            if leftKISS { try selectMode(.kiss, band: snapshot.band, verifyUSB: true) }
            return snapshot
        }
    }

    func restoreConfiguration(_ target: KenwoodSettings, expected: KenwoodSettings,
                              beforeWrite: @Sendable (KenwoodSettings) throws -> Void) async throws -> KenwoodSettings {
        try await transaction(allowKISSExit: true) { current in
            guard current == expected else { throw KenwoodControlError.message("The radio changed since preview. Read and preview again.") }
            guard current.model == target.model, current.firmware == target.firmware else {
                throw KenwoodControlError.message("The model or firmware differs from the saved configuration.")
            }
            if let issue = target.configurationProblem ?? current.configurationProblem { throw KenwoodControlError.message(issue) }
            try beforeWrite(current) // Persist recovery before any configuration writes.
            changed = true; configurationChanged = true
            return try writeConfiguration(target)
        }
    }

    @discardableResult
    private func writeConfiguration(_ target: KenwoodSettings) throws -> KenwoodSettings {
        try stopCurrentTNC()
        for band in KenwoodBand.allCases {
            guard let saved = target.bands[band], let source = saved.memoryMode,
                  let frequency = saved.vfoFrequency, let modulation = saved.vfoModulation else {
                throw KenwoodControlError.message("The saved VFO state is incomplete for \(band.label).")
            }
            try setAndVerify("VM \(band.rawValue),0", query: "VM \(band.rawValue)", expected: "VM \(band.rawValue),0")
            let f = String(format: "%010u", frequency)
            try setAndVerify("FQ \(band.rawValue),\(f)", query: "FQ \(band.rawValue)", expected: "FQ \(band.rawValue),\(f)", numericFrequency: frequency)
            try setAndVerify("MD \(band.rawValue),\(modulation)", query: "MD \(band.rawValue)", expected: "MD \(band.rawValue),\(modulation)")
            if source != 0 {
                try setAndVerify("VM \(band.rawValue),\(source)", query: "VM \(band.rawValue)", expected: "VM \(band.rawValue),\(source)")
            }
            if source == 1, let channel = saved.memoryChannel {
                _ = try query(String(format: "MR %d,%03d", band.rawValue, channel))
                guard try readMemoryChannel(band) == channel else { throw KenwoodControlError.message("Memory recall failed on \(band.label).") }
            }
            guard Self.bandValue(try query("FQ \(band.rawValue)"), prefix: "FQ", band: band).flatMap(UInt32.init) == saved.frequency,
                  Self.bandValue(try query("MD \(band.rawValue)"), prefix: "MD", band: band).flatMap(Int.init) == saved.modulation else {
                throw KenwoodControlError.message("\(band.label) frequency/mode differs from the snapshot. A memory or call channel may have been edited; channel contents were not overwritten.")
            }
            if let power = saved.power {
                try setAndVerify("PC \(band.rawValue),\(power.rawValue)", query: "PC \(band.rawValue)", expected: "PC \(band.rawValue),\(power.rawValue)")
            }
            if let squelch = saved.squelch {
                try setAndVerify("SQ \(band.rawValue),\(squelch)", query: "SQ \(band.rawValue)", expected: "SQ \(band.rawValue),\(squelch)")
            }
        }
        for (command, value) in [("IO", target.audioOutput), ("DL", target.dualBand), ("BC", target.controlBand),
                                  ("AS", target.speed?.rawValue), ("PT", target.beaconControl)] {
            if let value { try setAndVerify("\(command) \(value)", query: command, expected: "\(command) \(value)") }
        }
        let verifiedBands = try readBandSettings()
        guard verifiedBands == target.bands else { throw KenwoodControlError.message("Final band settings did not match the saved configuration.") }
        try selectMode(target.mode, band: target.band, verifyUSB: target.mode == .kiss)
        var result = target; result.bands = verifiedBands; result.readAt = .now; result.battery = nil
        return result
    }

    func readGPS(timeout: Duration = .seconds(15)) async throws -> KenwoodGPSRead {
        try await transaction(allowKISSExit: true) { snapshot in
            let (fix, note) = try collectGPS(timeout: timeout)
            try restoreGPSOutput()
            if leftKISS { try selectMode(.kiss, band: snapshot.band, verifyUSB: true) }
            return KenwoodGPSRead(settings: snapshot, fix: fix, note: note)
        }
    }

    /// Holds this radio's USB connection until cancelled; restoration finishes before close.
    func monitorGPS(batteryUpdate: @Sendable (KenwoodBatteryReading?) -> Void = { _ in },
                    settingsUpdate: @Sendable (KenwoodSettings) -> Void = { _ in },
                    _ update: @Sendable ([String], KenwoodGPSFix?) -> Void) async throws {
        captureGPSLines = true
        try await transaction(allowKISSExit: true) { snapshot in
            batteryUpdate(snapshot.battery)
            settingsUpdate(snapshot)
            if let reason = try configureGPSOutput(satelliteDetails: true) { throw KenwoodControlError.message(reason) }
            var nextUpdate = ContinuousClock.now
            while true {
                try Task<Never, Never>.checkCancellation()
                if let bytes = try transport.read() { _ = replies(bytes) }
                if ContinuousClock.now >= nextUpdate {
                    update(pendingGPSLines, gpsDecoder.liveFix())
                    pendingGPSLines.removeAll(keepingCapacity: true)
                    nextUpdate = .now.advanced(by: .milliseconds(350))
                }
            }
        }
    }

    /// Explicit receive changes, not a temporary audio session. The existing
    /// transaction restores touched VFO/source/squelch/band fields on failure.
    func dstarReceive(_ command: DStarReceiveCommand, expected: KenwoodSettings? = nil) async throws -> KenwoodSettings {
        try await transaction(allowKISSExit: false) { snapshot in
            guard command.changesRadio else { return snapshot }
            guard let expected, expected == snapshot else {
                throw KenwoodControlError.message("Radio settings changed since Read Radio. Read again before applying receive controls.")
            }
            guard snapshot.mode == .off, snapshot.beaconControl == 0 else {
                throw KenwoodControlError.message("Set the handheld TNC to Off and beacon control to Manual before D-STAR tuning. Skywave will not disable them here.")
            }
            // read() updates recovery state; retain the original until the entire
            // command and its final read-back have succeeded.
            defer { original = snapshot }
            let band: KenwoodBand
            switch command {
            case .read: return snapshot
            case .tuneDV(let value, let frequency):
                band = value
                try DStarMode.validateFrequency(frequency, model: snapshot.model)
            case .squelch(let value, _): band = value
            }
            guard let current = snapshot.bands[band] else { throw KenwoodControlError.message("The radio did not report the selected band.") }
            if case .squelch(_, let level) = command {
                guard (0...5).contains(level), let old = current.squelch else { throw KenwoodControlError.message("Squelch read-back is unavailable.") }
                if old != level {
                    guard let control = snapshot.controlBand else { throw KenwoodControlError.message("Read the active band before changing squelch.") }
                    if control != band.rawValue {
                        changed = true; oldControlBand = control
                        try setAndVerify("BC \(band.rawValue)", query: "BC", expected: "BC \(band.rawValue)")
                    }
                    changed = true; oldSquelches[band] = old
                    try setAndVerify("SQ \(band.rawValue),\(level)", query: "SQ \(band.rawValue)", expected: "SQ \(band.rawValue),\(level)")
                }
            } else {
                guard current.memoryMode != 3, snapshot.configurationProblem == nil,
                      let source = current.memoryMode, let vfo = current.vfoFrequency, let vfoMode = current.vfoModulation,
                      let control = snapshot.controlBand else {
                    throw KenwoodControlError.message("This source cannot be safely recovered for VFO tuning. Select VFO on the handheld and Read Radio again. DR repeater selection stays on the handheld.")
                }
                // Single-band firmware rejects mode/source writes to an inactive
                // band. Activate first, then record only fields about to be touched.
                if control != band.rawValue {
                    changed = true; oldControlBand = control
                    try setAndVerify("BC \(band.rawValue)", query: "BC", expected: "BC \(band.rawValue)")
                }
                changed = true
                oldMemoryModes[band] = source
                oldFrequencies[band] = vfo; oldModulations[band] = vfoMode
                // Do not write a saved memory or Call channel's contents.
                if source != 0 { try setAndVerify("VM \(band.rawValue),0", query: "VM \(band.rawValue)", expected: "VM \(band.rawValue),0") }
                try setAndVerify("MD \(band.rawValue),1", query: "MD \(band.rawValue)", expected: "MD \(band.rawValue),1")
                if case .tuneDV(_, let frequency) = command {
                    let text = String(format: "%010u", frequency)
                    try setAndVerify("FQ \(band.rawValue),\(text)", query: "FQ \(band.rawValue)", expected: "FQ \(band.rawValue),\(text)", numericFrequency: frequency)
                }
            }
            let verified = try read(allowKISSExit: false)
            let result = verified.bands[band]
            let valid: Bool
            switch command {
            case .read: valid = true
            case .squelch(_, let level): valid = result?.squelch == level
            case .tuneDV(_, let frequency): valid = result?.frequency == frequency && result?.modulation == 1 && result?.memoryMode == 0 && verified.controlBand == band.rawValue
            }
            guard valid else { throw KenwoodControlError.message("D-STAR receive settings did not match final read-back. Recovery will be attempted.") }
            return verified
        }
    }

    /// Receiver Desk owns one selected band in single-band AF mode. Only explicit commands tune it.
    func receiverDesk(commands: KenwoodDeskCommands, batteryInterval: Duration = .seconds(30), initialFrequency: UInt32? = nil,
                      initialMode: KenwoodReceiveMode = .usb, listeningBand: KenwoodBand = .b,
                      output: KenwoodAudioOutput = .af,
                      update: @Sendable (KenwoodDeskState) -> Void) async throws {
        try await transaction(allowKISSExit: true) { snapshot in
            guard let io = Self.scalar(try query("IO"), prefix: "IO"), (0...2).contains(io),
                  let band = Self.scalar(try query("BC"), prefix: "BC"), (0...1).contains(band),
                  let dual = Self.scalar(try query("DL"), prefix: "DL"), (0...1).contains(dual) else {
                throw KenwoodControlError.message("The radio did not report AF output and band controls required by Receiver Desk.")
            }
            if listeningBand == .a {
                guard output == .af else { throw KenwoodControlError.message("Band A supports AF listening here; IF/Detect reception requires Band B.") }
                if let issue = snapshot.configurationProblem { throw KenwoodControlError.message("Band A recovery is unavailable. " + issue) }
                if let initialFrequency { try listeningBand.validateListening(initialFrequency, mode: initialMode, model: snapshot.model) }
                else if let frequency = snapshot.bands[.a]?.frequency, let raw = snapshot.bands[.a]?.modulation {
                    guard let mode = KenwoodReceiveMode(rawValue: raw) else { throw KenwoodControlError.message("Choose FM or NFM on Band A before listening.") }
                    try listeningBand.validateListening(frequency, mode: mode, model: snapshot.model)
                }
                configurationChanged = true
            }
            changed = true
            try selectMode(.off, band: snapshot.band)
            if io != 0 { oldIFOutput = io; try setAndVerify("IO 0", query: "IO", expected: "IO 0") }
            if band != listeningBand.rawValue { oldControlBand = band; try setAndVerify("BC \(listeningBand.rawValue)", query: "BC", expected: "BC \(listeningBand.rawValue)") }
            if dual != 1 { oldDualBand = dual; try setAndVerify("DL 1", query: "DL", expected: "DL 1") }
            if let initialFrequency {
                try deskCommand(.vfo, band: listeningBand)
                try deskCommand(.tune(initialFrequency, initialMode), band: listeningBand)
                try deskCommand(.squelch(0), band: listeningBand)
            }
            if output != .af {
                if oldIFOutput == nil { oldIFOutput = io }
                try setAndVerify("IO \(output.rawValue)", query: "IO", expected: "IO \(output.rawValue)")
            }
            var battery = snapshot.battery
            var bandSettings = snapshot.bands
            var bandSettingsReadAt = snapshot.readAt
            var initialBandReading = true
            var nextBatteryRead = ContinuousClock.now.advanced(by: batteryInterval)
            while true {
                try Task<Never, Never>.checkCancellation()
                if let command = commands.next() { try deskCommand(command, band: listeningBand) }
                let currentOutput: Int = try monitoredValue("IO", label: "USB output mode") { response in
                    Self.scalar(response, prefix: "IO").flatMap { (0...2).contains($0) ? $0 : nil }
                }
                guard currentOutput == output.rawValue else {
                    throw KenwoodControlError.message("The Kenwood USB output mode changed. Reception stopped to avoid decoding the wrong signal.")
                }
                let control: Int = try monitoredValue("BC", label: "listening band") { Self.scalar($0, prefix: "BC") }
                let display: Int = try monitoredValue("DL", label: "single-band selection") { Self.scalar($0, prefix: "DL") }
                guard control == listeningBand.rawValue, display == 1 else { throw KenwoodControlError.message("The listening band changed on the handheld. Stop and select the band again.") }
                let frequency: UInt32 = try monitoredValue("FQ \(listeningBand.rawValue)", label: "\(listeningBand.label) frequency") { response in
                    Self.bandValue(response, prefix: "FQ", band: listeningBand).flatMap(UInt32.init)
                        .flatMap { (100_000...524_000_000).contains($0) ? $0 : nil }
                }
                let mode: Int = try monitoredValue("MD \(listeningBand.rawValue)", label: "\(listeningBand.label) modulation") { response in
                    Self.bandValue(response, prefix: "MD", band: listeningBand).flatMap(Int.init)
                        .flatMap { (0...9).contains($0) ? $0 : nil }
                }
                let memory: Int = try monitoredValue("VM \(listeningBand.rawValue)", label: "\(listeningBand.label) VFO/memory state") { response in
                    Self.bandValue(response, prefix: "VM", band: listeningBand).flatMap(Int.init)
                        .flatMap { (0...3).contains($0) ? $0 : nil }
                }
                if listeningBand == .a {
                    guard let analog = KenwoodReceiveMode(rawValue: mode) else { throw KenwoodControlError.message("Band A is no longer in an analog listening mode.") }
                    try listeningBand.validateListening(frequency, mode: analog, model: snapshot.model)
                }
                let squelch = Self.bandValue(try query("SQ \(listeningBand.rawValue)"), prefix: "SQ", band: listeningBand).flatMap(Int.init)
                if ContinuousClock.now >= nextBatteryRead {
                    battery = readBattery()
                    // Refresh through this owner's existing connection only. Other
                    // windows consume the cache and never poll a KISS connection.
                    bandSettings = try readBandSettings()
                    bandSettingsReadAt = .now
                    nextBatteryRead = .now.advanced(by: batteryInterval)
                }
                // These selected-band fields are monitored live. The two-band
                // summary remains explicitly timestamped at its full read.
                if initialBandReading {
                    initialBandReading = false
                    bandSettings[listeningBand]?.frequency = frequency
                    bandSettings[listeningBand]?.modulation = mode
                    bandSettings[listeningBand]?.memoryMode = memory
                    bandSettings[listeningBand]?.squelch = squelch.flatMap { (0...5).contains($0) ? $0 : nil }
                }
                update(KenwoodDeskState(frequency: frequency, mode: mode, memoryMode: memory,
                                        squelch: squelch.flatMap { (0...5).contains($0) ? $0 : nil }, band: listeningBand, battery: battery,
                                        bandSettings: bandSettings, bandSettingsReadAt: bandSettingsReadAt))
                try pauseBeforeRetry()
            }
        }
    }

    /// Retry only idempotent live readbacks. A valid changed setting is returned
    /// immediately so the owner can stop instead of decoding a different signal.
    private func monitoredValue<T>(_ command: String, label: String, parse: (String?) -> T?) throws -> T {
        for attempt in 0..<3 {
            if let value = parse(try query(command)) {
                if attempt > 0 { SkywaveLog.event(.receiver, "Kenwood read-only \(command) monitor recovered after \(attempt) retries.") }
                return value
            }
            if attempt < 2 {
                SkywaveLog.event(.receiver, "Kenwood read-only \(command) monitor response missing or invalid; retry \(attempt + 1)/2.", level: .warning)
                try pauseBeforeRetry()
            }
        }
        SkywaveLog.event(.receiver, "Kenwood read-only \(command) monitor failed after 3 checks; stopping reception.", level: .error)
        throw KenwoodControlError.message("The radio stopped reporting its \(label) after 3 read-only checks. Reception stopped; check the USB connection and start again.")
    }

    private func deskCommand(_ command: KenwoodDeskCommand, band: KenwoodBand = .b) throws {
        switch command {
        case .mode(let mode):
            guard let frequency = Self.bandValue(try query("FQ \(band.rawValue)"), prefix: "FQ", band: band).flatMap(UInt32.init) else {
                throw KenwoodControlError.message("The radio did not report its current frequency before changing mode.")
            }
            try band.validateListening(frequency, mode: mode, model: original?.model)
            try deskCommand(.vfo, band: band)
            try deskCommand(.tune(frequency, mode), band: band)
        case .vfo:
            guard let memory = Self.bandValue(try query("VM \(band.rawValue)"), prefix: "VM", band: band).flatMap(Int.init), (0...3).contains(memory) else {
                throw KenwoodControlError.message("The radio did not report its frequency source.")
            }
            if memory != 0 {
                if oldMemoryModes[band] == nil { oldMemoryModes[band] = memory }
                try setAndVerify("VM \(band.rawValue),0", query: "VM \(band.rawValue)", expected: "VM \(band.rawValue),0")
            }
        case .tune(let frequency, let mode):
            try band.validateListening(frequency, mode: mode, model: original?.model)
            // An explicit tune selects VFO; no saved channel is programmed.
            try deskCommand(.vfo, band: band)
            guard (100_000...524_000_000).contains(frequency),
                  Self.bandValue(try query("VM \(band.rawValue)"), prefix: "VM", band: band) == "0" else {
                throw KenwoodControlError.message("Select VFO before tuning. Memory channels are not programmed.")
            }
            guard let oldFrequency = Self.bandValue(try query("FQ \(band.rawValue)"), prefix: "FQ", band: band).flatMap(UInt32.init),
                  let oldMode = Self.bandValue(try query("MD \(band.rawValue)"), prefix: "MD", band: band).flatMap(Int.init) else {
                throw KenwoodControlError.message("The radio did not report its current tuning.")
            }
            if oldFrequencies[band] == nil { oldFrequencies[band] = oldFrequency }
            if oldModulations[band] == nil { oldModulations[band] = oldMode }
            let text = String(format: "%010u", frequency)
            try setAndVerify("FQ \(band.rawValue),\(text)", query: "FQ \(band.rawValue)", expected: "FQ \(band.rawValue),\(text)", numericFrequency: frequency)
            try setAndVerify("MD \(band.rawValue),\(mode.rawValue)", query: "MD \(band.rawValue)", expected: "MD \(band.rawValue),\(mode.rawValue)")
        case .squelch(let value):
            guard (0...5).contains(value), let previous = Self.bandValue(try query("SQ \(band.rawValue)"), prefix: "SQ", band: band).flatMap(Int.init), (0...5).contains(previous) else {
                throw KenwoodControlError.message("The requested squelch setting is unavailable.")
            }
            if oldSquelches[band] == nil { oldSquelches[band] = previous }
            try setAndVerify("SQ \(band.rawValue),\(value)", query: "SQ \(band.rawValue)", expected: "SQ \(band.rawValue),\(value)")
        }
    }

    private func transaction<Result>(allowKISSExit: Bool, closeOnSuccess: Bool = true, _ operation: (KenwoodSettings) throws -> Result) async throws -> Result {
        defer { if closeOnSuccess || !completed { transport.close() } }
        do {
            let snapshot = try read(allowKISSExit: allowKISSExit)
            original = snapshot
            let result = try operation(snapshot)
            completed = true
            return result
        } catch {
            let failure = error
            if !completed, let original, changed || leftKISS || oldGPSMode != nil || oldGPSSentences != nil {
                do {
                    try await Task.detached(priority: .utility) { [self] in try restore(original) }.value
                } catch {
                    throw KenwoodControlError.message("\(failure.localizedDescription) Original settings could not be fully restored. Check the radio and read its settings again.")
                }
            } else if leftKISS && original == nil {
                throw KenwoodControlError.message("\(failure.localizedDescription) A KISS-exit command was sent, but the original data band could not be read. Select the mode again on the handheld.")
            }
            throw failure
        }
    }

    private func read(allowKISSExit: Bool) throws -> KenwoodSettings {
        var id = try identifyAfterTransition(attempts: 2)
        if id == nil {
            guard allowKISSExit else { throw KenwoodControlError.message("The radio did not answer read-only queries. Stop packet reception and set the handheld TNC to Off before checking again.") }
            try leaveKISS()
            id = try identifyAfterTransition()
        }
        guard let id else {
            throw KenwoodControlError.message("The radio did not answer PC commands after leaving KISS. Check its USB connection and try reading the settings again.")
        }
        let model = id.dropFirst(3).trimmingCharacters(in: .whitespaces)
        guard model == "TH-D74" || model == "TH-D74A" || model == "TH-D74E" else {
            throw KenwoodControlError.message("The selected USB device did not identify as a supported TH-D74. Check the cable and USB settings.")
        }
        guard let tn = try query("TN"), let state = Self.tnc(tn) else {
            throw KenwoodControlError.message("The radio did not report its TNC mode and data band.")
        }
        // Save restoration information before optional firmware queries can fail or be cancelled.
        var result = KenwoodSettings(model: model, firmware: nil, mode: leftKISS ? .kiss : state.0,
                                     band: state.1, speed: nil, bands: [:], beaconControl: nil,
                                     kissOnUSB: leftKISS)
        original = result
        let firmware = try query("FV")?.dropFirst(3).trimmingCharacters(in: .whitespaces)
        result = KenwoodSettings(model: model, firmware: firmware, mode: result.mode, band: result.band,
                                 speed: Self.scalar(try query("AS"), prefix: "AS").flatMap(KenwoodPacketSpeed.init),
                                 bands: [:], beaconControl: Self.scalar(try query("PT"), prefix: "PT"), kissOnUSB: leftKISS)
        result.controlBand = Self.scalar(try query("BC"), prefix: "BC").flatMap { (0...1).contains($0) ? $0 : nil }
        result.dualBand = Self.scalar(try query("DL"), prefix: "DL").flatMap { (0...1).contains($0) ? $0 : nil }
        result.audioOutput = Self.scalar(try query("IO"), prefix: "IO").flatMap { (0...2).contains($0) ? $0 : nil }
        result.bands = try readBandSettings()
        result.battery = readBattery()
        result.readAt = .now
        original = result
        if allowKISSExit, result.mode == .kiss, !leftKISS {
            // After changing Menu 983, TN can still report KISS while USB is
            // answering PC commands. Re-enter the same mode/data band before
            // treating that command parser as evidence of another route.
            // Capture the full baseline first so a failed transition can recover.
            changed = true
            try selectMode(.off, band: result.band)
            try selectMode(.kiss, band: result.band)
            if try query("ID", timeout: kissCheck) == nil {
                try leaveKISS()
                guard let identity = try identifyAfterTransition(),
                      identity == "ID \(result.model)",
                      try query("TN").flatMap(Self.tnc)?.1 == result.band else {
                    throw KenwoodControlError.message("USB KISS could not be checked after restarting it. Read the radio settings again.")
                }
                result.kissOnUSB = true
                original = result
            }
        }
        return result
    }

    private func readBandSettings() throws -> [KenwoodBand: KenwoodBandSettings] {
        var bands: [KenwoodBand: KenwoodBandSettings] = [:]
        for band in KenwoodBand.allCases {
            bands[band] = KenwoodBandSettings(
                frequency: Self.bandValue(try query("FQ \(band.rawValue)"), prefix: "FQ", band: band).flatMap(UInt32.init)
                    .flatMap { (100_000...524_000_000).contains($0) ? $0 : nil },
                memoryMode: Self.bandValue(try query("VM \(band.rawValue)"), prefix: "VM", band: band).flatMap(Int.init)
                    .flatMap { (0...3).contains($0) ? $0 : nil },
                modulation: Self.bandValue(try query("MD \(band.rawValue)"), prefix: "MD", band: band).flatMap(Int.init)
                    .flatMap { (0...9).contains($0) ? $0 : nil },
                squelch: Self.bandValue(try query("SQ \(band.rawValue)"), prefix: "SQ", band: band)
                    .flatMap(Int.init).flatMap { (0...5).contains($0) ? $0 : nil },
                power: readPower(band))
            if bands[band]?.memoryMode == 1 {
                bands[band]?.memoryChannel = try readMemoryChannel(band)
            }
            if bands[band]?.memoryMode == 0 {
                let current = bands[band]
                bands[band]?.vfoFrequency = current?.frequency
                bands[band]?.vfoModulation = current?.modulation
            } else if let response = try query("FO \(band.rawValue)", timeout: .milliseconds(250)) {
                let fields = response.dropFirst(3).split(separator: ",", omittingEmptySubsequences: false)
                if fields.count == 21, fields[0] == String(band.rawValue) {
                    bands[band]?.vfoFrequency = UInt32(fields[1]).flatMap { (100_000...524_000_000).contains($0) ? $0 : nil }
                    bands[band]?.vfoModulation = Int(fields[5]).flatMap { (0...9).contains($0) ? $0 : nil }
                }
            }
        }
        return bands
    }

    private func readMemoryChannel(_ band: KenwoodBand) throws -> Int? {
        guard let response = try query("MR \(band.rawValue)"), response.hasPrefix("MR ") else { return nil }
        // Firmware replies have been observed with and without a band prefix.
        let fields = response.dropFirst(3).split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 1 || (fields.count == 2 && fields[0] == String(band.rawValue)),
              let value = fields.last.flatMap({ Int($0) }), (0...999).contains(value) else { return nil }
        return value
    }

    private func readPower(_ band: KenwoodBand) -> KenwoodTransmitPower? {
        guard let response = try? query("PC \(band.rawValue)", timeout: .milliseconds(250)),
              let value = Self.bandValue(response, prefix: "PC", band: band).flatMap(Int.init) else { return nil }
        return KenwoodTransmitPower(rawValue: value)
    }

    private func readBattery() -> KenwoodBatteryReading? {
        guard let response = try? query("BL", timeout: .milliseconds(250)),
              let value = Self.scalar(response, prefix: "BL"), let level = KenwoodBatteryLevel(rawValue: value) else { return nil }
        return KenwoodBatteryReading(level: level, readAt: .now)
    }

    private func apply(_ draft: KenwoodSetupDraft, to snapshot: KenwoodSettings) throws -> KenwoodSettings {
        let changes = try draft.changes(from: snapshot)
        guard !changes.isEmpty else {
            if leftKISS { try selectMode(.kiss, band: snapshot.band, verifyUSB: true) }
            return snapshot
        }
        changed = true
        try selectMode(.off, band: snapshot.band)
        var result = snapshot
        if let active = try draft.previousActiveBand(from: snapshot) {
            // Record before writing: a failed read-back may still have changed BC.
            oldControlBand = active.rawValue
            do {
                try setAndVerify("BC \(draft.band.rawValue)", query: "BC", expected: "BC \(draft.band.rawValue)")
            } catch {
                throw KenwoodControlError.message("Could not activate \(draft.band.label) for packet setup in single-band mode. \(error.localizedDescription)")
            }
            result.controlBand = draft.band.rawValue
        }
        let useVFO = try draft.switchesToVFO(from: snapshot)
        if useVFO {
            // Full rollback must restore the hidden VFO as well as Call/memory selection.
            configurationChanged = true
            try setAndVerify("VM \(draft.band.rawValue),0", query: "VM \(draft.band.rawValue)", expected: "VM \(draft.band.rawValue),0")
            result.bands[draft.band]?.memoryMode = 0
            result.bands[draft.band]?.memoryChannel = nil
        }
        for band in KenwoodBand.allCases {
            if let power = draft.powers[band], let old = snapshot.bands[band]?.power, power != old {
                oldPowers[band] = old
                try setAndVerify("PC \(band.rawValue),\(power.rawValue)", query: "PC \(band.rawValue)", expected: "PC \(band.rawValue),\(power.rawValue)")
                result.bands[band]?.power = power
            }
        }
        result.readAt = .now
        if let speed = snapshot.speed, draft.speed != speed {
            oldSpeed = speed
            try setAndVerify("AS \(draft.speed.rawValue)", query: "AS", expected: "AS \(draft.speed.rawValue)")
            result.speed = draft.speed
        }
        if let old = snapshot.bands[draft.band]?.frequency, try draft.frequency() != old || useVFO {
            guard let memory = snapshot.bands[draft.band]?.memoryMode else { throw KenwoodControlError.message("Frequency source was not reported.") }
            guard memory == 0 || useVFO else { throw KenwoodControlError.message("Select VFO on the data band before changing its frequency.") }
            let frequency = try draft.frequency()
            oldFrequencies[draft.band] = old
            let text = String(format: "%010u", frequency)
            try setAndVerify("FQ \(draft.band.rawValue),\(text)", query: "FQ \(draft.band.rawValue)", expected: "FQ \(draft.band.rawValue),\(text)", numericFrequency: frequency)
            result.bands[draft.band]?.frequency = frequency
            result.bands[draft.band]?.vfoFrequency = frequency
        }
        if draft.mode != .off, let mode = snapshot.bands[draft.band]?.modulation, mode != 0 || useVFO {
            oldModulations[draft.band] = mode
            try setAndVerify("MD \(draft.band.rawValue),0", query: "MD \(draft.band.rawValue)", expected: "MD \(draft.band.rawValue),0")
            result.bands[draft.band]?.modulation = 0
            result.bands[draft.band]?.vfoModulation = 0
        }
        if draft.mode == .aprs, snapshot.beaconControl != 0 {
            oldBeacon = snapshot.beaconControl
            try setAndVerify("PT 0", query: "PT", expected: "PT 0")
            result.beaconControl = 0
        }
        if let squelch = draft.squelch, let old = snapshot.bands[draft.band]?.squelch, squelch != old {
            oldSquelches[draft.band] = old
            try setAndVerify("SQ \(draft.band.rawValue),\(squelch)", query: "SQ \(draft.band.rawValue)",
                             expected: "SQ \(draft.band.rawValue),\(squelch)")
            result.bands[draft.band]?.squelch = squelch
        }
        try selectMode(draft.mode, band: draft.band, verifyUSB: draft.mode == .kiss)
        result.mode = draft.mode; result.band = draft.band; result.kissOnUSB = draft.mode == .kiss
        return result
    }

    private func restore(_ settings: KenwoodSettings) throws {
        // A failed transition may already have entered KISS. Recover the command interface first.
        if try identifyAfterTransition(attempts: 2) == nil {
            try leaveKISS()
            guard try identifyAfterTransition() != nil else { throw KenwoodControlError.message("The radio no longer answers setup commands.") }
        }
        try restoreGPSOutput()
        if configurationChanged {
            try writeConfiguration(settings)
            return
        }
        if changed {
            try stopCurrentTNC()
            var memoryModes = oldMemoryModes
            for band in Set(oldFrequencies.keys).union(oldModulations.keys) {
                guard let memory = Self.bandValue(try query("VM \(band.rawValue)"), prefix: "VM", band: band).flatMap(Int.init) else {
                    throw KenwoodControlError.message("The frequency source could not be verified during restoration.")
                }
                if memory != 0 {
                    if memoryModes[band] == nil { memoryModes[band] = memory }
                    try setAndVerify("VM \(band.rawValue),0", query: "VM \(band.rawValue)", expected: "VM \(band.rawValue),0")
                }
            }
            for (band, frequency) in oldFrequencies {
                let value = String(format: "%010u", frequency)
                try setAndVerify("FQ \(band.rawValue),\(value)", query: "FQ \(band.rawValue)", expected: "FQ \(band.rawValue),\(value)", numericFrequency: frequency)
            }
            for (band, value) in oldModulations { try setAndVerify("MD \(band.rawValue),\(value)", query: "MD \(band.rawValue)", expected: "MD \(band.rawValue),\(value)") }
            for (band, value) in memoryModes { try setAndVerify("VM \(band.rawValue),\(value)", query: "VM \(band.rawValue)", expected: "VM \(band.rawValue),\(value)") }
            for (band, value) in oldSquelches {
                try setAndVerify("SQ \(band.rawValue),\(value)", query: "SQ \(band.rawValue)", expected: "SQ \(band.rawValue),\(value)")
            }
            for (band, value) in oldPowers {
                try setAndVerify("PC \(band.rawValue),\(value.rawValue)", query: "PC \(band.rawValue)", expected: "PC \(band.rawValue),\(value.rawValue)")
            }
            if let value = oldIFOutput { try setAndVerify("IO \(value)", query: "IO", expected: "IO \(value)") }
            if let value = oldControlBand { try setAndVerify("BC \(value)", query: "BC", expected: "BC \(value)") }
            if let value = oldDualBand { try setAndVerify("DL \(value)", query: "DL", expected: "DL \(value)") }
            if let value = oldSpeed { try setAndVerify("AS \(value.rawValue)", query: "AS", expected: "AS \(value.rawValue)") }
            if let value = oldBeacon { try setAndVerify("PT \(value)", query: "PT", expected: "PT \(value)") }
        }
        if changed || leftKISS {
            try selectMode(settings.mode, band: settings.band, verifyUSB: settings.mode == .kiss && settings.kissOnUSB)
        }
    }

    private func stopCurrentTNC() throws {
        // Recovery may start on a different active/data band than the baseline.
        // Disable the actual TNC before restoring the original active band.
        guard let reply = try query("TN"), let current = Self.tnc(reply) else {
            throw KenwoodControlError.message("The current TNC data band could not be verified before restoration.")
        }
        try selectMode(.off, band: current.1)
    }

    private func selectMode(_ mode: KenwoodTNCMode, band: KenwoodBand, verifyUSB: Bool = false) throws {
        // Firmware 1.10 can reject a redundant Off command. A fresh matching
        // read-back is sufficient; retain explicit data-band changes below.
        if mode == .off, let response = try query("TN"), let current = Self.tnc(response),
           current.0 == .off, current.1 == band { return }
        let expected = "TN \(mode.rawValue),\(band.rawValue)"
        guard let response = try query(expected), response == expected || response == "TN" else {
            let guidance = mode == .off ? "" : " Check that \(band.label) is active on the handheld when using single-band mode."
            throw KenwoodControlError.message("The radio did not accept \(mode.label) on \(band.label).\(guidance)")
        }
        if mode == .kiss {
            try settleTransition()
            if verifyUSB, try query("ID", timeout: kissCheck) != nil {
                throw KenwoodControlError.message("KISS is routed to another interface. Set Menu 983 (KISS TNC) to USB on the handheld.")
            }
        } else {
            guard try query("TN") == expected else { throw KenwoodControlError.message("TNC mode read-back did not match the requested setting.") }
        }
    }

    private func setAndVerify(_ set: String, query get: String, expected: String, numericFrequency: UInt32? = nil) throws {
        _ = try query(set)
        let actual = try query(get)
        if let frequency = numericFrequency, let band = KenwoodBand(rawValue: Int(get.suffix(1)) ?? -1),
           Self.bandValue(actual, prefix: "FQ", band: band).flatMap(UInt32.init) == frequency { return }
        guard actual == expected else { throw KenwoodControlError.message("The radio did not verify the requested \(get.prefix(2)) setting. Original settings will be restored.") }
    }

    private func query(_ command: String, timeout: Duration? = nil) throws -> String? {
        try Task<Never, Never>.checkCancellation()
        // Commands are generated from enums/numeric values, never accepted as arbitrary user text.
        let prefix = String(command.prefix(2))
        guard ["ID", "FV", "TN", "AS", "PT", "FQ", "VM", "MD", "GP", "GS", "IO", "BC", "DL", "SQ", "BL", "PC", "MR", "FO"].contains(prefix),
              prefix != "BL" || command == "BL",
              prefix != "FO" || command == "FO 0" || command == "FO 1",
              !command.contains("\r"), !command.contains("\n") else { throw KenwoodControlError.message("Unsupported setup command.") }
        for attempt in 0..<4 {
            try Task<Never, Never>.checkCancellation()
            try transport.write(Array((command + "\r").utf8))
            let deadline = ContinuousClock.now.advanced(by: timeout ?? self.timeout)
            var busy = false
            reply: while ContinuousClock.now < deadline {
                try Task<Never, Never>.checkCancellation()
                if let bytes = try transport.read() {
                    for line in replies(bytes) {
                        if line == "?" { busy = true; break reply }
                        if line == "N" { return nil }
                        if line == prefix || line.hasPrefix(prefix + " ") { return line }
                    }
                }
            }
            guard busy else { return nil }
            guard attempt < 3 else { throw KenwoodControlError.message("The radio is busy and did not accept the \(prefix) command. Wait briefly and read its settings again.") }
            try pauseBeforeRetry()
        }
        return nil
    }

    private func leaveKISS() throws {
        try transport.write([0xC0, 0xFF, 0xC0])
        leftKISS = true
        try settleTransition()
    }

    private func identifyAfterTransition(attempts: Int = 3) throws -> String? {
        for attempt in 0..<attempts {
            if let id = try query("ID") { return id }
            if attempt + 1 < attempts { try pauseBeforeRetry() }
        }
        return nil
    }

    private func settleTransition() throws {
        // The command parser is not ready immediately after a TNC mode change.
        // Drain old KISS traffic before starting a new PC-command exchange.
        let deadline = ContinuousClock.now.advanced(by: transitionWait)
        while ContinuousClock.now < deadline {
            try Task<Never, Never>.checkCancellation()
            if let bytes = try transport.read() { _ = replies(bytes) }
        }
        framer = KenwoodReplyFramer()
    }

    private func pauseBeforeRetry() throws {
        let deadline = ContinuousClock.now.advanced(by: retryWait)
        while ContinuousClock.now < deadline {
            try Task<Never, Never>.checkCancellation()
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    private func replies(_ bytes: [UInt8]) -> [String] {
        let lines = framer.append(bytes)
        for line in lines {
            gpsDecoder.consume(line)
            if captureGPSLines, line.hasPrefix("$GP") || line.hasPrefix("$GN") {
                pendingGPSLines.append(line)
                if pendingGPSLines.count > 64 { pendingGPSLines.removeFirst() }
            }
        }
        return lines
    }

    private func collectGPS(timeout: Duration) throws -> (KenwoodGPSFix?, String) {
        if let reason = try configureGPSOutput(satelliteDetails: false) { return (nil, reason + " Beacon coordinates are unchanged.") }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            try Task<Never, Never>.checkCancellation()
            if let fix = gpsDecoder.fix, (-15...120).contains(Date().timeIntervalSince(fix.timestamp)) {
                return (fix, "Radio GPS coordinates copied to this beacon. Review the position before selecting Send Beacon Once.")
            }
            if let bytes = try transport.read() { _ = replies(bytes) }
        }
        return (nil, "No current GPS fix arrived. Give the radio a clear view of the sky, set Menu 981 (PC Output GPS) to USB, and enable RMC or GGA in Menu 406. Beacon coordinates are unchanged.")
    }

    private func configureGPSOutput(satelliteDetails: Bool) throws -> String? {
        guard let mode = Self.flags(try query("GP"), prefix: "GP", count: 2) else {
            return "This firmware did not report GPS status. Check GPS and USB output settings on the handheld."
        }
        guard mode[0] == 1 else {
            return "The radio’s GPS is off. Enable Menu 400 (Built-in GPS) and try again."
        }
        // Unknown sentence layouts are left intact; an existing RMC/GGA stream can still be read.
        if let sentences = Self.flags(try query("GS"), prefix: "GS", count: 6) {
            var enabled = sentences
            if satelliteDetails { for index in [0, 2, 3, 4] { enabled[index] = 1 } }
            else if sentences[0] == 0 && sentences[4] == 0 { enabled[4] = 1 }
            if enabled != sentences {
                oldGPSSentences = sentences
                let value = enabled.map(String.init).joined(separator: ",")
                try setAndVerify("GS \(value)", query: "GS", expected: "GS \(value)")
            }
        }
        if mode[1] == 0 {
            oldGPSMode = mode
            try setAndVerify("GP 1,1", query: "GP", expected: "GP 1,1")
        }
        return nil
    }

    private func restoreGPSOutput() throws {
        if let values = oldGPSSentences {
            let value = values.map(String.init).joined(separator: ",")
            try setAndVerify("GS \(value)", query: "GS", expected: "GS \(value)")
            oldGPSSentences = nil
        }
        if let values = oldGPSMode {
            let value = values.map(String.init).joined(separator: ",")
            try setAndVerify("GP \(value)", query: "GP", expected: "GP \(value)")
            oldGPSMode = nil
        }
    }

    private static func flags(_ text: String?, prefix: String, count: Int) -> [Int]? {
        guard let text, text.hasPrefix(prefix + " ") else { return nil }
        let values = text.dropFirst(3).split(separator: ",", omittingEmptySubsequences: false)
        guard values.count == count, values.allSatisfy({ $0 == "0" || $0 == "1" }) else { return nil }
        return values.compactMap { Int($0) }
    }

    private static func scalar(_ text: String?, prefix: String) -> Int? {
        guard let text, text.hasPrefix(prefix + " ") else { return nil }
        return Int(text.dropFirst(prefix.count + 1))
    }
    private static func bandValue(_ text: String?, prefix: String, band: KenwoodBand) -> String? {
        guard let text, text.hasPrefix("\(prefix) \(band.rawValue),") else { return nil }
        return String(text.dropFirst(prefix.count + 3))
    }
    private static func tnc(_ text: String) -> (KenwoodTNCMode, KenwoodBand)? {
        guard text.hasPrefix("TN ") else { return nil }
        let parts = text.dropFirst(3).split(separator: ",")
        guard parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]),
              let mode = KenwoodTNCMode(rawValue: a), let band = KenwoodBand(rawValue: b) else { return nil }
        return (mode, band)
    }
}


extension KenwoodSettings {
    var configurationProblem: String? {
        guard ["TH-D74", "TH-D74A", "TH-D74E"].contains(model), let firmware, !firmware.isEmpty,
              firmware.utf8.count <= 80, bands.count == 2 else { return "Model, firmware, or both bands were not captured." }
        for band in KenwoodBand.allCases {
            guard let value = bands[band], let frequency = value.frequency, (100_000...524_000_000).contains(frequency),
                  let source = value.memoryMode, (0...2).contains(source),
                  let modulation = value.modulation, (0...9).contains(modulation),
                  let vfo = value.vfoFrequency, (100_000...524_000_000).contains(vfo),
                  let vfoMode = value.vfoModulation, (0...9).contains(vfoMode),
                  let squelch = value.squelch, (0...5).contains(squelch), value.power != nil else {
                return "\(band.label) lacks supported operating or underlying VFO settings. This snapshot cannot be fully restored."
            }
            if source == 0, frequency != vfo || modulation != vfoMode {
                return "\(band.label) VFO fields are inconsistent."
            }
            if source == 1, value.memoryChannel.map({ (0...999).contains($0) }) != true {
                return "\(band.label) memory-channel identity was not captured."
            }
        }
        guard speed != nil, controlBand.map({ (0...1).contains($0) }) == true,
              dualBand.map({ (0...1).contains($0) }) == true,
              audioOutput.map({ (0...2).contains($0) }) == true else { return "Packet, control-band, display, or audio routing settings were not captured." }
        guard beaconControl == 0 else { return "Automatic beacon restoration is unsupported. Save a setup with manual beacon control for a restorable snapshot." }
        if mode == .kiss && !kissOnUSB { return "KISS must be routed to USB for verified restoration." }
        return nil
    }

    func configurationChanges(from old: Self) -> [String] {
        var result: [String] = []
        for band in KenwoodBand.allCases {
            guard let a = old.bands[band], let b = bands[band] else { continue }
            if a.frequency != b.frequency { result.append("\(band.label) frequency: \(a.frequency.map(KenwoodSetupDraft.mhz) ?? "unknown") → \(b.frequency.map(KenwoodSetupDraft.mhz) ?? "unknown") MHz") }
            if a.memoryMode != b.memoryMode || a.memoryChannel != b.memoryChannel {
                result.append("\(band.label) source: \(a.sourceDescription) → \(b.sourceDescription)")
            }
            if a.modulation != b.modulation { result.append("\(band.label) mode: \(a.modulation.map(String.init) ?? "unknown") → \(b.modulation.map(String.init) ?? "unknown")") }
            if a.vfoFrequency != b.vfoFrequency || a.vfoModulation != b.vfoModulation { result.append("\(band.label) underlying VFO frequency/mode will be restored.") }
            if a.power != b.power { result.append("\(band.label) power: \(a.power?.label ?? "unknown") → \(b.power?.label ?? "unknown")") }
            if a.squelch != b.squelch { result.append("\(band.label) squelch: \(a.squelch.map(String.init) ?? "unknown") → \(b.squelch.map(String.init) ?? "unknown")") }
        }
        if old.mode != mode || old.band != band { result.append("TNC/data band: \(old.mode.label) · \(old.band.label) → \(mode.label) · \(band.label)") }
        if old.speed != speed { result.append("Packet speed: \(old.speed?.label ?? "unknown") → \(speed?.label ?? "unknown")") }
        if old.controlBand != controlBand { result.append("Restore selected/control band.") }
        if old.dualBand != dualBand { result.append("Restore single/dual-band display.") }
        if old.audioOutput != audioOutput { result.append("Restore USB audio routing.") }
        if old.beaconControl != beaconControl { result.append("Restore manual beacon control.") }
        return result
    }
}

extension KenwoodBandSettings {
    var sourceDescription: String {
        switch memoryMode {
        case 0: "VFO"
        case 1: memoryChannel.map { String(format: "Memory %03d", $0) } ?? "Memory (channel unknown)"
        case 2: "Call"
        default: "Unsupported source"
        }
    }
}
