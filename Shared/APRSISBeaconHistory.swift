import Combine
import Foundation

/// An outgoing position attempt. None of these states assert reception by a peer.
struct APRSISBeaconRecord: Codable, Equatable, Identifiable, Sendable {
    enum Origin: String, Codable, CaseIterable, Sendable {
        case manual, automatic, legacy
        var label: String {
            switch self {
            case .manual: "Beacon Now"
            case .automatic: "Automatic session"
            case .legacy: "Earlier submitted position"
            }
        }
    }
    enum Status: String, Codable, CaseIterable, Sendable {
        case submitting, submitted, failed, cancelled, uncertain
        var label: String {
            switch self {
            case .submitting: "Submitting"
            case .submitted: "Submitted to APRS-IS"
            case .failed: "Not submitted"
            case .cancelled: "Cancelled before submission"
            case .uncertain: "Submission uncertain"
            }
        }
    }
    enum PositionSource: String, Codable, Sendable {
        case manual, device, radio, legacy
        var label: String {
            switch self {
            case .manual: "Entered coordinates"
            case .device: "Device location at submission"
            case .radio: "Radio GPS snapshot at submission"
            case .legacy: "Earlier position; source not retained"
            }
        }
        init(_ source: APRSPositionSource?) {
            switch source {
            case .manual: self = .manual
            case .device: self = .device
            case .radio: self = .radio
            case nil: self = .manual
            }
        }
    }

    let id: UUID
    let source: String
    let position: APRSPosition
    let symbol: String
    /// Older marker archives did not retain the packet or comment.
    let comment: String?
    let tnc2: String?
    let createdAt: Date
    var updatedAt: Date
    let origin: Origin
    let positionSource: PositionSource
    var status: Status
    var detail: String?

    var valid: Bool {
        guard (try? APRSISCallsign.normalized(source)) == source,
              position.valid, APRSPacket.validSymbol(symbol),
              createdAt.timeIntervalSince1970.isFinite, updatedAt.timeIntervalSince1970.isFinite,
              updatedAt >= createdAt, (detail?.utf8.count ?? 0) <= 1_000 else { return false }
        if origin == .legacy {
            return status == .submitted && positionSource == .legacy && comment == nil && tnc2 == nil
        }
        guard let tnc2, let comment, tnc2.utf8.count + 2 <= 512,
              tnc2.utf8.allSatisfy({ (32...126).contains($0) }),
              comment.utf8.count <= 43, comment.utf8.allSatisfy({ (32...126).contains($0) }),
              let packet = APRSPacket(tnc2: tnc2, time: createdAt),
              packet.source == source, packet.destination == "APRS", packet.path == ["TCPIP*"],
              packet.position == position, packet.symbol == symbol,
              ["=", "!"].contains(String(packet.body.prefix(1))),
              String(packet.body.dropFirst(20)) == comment else { return false }
        return positionSource != .legacy
    }
}

private struct APRSISBeaconHistoryArchive: Codable {
    let version: Int
    let records: [APRSISBeaconRecord]
}

/// This archive is independent of received packets, radio histories and message outboxes.
/// An interrupted write is retained as uncertain and is never replayed.
@MainActor final class APRSISBeaconHistoryStore: ObservableObject {
    static let maximumRecords = 500
    static let maximumArchiveBytes = 2_000_000
    @Published private(set) var records: [APRSISBeaconRecord] = []
    @Published private(set) var storageError: String?
    @Published private(set) var needsReset = false
    var onClear: (() -> Void)?
    var canClear: Bool { !records.contains { $0.status == .submitting } }
    var callsigns: [String] { Array(Set(records.map(\.source))).sorted() }

    private let preferences: UserDefaults
    private let key: String
    private let migrationKey: String
    private let now: () -> Date
    private var writable = true
    private var archiveWasAbsent: Bool

    init(preferences: UserDefaults, namespace: String, now: @escaping () -> Date = Date.init) {
        self.preferences = preferences; self.now = now
        key = namespace + ".sentBeaconHistory.v1"
        migrationKey = namespace + ".sentBeaconHistory.migratedMarkers.v1"
        archiveWasAbsent = preferences.data(forKey: key) == nil
        restore()
    }

    @discardableResult
    func begin(packet: APRSISOutboundPacket, origin: APRSISBeaconRecord.Origin,
               positionSource: APRSPositionSource? = nil) throws -> UUID {
        let date = now()
        guard origin != .legacy, packet.kind == .beacon,
              date.timeIntervalSince1970.isFinite,
              let decoded = APRSPacket(tnc2: packet.tnc2, time: date),
              let position = decoded.position, let symbol = decoded.symbol else {
            throw APRSOperationError.invalid("Only a valid outgoing APRS-IS position beacon can enter sent history.")
        }
        let record = APRSISBeaconRecord(id: UUID(), source: packet.source, position: position, symbol: symbol,
            comment: String(packet.body.dropFirst(20)), tnc2: packet.tnc2, createdAt: date, updatedAt: date,
            origin: origin, positionSource: .init(positionSource), status: .submitting, detail: nil)
        guard record.valid else { throw APRSOperationError.invalid("The outgoing beacon could not be recorded.") }
        records.insert(record, at: 0)
        records = Array(records.prefix(Self.maximumRecords))
        persist()
        return record.id
    }

    func finish(_ id: UUID, status: APRSISBeaconRecord.Status, detail: String? = nil) {
        guard status != .submitting, let index = records.firstIndex(where: { $0.id == id }),
              records[index].status == .submitting else { return }
        records[index].status = status
        let date = now()
        records[index].updatedAt = date.timeIntervalSince1970.isFinite ? max(date, records[index].createdAt) : records[index].createdAt
        records[index].detail = detail.map { Self.bounded($0, bytes: 1_000) }
        persist()
    }

    func fail(_ id: UUID, error: Error) {
        let state: APRSISBeaconRecord.Status
        switch error as? APRSISTransmitError {
        case .cancelledBeforeSubmission, .expiredBeforeSubmission: state = .cancelled
        case .submissionUncertain: state = .uncertain
        case .notAuthorized, .staleConnection, .sourceMismatch, .queueFull, .unsupported, .invalidPacket: state = .failed
        case nil: state = .uncertain
        }
        finish(id, status: state, detail: error.localizedDescription)
    }

    /// Import only when the newer archive has never existed. A cleared archive stays empty.
    func migrateLegacy(_ markers: [APRSSubmittedBeacon]) {
        guard writable, archiveWasAbsent, !preferences.bool(forKey: migrationKey) else { return }
        let imported = markers.filter(\.valid).map {
            APRSISBeaconRecord(id: UUID(), source: $0.source, position: $0.position, symbol: $0.symbol,
                comment: nil, tnc2: nil, createdAt: $0.submittedAt, updatedAt: $0.submittedAt,
                origin: .legacy, positionSource: .legacy, status: .submitted,
                detail: "Imported earlier submitted position. Its complete packet and comment were not retained.")
        }
        let represented = Set(records.map { "\($0.source)|\($0.updatedAt.timeIntervalSince1970)" })
        records += imported.filter { !represented.contains("\($0.source)|\($0.updatedAt.timeIntervalSince1970)") }
        records.sort { $0.createdAt > $1.createdAt }
        records = Array(records.prefix(Self.maximumRecords))
        preferences.set(true, forKey: migrationKey)
        archiveWasAbsent = false
        persist()
    }

    func clear() throws {
        guard canClear else { throw APRSOperationError.invalid("Wait for the current beacon attempt to finish before clearing sent history.") }
        records = []; writable = true; needsReset = false; archiveWasAbsent = false
        preferences.set(true, forKey: migrationKey)
        persist()
        onClear?()
    }

    /// Replace unreadable bytes only after the user confirms; keep observations made since opening.
    func replaceUnreadableHistory() throws {
        guard canClear else { throw APRSOperationError.invalid("Wait for the current beacon attempt to finish before replacing sent history.") }
        guard needsReset else { return }
        writable = true; needsReset = false; archiveWasAbsent = false
        preferences.set(true, forKey: migrationKey)
        persist()
    }

    func filtered(callsign: String? = nil) -> [APRSISBeaconRecord] {
        guard let callsign, !callsign.isEmpty else { return records }
        return records.filter { $0.source == callsign }
    }

    /// Only successful submissions form a trail. Long gaps start another segment.
    static func trailSegments(_ records: [APRSISBeaconRecord]) -> [[APRSISBeaconRecord]] {
        var segments: [[APRSISBeaconRecord]] = []
        for call in Set(records.filter { $0.status == .submitted }.map(\.source)).sorted() {
            let points = records.filter { $0.status == .submitted && $0.source == call }
                .sorted { $0.updatedAt < $1.updatedAt }
            var current: [APRSISBeaconRecord] = []
            for point in points {
                if let last = current.last, point.updatedAt.timeIntervalSince(last.updatedAt) > 3_600 {
                    segments.append(current); current = []
                }
                current.append(point)
            }
            if !current.isEmpty { segments.append(current) }
        }
        return segments
    }

    static func csv(_ records: [APRSISBeaconRecord]) -> String {
        func field(_ text: String, protectFormula: Bool = true) -> String {
            let unsafe = ["=", "+", "-", "@", "\t", "\r"].contains(String(text.prefix(1)))
            let value = protectFormula && unsafe ? "'" + text : text
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let formatter = ISO8601DateFormatter()
        let header = "Callsign,Attempt UTC,Updated UTC,Mode,Status,Latitude,Longitude,Symbol,Comment,Position source,Detail,TNC2\n"
        return header + records.reversed().map { record in
            let values = [record.source, formatter.string(from: record.createdAt), formatter.string(from: record.updatedAt),
                record.origin.label, record.status.label, String(record.position.latitude), String(record.position.longitude),
                record.symbol, record.comment ?? "", record.positionSource.label, record.detail ?? "", record.tnc2 ?? ""]
            return values.enumerated().map { field($0.element, protectFormula: $0.offset != 5 && $0.offset != 6) }.joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }

    /// No failed, uncertain or legacy-incomplete packet is offered as a sent TNC2 frame.
    static func tnc2(_ records: [APRSISBeaconRecord]) -> String {
        let lines = records.reversed().filter { $0.status == .submitted }.compactMap(\.tnc2)
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    static func gpx(_ records: [APRSISBeaconRecord]) -> String {
        func xml(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&apos;")
        }
        let formatter = ISO8601DateFormatter()
        let tracks = trailSegments(records).map { segment in
            let points = segment.map { record in
                "<trkpt lat=\"\(record.position.latitude)\" lon=\"\(record.position.longitude)\"><time>\(formatter.string(from: record.updatedAt))</time><name>\(xml(record.source))</name><desc>Submitted via APRS-IS; reception not confirmed. \(xml(record.comment ?? "Complete packet was not retained."))</desc></trkpt>"
            }.joined(separator: "\n")
            return "<trk><name>\(xml(segment.first?.source ?? "Skywave")) outgoing APRS-IS positions</name><trkseg>\n\(points)\n</trkseg></trk>"
        }.joined(separator: "\n")
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Skywave SDR\" xmlns=\"http://www.topografix.com/GPX/1/1\"><metadata><name>Skywave outgoing APRS-IS positions</name><desc>Successful local submissions. Reception and the path between reports are not confirmed.</desc></metadata>\n\(tracks)\n</gpx>\n"
    }

    private func restore() {
        guard let data = preferences.data(forKey: key) else { return }
        guard data.count <= Self.maximumArchiveBytes,
              let archive = try? JSONDecoder().decode(APRSISBeaconHistoryArchive.self, from: data),
              archive.version == 1, archive.records.count <= Self.maximumRecords,
              archive.records.allSatisfy(\.valid), Set(archive.records.map(\.id)).count == archive.records.count else {
            writable = false; needsReset = true
            storageError = "Saved sent-beacon history could not be read. It has been preserved. New attempts remain temporary until you replace the unreadable history."
            return
        }
        records = archive.records.sorted { $0.createdAt > $1.createdAt }
        var interrupted = false
        for index in records.indices where records[index].status == .submitting {
            records[index].status = .uncertain
            records[index].detail = "Skywave ended while this beacon was being submitted. It may have reached APRS-IS; it will not be sent again automatically."
            interrupted = true
        }
        if interrupted { persist() }
    }

    private func persist() {
        guard writable else { return }
        do {
            let data = try JSONEncoder().encode(APRSISBeaconHistoryArchive(version: 1, records: records))
            guard records.allSatisfy(\.valid), data.count <= Self.maximumArchiveBytes else {
                throw APRSOperationError.invalid("Sent-beacon history exceeded its storage bound.")
            }
            preferences.set(data, forKey: key)
            storageError = nil
        } catch { storageError = "Sent-beacon history could not be saved: \(error.localizedDescription)" }
    }

    private static func bounded(_ text: String, bytes: Int) -> String {
        var output = ""
        for character in text {
            guard output.utf8.count + String(character).utf8.count <= bytes else { break }
            output.append(character)
        }
        return output
    }
}
