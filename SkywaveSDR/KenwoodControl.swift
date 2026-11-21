import Foundation

enum KenwoodAudioOutput: Int, Sendable {
    case af = 0, detect = 2
    var label: String { self == .af ? "AF" : "Detect" }
}

enum KenwoodBatteryLevel: Int, CaseIterable, Sendable {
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

struct KenwoodBatteryReading: Equatable, Sendable {
    let level: KenwoodBatteryLevel
    let readAt: Date
}

enum KenwoodBand: Int, CaseIterable, Identifiable, Sendable {
    case a, b
    var id: Self { self }
    var label: String { self == .a ? "Band A" : "Band B" }
}

enum KenwoodTNCMode: Int, CaseIterable, Identifiable, Sendable {
    case off, aprs, kiss
    var id: Self { self }
    var label: String {
        switch self { case .off: "Off"; case .aprs: "APRS"; case .kiss: "KISS" }
    }
}

enum KenwoodPacketSpeed: Int, CaseIterable, Identifiable, Sendable {
    case baud1200, baud9600
    var id: Self { self }
    var label: String { self == .baud1200 ? "1200 bps" : "9600 bps" }
}

struct KenwoodBandSettings: Equatable, Sendable {
    var frequency: UInt32?
    var memoryMode: Int?
    var modulation: Int?
    var squelch: Int? = nil
}

struct KenwoodSettings: Equatable, Sendable {
    let model: String
    let firmware: String?
    var mode: KenwoodTNCMode
    var band: KenwoodBand
    var speed: KenwoodPacketSpeed?
    var bands: [KenwoodBand: KenwoodBandSettings]
    var beaconControl: Int?
    var kissOnUSB: Bool
    var battery: KenwoodBatteryReading? = nil

    // Battery telemetry must not invalidate a user's settings preview before Apply.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model == rhs.model && lhs.firmware == rhs.firmware && lhs.mode == rhs.mode &&
        lhs.band == rhs.band && lhs.speed == rhs.speed && lhs.bands == rhs.bands &&
        lhs.beaconControl == rhs.beaconControl && lhs.kissOnUSB == rhs.kissOnUSB
    }

    func draft() -> KenwoodSetupDraft {
        KenwoodSetupDraft(mode: mode, band: band, speed: speed ?? .baud1200,
                          frequencyMHz: bands[band]?.frequency.map(KenwoodSetupDraft.mhz) ?? "",
                          squelch: bands[band]?.squelch)
    }
}

struct KenwoodSetupDraft: Equatable, Sendable {
    var mode = KenwoodTNCMode.kiss
    var band = KenwoodBand.a
    var speed = KenwoodPacketSpeed.baud1200
    var frequencyMHz = "144.390000"
    var squelch: Int? = nil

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
        if mode != current.mode { result.append("TNC: \(current.mode.label) → \(mode.label)") }
        if band != current.band { result.append("Data band: \(current.band.label) → \(band.label)") }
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
                guard memory == 0 else { throw APRSOperationError.invalid("Select VFO on \(band.label) on the handheld before changing its frequency.") }
            }
        }
        if mode != .off, let old = current.bands[band]?.modulation, old != 0 {
            guard current.bands[band]?.memoryMode == 0 else { throw APRSOperationError.invalid("Select FM on \(band.label) on the handheld before enabling packet mode.") }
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

enum KenwoodReceiveMode: Int, CaseIterable, Identifiable, Sendable {
    case fm = 0, am = 2, lsb = 3, usb = 4, cw = 5, nfm = 6, wfm = 8, reverseCW = 9
    var id: Self { self }
    var label: String {
        switch self { case .fm: "FM"; case .am: "AM"; case .lsb: "LSB"; case .usb: "USB"
        case .cw: "CW"; case .nfm: "NFM"; case .wfm: "Wide FM"; case .reverseCW: "Reverse CW" }
    }
}

struct KenwoodDeskState: Equatable, Sendable {
    let frequency: UInt32
    let mode: Int
    let memoryMode: Int
    let squelch: Int?
    var battery: KenwoodBatteryReading? = nil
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
    func run(apply draft: KenwoodSetupDraft? = nil, expected: KenwoodSettings? = nil, allowKISSExit: Bool = true) async throws -> KenwoodSettings {
        try await transaction(allowKISSExit: allowKISSExit) { snapshot in
            if let draft {
                if let expected, snapshot != expected {
                    throw KenwoodControlError.message("The radio settings changed since they were read. Read Current Settings again and review the changes before applying.")
                }
                let result = try apply(draft, to: snapshot)
                return result
            }
            if leftKISS { try selectMode(.kiss, band: snapshot.band, verifyUSB: true) }
            return snapshot
        }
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
                    _ update: @Sendable ([String], KenwoodGPSFix?) -> Void) async throws {
        captureGPSLines = true
        try await transaction(allowKISSExit: true) { snapshot in
            batteryUpdate(snapshot.battery)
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

    /// Receiver Desk owns Band B in single-band AF mode. Only explicit commands tune it.
    func receiverDesk(commands: KenwoodDeskCommands, batteryInterval: Duration = .seconds(30), initialFrequency: UInt32? = nil,
                      initialMode: KenwoodReceiveMode = .usb,
                      output: KenwoodAudioOutput = .af,
                      update: @Sendable (KenwoodDeskState) -> Void) async throws {
        try await transaction(allowKISSExit: true) { snapshot in
            guard let io = Self.scalar(try query("IO"), prefix: "IO"), (0...2).contains(io),
                  let band = Self.scalar(try query("BC"), prefix: "BC"), (0...1).contains(band),
                  let dual = Self.scalar(try query("DL"), prefix: "DL"), (0...1).contains(dual) else {
                throw KenwoodControlError.message("The radio did not report AF output and band controls required by Receiver Desk.")
            }
            changed = true
            try selectMode(.off, band: snapshot.band)
            if io != 0 { oldIFOutput = io; try setAndVerify("IO 0", query: "IO", expected: "IO 0") }
            if band != 1 { oldControlBand = band; try setAndVerify("BC 1", query: "BC", expected: "BC 1") }
            if dual != 1 { oldDualBand = dual; try setAndVerify("DL 1", query: "DL", expected: "DL 1") }
            if let initialFrequency {
                try deskCommand(.vfo)
                try deskCommand(.tune(initialFrequency, initialMode))
                try deskCommand(.squelch(0))
            }
            if output != .af {
                if oldIFOutput == nil { oldIFOutput = io }
                try setAndVerify("IO \(output.rawValue)", query: "IO", expected: "IO \(output.rawValue)")
            }
            var battery = snapshot.battery
            var nextBatteryRead = ContinuousClock.now.advanced(by: batteryInterval)
            while true {
                try Task<Never, Never>.checkCancellation()
                if let command = commands.next() { try deskCommand(command) }
                let currentOutput: Int = try monitoredValue("IO", label: "USB output mode") { response in
                    Self.scalar(response, prefix: "IO").flatMap { (0...2).contains($0) ? $0 : nil }
                }
                guard currentOutput == output.rawValue else {
                    throw KenwoodControlError.message("The Kenwood USB output mode changed. Reception stopped to avoid decoding the wrong signal.")
                }
                let frequency: UInt32 = try monitoredValue("FQ 1", label: "Band B frequency") { response in
                    Self.bandValue(response, prefix: "FQ", band: .b).flatMap(UInt32.init)
                        .flatMap { (100_000...524_000_000).contains($0) ? $0 : nil }
                }
                let mode: Int = try monitoredValue("MD 1", label: "Band B modulation") { response in
                    Self.bandValue(response, prefix: "MD", band: .b).flatMap(Int.init)
                        .flatMap { (0...9).contains($0) ? $0 : nil }
                }
                let memory: Int = try monitoredValue("VM 1", label: "Band B VFO/memory state") { response in
                    Self.bandValue(response, prefix: "VM", band: .b).flatMap(Int.init)
                        .flatMap { (0...3).contains($0) ? $0 : nil }
                }
                let squelch = Self.bandValue(try query("SQ 1"), prefix: "SQ", band: .b).flatMap(Int.init)
                if ContinuousClock.now >= nextBatteryRead {
                    battery = readBattery()
                    nextBatteryRead = .now.advanced(by: batteryInterval)
                }
                update(KenwoodDeskState(frequency: frequency, mode: mode, memoryMode: memory,
                                        squelch: squelch.flatMap { (0...5).contains($0) ? $0 : nil }, battery: battery))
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

    private func deskCommand(_ command: KenwoodDeskCommand) throws {
        switch command {
        case .mode(let mode):
            guard let frequency = Self.bandValue(try query("FQ 1"), prefix: "FQ", band: .b).flatMap(UInt32.init) else {
                throw KenwoodControlError.message("The radio did not report its current frequency before changing mode.")
            }
            try deskCommand(.vfo)
            try deskCommand(.tune(frequency, mode))
        case .vfo:
            guard let memory = Self.bandValue(try query("VM 1"), prefix: "VM", band: .b).flatMap(Int.init), (0...3).contains(memory) else {
                throw KenwoodControlError.message("The radio did not report its frequency source.")
            }
            if memory != 0 {
                if oldMemoryModes[.b] == nil { oldMemoryModes[.b] = memory }
                try setAndVerify("VM 1,0", query: "VM 1", expected: "VM 1,0")
            }
        case .tune(let frequency, let mode):
            guard (100_000...524_000_000).contains(frequency),
                  Self.bandValue(try query("VM 1"), prefix: "VM", band: .b) == "0" else {
                throw KenwoodControlError.message("Select VFO before tuning. Memory channels are not programmed.")
            }
            guard let oldFrequency = Self.bandValue(try query("FQ 1"), prefix: "FQ", band: .b).flatMap(UInt32.init),
                  let oldMode = Self.bandValue(try query("MD 1"), prefix: "MD", band: .b).flatMap(Int.init) else {
                throw KenwoodControlError.message("The radio did not report its current tuning.")
            }
            if oldFrequencies[.b] == nil { oldFrequencies[.b] = oldFrequency }
            if oldModulations[.b] == nil { oldModulations[.b] = oldMode }
            let text = String(format: "%010u", frequency)
            try setAndVerify("FQ 1,\(text)", query: "FQ 1", expected: "FQ 1,\(text)", numericFrequency: frequency)
            try setAndVerify("MD 1,\(mode.rawValue)", query: "MD 1", expected: "MD 1,\(mode.rawValue)")
        case .squelch(let value):
            guard (0...5).contains(value), let previous = Self.bandValue(try query("SQ 1"), prefix: "SQ", band: .b).flatMap(Int.init), (0...5).contains(previous) else {
                throw KenwoodControlError.message("The requested squelch setting is unavailable.")
            }
            if oldSquelches[.b] == nil { oldSquelches[.b] = previous }
            try setAndVerify("SQ 1,\(value)", query: "SQ 1", expected: "SQ 1,\(value)")
        }
    }

    private func transaction<Result>(allowKISSExit: Bool, _ operation: (KenwoodSettings) throws -> Result) async throws -> Result {
        defer { transport.close() }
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
        for band in KenwoodBand.allCases {
            result.bands[band] = KenwoodBandSettings(
                frequency: Self.bandValue(try query("FQ \(band.rawValue)"), prefix: "FQ", band: band).flatMap(UInt32.init),
                memoryMode: Self.bandValue(try query("VM \(band.rawValue)"), prefix: "VM", band: band).flatMap(Int.init),
                modulation: Self.bandValue(try query("MD \(band.rawValue)"), prefix: "MD", band: band).flatMap(Int.init),
                squelch: Self.bandValue(try query("SQ \(band.rawValue)"), prefix: "SQ", band: band)
                    .flatMap(Int.init).flatMap { (0...5).contains($0) ? $0 : nil })
        }
        result.battery = readBattery()
        original = result
        return result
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
        if let speed = snapshot.speed, draft.speed != speed {
            oldSpeed = speed
            try setAndVerify("AS \(draft.speed.rawValue)", query: "AS", expected: "AS \(draft.speed.rawValue)")
            result.speed = draft.speed
        }
        if let old = snapshot.bands[draft.band]?.frequency, try draft.frequency() != old {
            guard let memory = snapshot.bands[draft.band]?.memoryMode else { throw KenwoodControlError.message("Frequency source was not reported.") }
            guard memory == 0 else { throw KenwoodControlError.message("Select VFO on the data band before changing its frequency.") }
            let frequency = try draft.frequency()
            oldFrequencies[draft.band] = old
            let text = String(format: "%010u", frequency)
            try setAndVerify("FQ \(draft.band.rawValue),\(text)", query: "FQ \(draft.band.rawValue)", expected: "FQ \(draft.band.rawValue),\(text)", numericFrequency: frequency)
            result.bands[draft.band]?.frequency = frequency
        }
        if draft.mode != .off, let mode = snapshot.bands[draft.band]?.modulation, mode != 0 {
            oldModulations[draft.band] = mode
            try setAndVerify("MD \(draft.band.rawValue),0", query: "MD \(draft.band.rawValue)", expected: "MD \(draft.band.rawValue),0")
            result.bands[draft.band]?.modulation = 0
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
        if changed {
            try selectMode(.off, band: settings.band)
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

    private func selectMode(_ mode: KenwoodTNCMode, band: KenwoodBand, verifyUSB: Bool = false) throws {
        let expected = "TN \(mode.rawValue),\(band.rawValue)"
        guard let response = try query(expected), response == expected || response == "TN" else {
            throw KenwoodControlError.message("The radio did not accept \(mode.label) on \(band.label).")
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
        guard ["ID", "FV", "TN", "AS", "PT", "FQ", "VM", "MD", "GP", "GS", "IO", "BC", "DL", "SQ", "BL"].contains(prefix),
              prefix != "BL" || command == "BL",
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
