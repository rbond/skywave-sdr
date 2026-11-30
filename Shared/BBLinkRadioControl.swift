import Foundation

/// One exclusive serial-command transaction over the existing BLE connection.
/// The only binary frame it sends is KISS Exit. ASCII is never sent before Exit.
@MainActor final class BBLinkRadioControl {
    private(set) var diagnosticCommand: String?
    private struct ReplyTimeout: LocalizedError {
        let prefix: String
        let connectionName: String
        var errorDescription: String? { "No \(prefix) reply arrived through \(connectionName)." }
    }
    typealias Writer = ([UInt8], @escaping (Result<Void, Error>) -> Void) -> Void
    private let write: Writer
    private let address: [UInt8]
    private let now: () -> Date
    private let settle: Duration
    private let timeout: Duration
    private let connectionName: String
    private var framer = BBLinkCommandFramer()
    private var pending: (id: UUID, prefix: String, continuation: CheckedContinuation<String, Error>)?
    private var deadline: Task<Void, Never>?
    private var aborted = false
    private var closed = false
    private var recovering = false

    init(address: [UInt8], settle: Duration = .milliseconds(500), timeout: Duration = .seconds(3), connectionName: String = "B.B. Link",
         now: @escaping () -> Date = { .now }, write: @escaping Writer) {
        self.address = address; self.settle = settle; self.timeout = timeout; self.connectionName = connectionName; self.now = now; self.write = write
    }
    func abort() { aborted = true; finish(.failure(APRSOperationError.invalid("Packet setup was interrupted."))) }
    func invalidate() { closed = true; abort() }
    private func check() throws {
        guard !closed, !aborted || recovering else { throw APRSOperationError.invalid("Packet setup was interrupted. Restore packet mode on the handheld if recovery cannot finish.") }
    }
    func receive(_ bytes: [UInt8]) {
        for line in framer.append(bytes) {
            guard let pending else { continue }
            if line == "N" || line == "?" { finish(.failure(APRSOperationError.invalid("The radio rejected \(pending.prefix). No unsupported command is retried automatically."))) }
            else if line == pending.prefix || line.hasPrefix(pending.prefix + " ") { finish(.success(line)) }
        }
    }
    private func finish(_ result: Result<String, Error>, id: UUID? = nil) {
        guard let pending, id == nil || id == pending.id else { return }
        self.pending = nil; deadline?.cancel(); deadline = nil
        pending.continuation.resume(with: result)
    }
    private func command(_ text: String) async throws -> String {
        try check()
        let prefix = String(text.prefix(2))
        guard ["TN", "ID", "FV", "AS", "FQ", "MD", "VM", "BC", "DL", "FO", "MR"].contains(prefix),
              text.utf8.allSatisfy({ (32...126).contains($0) }), text.utf8.count <= 32, pending == nil else {
            throw APRSOperationError.invalid("Invalid or overlapping packet setup command.")
        }
        diagnosticCommand = prefix
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            pending = (id, prefix, continuation)
            deadline = Task { [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: self.timeout)
                guard !Task.isCancelled else { return }
                self.finish(.failure(ReplyTimeout(prefix: prefix, connectionName: self.connectionName)), id: id)
            }
            write(Array((text + "\r").utf8)) { [weak self] result in
                if case .failure(let error) = result { self?.finish(.failure(error), id: id) }
            }
        }
    }
    func leaveKISS() async throws {
        try check()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in write([0xC0, 0xFF, 0xC0]) { continuation.resume(with: $0) } }
        try await Task.sleep(for: settle)
        try check(); framer = BBLinkCommandFramer()
    }
    /// BLE submission does not confirm that the bridge forwarded Exit or that
    /// the radio's command parser is ready. Retry only the read-only TN probe;
    /// if both probes are silent, retry Exit once. Never retry configuration writes.
    func pauseKISS() async throws -> Int {
        for exitAttempt in 0..<2 {
            // Let a just-completed adapter status request finish forwarding.
            // B.B. Link can drop passthrough bytes while its command queue is busy.
            try await Task.sleep(for: settle)
            try await leaveKISS()
            for probeAttempt in 0..<2 {
                do { return try await dataBand() }
                catch is ReplyTimeout {
                    try check()
                    if probeAttempt == 0 { try await Task.sleep(for: settle) }
                }
            }
            if exitAttempt == 0 { try check() }
        }
        throw APRSOperationError.invalid("No TN reply arrived through \(connectionName) after two KISS-exit attempts. No packet settings were changed. Disconnect the packet connection, reselect KISS 12/96 on the handheld, reconnect and read again.")
    }
    func dataBand() async throws -> Int {
        let fields = try await values("TN")
        guard fields.count == 2, fields[0] == 0, (0...1).contains(fields[1]) else {
            throw APRSOperationError.invalid("The radio did not leave KISS on the Bluetooth command interface. Check Menu 983 and the handheld.")
        }
        return Int(fields[1])
    }
    private func values(_ query: String) async throws -> [UInt32] {
        let reply = try await command(query)
        let pieces = reply.dropFirst(3).split(separator: ",", omittingEmptySubsequences: false)
        let parsed = pieces.compactMap { UInt32($0) }
        guard reply.hasPrefix(String(query.prefix(2)) + " "), !pieces.isEmpty, parsed.count == pieces.count else {
            throw APRSOperationError.invalid("The radio returned an invalid \(query.prefix(2)) value.")
        }
        return parsed
    }
    private func scalar(_ query: String) async throws -> Int {
        let fields = try await values(query)
        guard fields.count == 1, fields[0] <= 10 else { throw APRSOperationError.invalid("Invalid \(query) read-back.") }
        return Int(fields[0])
    }
    private func bandValue(_ prefix: String, _ band: Int) async throws -> UInt32 {
        let fields = try await values("\(prefix) \(band)")
        guard fields.count == 2, fields[0] == UInt32(band) else { throw APRSOperationError.invalid("Invalid Band \(band) \(prefix) reply.") }
        return fields[1]
    }
    private func vfoSettings(_ band: Int) async throws -> (frequency: UInt32, mode: Int) {
        let reply = try await command("FO \(band)")
        let fields = reply.dropFirst(3).split(separator: ",", omittingEmptySubsequences: false)
        // FO includes nonnumeric fields such as URCALL. Only decode the
        // frequency/mode we can restore using individual FQ/MD commands.
        guard reply.hasPrefix("FO "), fields.count == 21, fields[0] == String(band),
              let frequency = UInt32(fields[1]), (100_000...524_000_000).contains(frequency),
              let mode = Int(fields[5]), (0...9).contains(mode) else {
            throw APRSOperationError.invalid("The underlying VFO settings were not reported completely.")
        }
        return (frequency, mode)
    }
    func readSettings() async throws -> PacketRadioSettings {
        let band = try await dataBand()
        let identity = try await command("ID")
        let model = String(identity.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        guard ["TH-D74", "TH-D74A", "TH-D74E"].contains(model) else { throw APRSOperationError.invalid("Packet configuration currently supports TH-D74 only. Other radios retain packet reception; no tuning was changed.") }
        let version = try await command("FV")
        guard version.hasPrefix("FV ") else { throw APRSOperationError.invalid("Firmware identity was not reported.") }
        let speed = try await scalar("AS")
        guard speed <= 1 else { throw APRSOperationError.invalid("Unknown packet speed.") }
        let active = try await scalar("BC"), display = try await scalar("DL")
        guard (0...1).contains(active), (0...1).contains(display) else { throw APRSOperationError.invalid("Active band/display mode was not reported.") }
        var bands: [PacketRadioBandState] = []
        for index in 0...1 {
            let frequency = try await bandValue("FQ", index), mode = try await bandValue("MD", index), source = try await bandValue("VM", index)
            guard mode <= 9, source <= 3 else { throw APRSOperationError.invalid("Incomplete band settings.") }
            var vfoFrequency: UInt32? = source == 0 ? frequency : nil
            var vfoMode: Int? = source == 0 ? Int(mode) : nil
            var memoryChannel: Int?
            if source == 1, let fields = try? await values("MR \(index)"),
               fields.count == 1 || (fields.count == 2 && fields[0] == UInt32(index)),
               let channel = fields.last, channel <= 999 { memoryChannel = Int(channel) }
            if [1, 2].contains(source), let vfo = try? await vfoSettings(index) {
                vfoFrequency = vfo.frequency; vfoMode = vfo.mode
            }
            bands.append(.init(band: index, frequency: frequency, mode: Int(mode), source: Int(source),
                vfoFrequency: vfoFrequency, vfoMode: vfoMode, memoryChannel: memoryChannel))
        }
        let settings = PacketRadioSettings(model: model, firmware: String(version.dropFirst(3)), radioAddress: address, band: band,
            bitsPerSecond: speed == 0 ? 1200 : 9600, activeBand: active, singleBand: display == 1, bands: bands, readAt: now())
        guard settings.valid else { throw APRSOperationError.invalid("The radio did not return complete supported packet settings.") }
        return settings
    }
    private func setScalar(_ prefix: String, _ value: Int) async throws {
        if try await scalar(prefix) == value { return }
        _ = try await command("\(prefix) \(value)")
        guard try await scalar(prefix) == value else { throw APRSOperationError.invalid("\(prefix) did not verify after writing.") }
    }
    private func setBand(_ prefix: String, band: Int, value: UInt32) async throws {
        if try await bandValue(prefix, band) == value { return }
        let text = prefix == "FQ" ? String(format: "%010u", value) : String(value)
        _ = try await command("\(prefix) \(band),\(text)")
        guard try await bandValue(prefix, band) == value else { throw APRSOperationError.invalid("Band \(band) \(prefix) did not verify after writing.") }
    }
    private func selectDataBand(_ band: Int) async throws {
        if try await dataBand() == band { return }
        _ = try await command("TN 0,\(band)")
        guard try await dataBand() == band else { throw APRSOperationError.invalid("The packet data band did not verify.") }
    }
    func apply(_ preset: PacketRadioPreset, baseline: PacketRadioSettings) async throws -> PacketRadioSettings {
        _ = try preset.changes(from: baseline)
        if baseline.singleBand { try await setScalar("BC", preset.band) }
        // Recovery is saved by the caller before any write, including VM.
        try await setBand("VM", band: preset.band, value: 0)
        try await setScalar("AS", preset.bitsPerSecond == 1200 ? 0 : 1)
        try await setBand("MD", band: preset.band, value: 0)
        try await setBand("FQ", band: preset.band, value: preset.frequency)
        try await selectDataBand(preset.band)
        let result = try await readSettings()
        guard result.model == baseline.model, result.firmware == baseline.firmware,
              result.radioAddress == baseline.radioAddress,
              result.band == preset.band, result.bitsPerSecond == preset.bitsPerSecond,
              result.selected.frequency == preset.frequency, result.selected.mode == 0, result.selected.source == 0,
              result.bands.first(where: { $0.band != preset.band }) == baseline.bands.first(where: { $0.band != preset.band }),
              result.singleBand == baseline.singleBand,
              result.activeBand == (baseline.singleBand ? preset.band : baseline.activeBand) else { throw APRSOperationError.invalid("Packet setup read-back did not match. Recovery will be attempted.") }
        return result
    }
    func resumeKISS(band: Int) async throws {
        recovering = true; defer { recovering = false }
        let reply = try await command("TN 2,\(band)")
        guard reply == "TN" || reply == "TN 2,\(band)" else { throw APRSOperationError.invalid("The radio did not acknowledge KISS restoration.") }
        try await Task.sleep(for: settle)
    }
    func recoverKISS(band: Int) async throws {
        recovering = true; defer { recovering = false }
        _ = try await pauseKISS()
        try await resumeKISS(band: band)
    }
    func restore(_ settings: PacketRadioSettings, changedBand: Int) async throws {
        recovering = true; defer { recovering = false }
        _ = try await pauseKISS()
        let current = try await readSettings()
        guard current.model == settings.model, current.firmware == settings.firmware,
              let original = settings.bands.first(where: { $0.band == changedBand }),
              let actualBand = current.bands.first(where: { $0.band == changedBand }),
              original.source == 0 || original.canSwitchToVFO,
              actualBand.source == 0 || actualBand.source == original.source else {
            throw APRSOperationError.invalid("Radio identity or frequency source changed. Restore packet mode on the handheld.")
        }
        try await setScalar("AS", settings.bitsPerSecond == 1200 ? 0 : 1)
        if actualBand != original {
            // Never write FQ/MD against a selected memory or Call channel.
            // Restore the hidden VFO first, then the original source selection.
            try await setBand("VM", band: changedBand, value: 0)
            let frequency = original.source == 0 ? original.frequency : original.vfoFrequency!
            let mode = original.source == 0 ? original.mode : original.vfoMode!
            try await setBand("MD", band: changedBand, value: UInt32(mode))
            try await setBand("FQ", band: changedBand, value: frequency)
            try await setBand("VM", band: changedBand, value: UInt32(original.source))
        }
        try await setScalar("BC", settings.activeBand)
        try await selectDataBand(settings.band)
        let actual = try await readSettings()
        guard actual.sameOperatingSettings(as: settings) else { throw APRSOperationError.invalid("Recovery read-back did not match. Check the handheld.") }
        try await resumeKISS(band: settings.band)
    }
}

/// Excludes KISS frames before accepting bounded ASCII PC-command lines.
private struct BBLinkCommandFramer {
    private var line: [UInt8] = []
    private var frame = false
    private var afterBoundary = false
    private var discarded = false
    mutating func append(_ bytes: [UInt8]) -> [String] {
        var result: [String] = []
        for byte in bytes {
            if byte == 0xC0 { line = []; discarded = false; frame = false; afterBoundary = true; continue }
            if afterBoundary { afterBoundary = false; if byte & 0x0F == 0 || byte < 32 || byte >= 127 { frame = true } }
            if frame { continue }
            if byte == 13 || byte == 10 {
                if !discarded, !line.isEmpty { result.append(String(decoding: line, as: UTF8.self)) }
                line = []; discarded = false
            } else if (32...126).contains(byte), !discarded {
                line.append(byte); if line.count > 256 { line = []; discarded = true }
            } else { discarded = true }
        }
        return result
    }
}
