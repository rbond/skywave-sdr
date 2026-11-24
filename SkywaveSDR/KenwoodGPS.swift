import Combine
import Foundation

/// Device-specific, display-only readings. Observing this cache performs no I/O.
@MainActor
final class KenwoodBandMonitor: ObservableObject {
    struct Reading: Equatable, Sendable {
        let bands: [KenwoodBand: KenwoodBandSettings]
        let readAt: Date
        let dataBand: KenwoodBand?
    }
    static let shared = KenwoodBandMonitor()
    @Published private(set) var readings: [String: Reading] = [:]

    func record(_ settings: KenwoodSettings, for portID: String) {
        record(settings.bands, readAt: settings.readAt,
               dataBand: settings.mode == .off ? nil : settings.band, for: portID)
    }

    func record(_ bands: [KenwoodBand: KenwoodBandSettings], readAt: Date,
                dataBand: KenwoodBand?, for portID: String) {
        guard !portID.isEmpty else { return }
        let reading = Reading(bands: bands, readAt: readAt, dataBand: dataBand)
        if readings[portID] != reading { readings[portID] = reading }
    }

    struct Applied {
        let name: String
        let settings: KenwoodSettings
    }
    @Published private var applied: [String: Applied] = [:]
    func markConfiguration(_ name: String, settings: KenwoodSettings, for portID: String) {
        applied[portID] = Applied(name: name, settings: settings)
    }
    func configurationStatus(for portID: String) -> String? {
        guard let value = applied[portID] else { return nil }
        let state: String
        if let reading = readings[portID] {
            state = reading.bands == value.settings.bands ? "bands match last read" : "band settings differ at last read"
        } else { state = "read settings to check current state" }
        return String("Last restored: \(value.name) · \(state)".prefix(300))
    }

    // A session can restore or partially restore settings during cleanup. Its
    // temporary settings must never be presented as the restored configuration.
    func invalidate(_ portID: String) { readings[portID] = nil }
}

@MainActor
final class KenwoodBatteryMonitor: ObservableObject {
    static let shared = KenwoodBatteryMonitor()
    @Published private(set) var readings: [String: KenwoodBatteryReading] = [:]
    func record(_ reading: KenwoodBatteryReading?, for portID: String) {
        guard readings[portID] != reading else { return }
        readings[portID] = reading
    }
}

struct KenwoodGPSFix: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let timestamp: Date
    var latitudeText: String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), latitude) }
    var longitudeText: String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), longitude) }
}

/// Accepts only checksummed, recent receiver fixes, never APRS waypoints or stored positions.
struct KenwoodGPSDecoder {
    private(set) var fix: KenwoodGPSFix?
    private var receivedAt: Date?
    func liveFix(now: Date = Date()) -> KenwoodGPSFix? {
        guard let fix, let receivedAt, now.timeIntervalSince(receivedAt) <= 8,
              (-15...8).contains(now.timeIntervalSince(fix.timestamp)) else { return nil }
        return fix
    }
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    mutating func consume(_ line: String, now: Date = Date()) {
        guard line.first == "$", line.count <= 256,
              let star = line.firstIndex(of: "*"), line.distance(from: star, to: line.endIndex) == 3,
              let checksum = UInt8(line[line.index(after: star)...], radix: 16) else { return }
        let body = line[line.index(after: line.startIndex)..<star]
        guard body.utf8.reduce(UInt8(0), ^) == checksum else { return }
        let fields = body.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard let kind = fields.first, ["GPRMC", "GNRMC", "GPGGA", "GNGGA"].contains(kind) else { return }
        fix = nil
        receivedAt = nil
        let latitude: Double?, longitude: Double?, timestamp: Date?
        if kind.hasSuffix("RMC") {
            guard fields.count >= 10, fields[2] == "A", fields[9].count == 6,
                  fields[9].utf8.allSatisfy({ (48...57).contains($0) }),
                  fields.count <= 12 || fields[12].isEmpty || ["A", "D", "F", "R", "P"].contains(fields[12]) else { return }
            latitude = coordinate(fields[3], hemisphere: fields[4], latitude: true)
            longitude = coordinate(fields[5], hemisphere: fields[6], latitude: false)
            let date = Array(fields[9])
            let year = Int(String(date[4...5]))!
            timestamp = utc(fields[1], year: year + (year < 80 ? 2000 : 1900),
                            month: Int(String(date[2...3]))!, day: Int(String(date[0...1]))!)
        } else {
            guard fields.count >= 8, let quality = Int(fields[6]), [1, 2, 4, 5].contains(quality),
                  let satellites = Int(fields[7]), satellites >= 3 else { return }
            latitude = coordinate(fields[2], hemisphere: fields[3], latitude: true)
            longitude = coordinate(fields[4], hemisphere: fields[5], latitude: false)
            // GGA has UTC time but no date. Choose the nearest UTC day across midnight.
            timestamp = [-1, 0, 1].compactMap { offset -> Date? in
                let date = calendar.date(byAdding: .day, value: offset, to: now)!
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                return utc(fields[1], year: parts.year!, month: parts.month!, day: parts.day!)
            }.min { abs($0.timeIntervalSince(now)) < abs($1.timeIntervalSince(now)) }
        }
        guard let latitude, let longitude, let timestamp,
              (-15...120).contains(now.timeIntervalSince(timestamp)) else { return }
        fix = KenwoodGPSFix(latitude: latitude, longitude: longitude, timestamp: timestamp)
        receivedAt = now
    }

    private func coordinate(_ text: String, hemisphere: String, latitude: Bool) -> Double? {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count), pieces[0].count == (latitude ? 4 : 5),
              pieces.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              (latitude ? ["N", "S"] : ["E", "W"]).contains(hemisphere),
              let degrees = Double(text.prefix(latitude ? 2 : 3)), let minutes = Double(text.dropFirst(latitude ? 2 : 3)),
              minutes < 60, degrees + minutes / 60 <= (latitude ? 90 : 180) else { return nil }
        return (degrees + minutes / 60) * (["S", "W"].contains(hemisphere) ? -1 : 1)
    }

    private func utc(_ text: String, year: Int, month: Int, day: Int) -> Date? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts[0].count == 6,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let digits = Array(parts[0])
        let hour = Int(String(digits[0...1]))!, minute = Int(String(digits[2...3]))!, second = Int(String(digits[4...5]))!
        guard hour < 24, minute < 60, second < 60, (1...12).contains(month), (1...31).contains(day),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)),
              calendar.component(.month, from: date) == month, calendar.component(.day, from: date) == day else { return nil }
        return date.addingTimeInterval(parts.count == 2 ? Double("0." + parts[1]) ?? 0 : 0)
    }
}

struct KenwoodGPSRead: Sendable {
    let settings: KenwoodSettings
    let fix: KenwoodGPSFix?
    let note: String
}

@MainActor
final class KenwoodGPSModel: ObservableObject {
    @Published private(set) var isBusy = false
    @Published private(set) var status = ""
    private var worker: Task<KenwoodGPSRead, Error>?
    private let discover: @Sendable () -> [SerialPacketPort]
    private let connect: @Sendable (SerialPacketPort, Int) throws -> any SerialPacketTransport
    private let timeout: Duration

    init(discover: @escaping @Sendable () -> [SerialPacketPort] = { SerialPacketPort.discover() },
         connect: @escaping @Sendable (SerialPacketPort, Int) throws -> any SerialPacketTransport = { try SerialPacketConnection(port: $0, baud: $1, allowWrites: true) },
         timeout: Duration = .seconds(15)) {
        self.discover = discover; self.connect = connect; self.timeout = timeout
    }
    deinit { worker?.cancel() }
    func cancel() { worker?.cancel() }
    func reset() { if !isBusy { status = "" } }

    func read(portID: String, baud: Int) async -> KenwoodGPSRead? {
        guard !isBusy else { return nil }
        let useID = UUID()
        guard KenwoodUseMonitor.shared.begin(id: useID, portID: portID, owner: .beaconGPS,
                                              stop: { [weak self] in self?.cancel() }) else {
            status = KenwoodUseMonitor.shared.startBlocker(for: portID) ?? "The Kenwood is unavailable."
            return nil
        }
        isBusy = true; status = "Reading radio GPS; Kenwood packet reception pauses briefly…"
        let discover = discover, connect = connect, timeout = timeout
        let task = Task.detached(priority: .utility) {
            guard let port = discover().first(where: { $0.id == portID }), port.supportsKenwoodSetup else {
                throw KenwoodControlError.message("Select a connected TH-D74 USB port to read its GPS.")
            }
            return try await KenwoodControlSession(transport: connect(port, baud)).readGPS(timeout: timeout)
        }
        worker = task
        defer { isBusy = false; worker = nil; KenwoodUseMonitor.shared.end(useID) }
        do {
            let result = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
            status = result.note
            KenwoodBatteryMonitor.shared.record(result.settings.battery, for: portID)
            KenwoodBandMonitor.shared.record(result.settings, for: portID)
            SkywaveLog.event(.receiver, result.fix == nil ? "Kenwood GPS read completed without a fix." : "Kenwood GPS fix read; original radio settings restored.")
            return result
        } catch {
            KenwoodBandMonitor.shared.invalidate(portID)
            status = "\(error.localizedDescription) Beacon coordinates were left unchanged."
            SkywaveLog.failure(.receiver, "Kenwood GPS read failed.", error)
            return nil
        }
    }
}
