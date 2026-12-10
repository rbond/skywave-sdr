import Combine
import Foundation

/// An outgoing RF attempt. A completed host write does not confirm TNC acceptance,
/// an over-the-air transmission, or reception by another station.
struct APRSSentBeaconRecord: Codable, Equatable, Identifiable, Sendable {
    enum Origin: String, Codable, CaseIterable, Sendable {
        case manual, fixed, movement
        var label: String {
            switch self {
            case .manual: "Beacon Now"
            case .fixed: "Fixed-position schedule"
            case .movement: "Movement session"
            }
        }
    }
    enum Status: String, Codable, CaseIterable, Sendable {
        case submitting, submitted, cancelled, failed, uncertain
        var label: String {
            switch self {
            case .submitting: "Submitting to TNC"
            case .submitted: "Handed to TNC"
            case .cancelled: "Cancelled before submission"
            case .failed: "Not submitted"
            case .uncertain: "Submission uncertain"
            }
        }
    }
    enum PositionSource: String, Codable, Sendable {
        case manual, device, radio
        var label: String {
            switch self {
            case .manual: "Entered coordinates"
            case .device: "Device location at submission"
            case .radio: "Radio GPS snapshot at submission"
            }
        }
        init(_ value: APRSPositionSource?) {
            switch value { case .device: self = .device; case .radio: self = .radio; default: self = .manual }
        }
    }
    let id: UUID
    let source: String
    let sourceOwnerKey: String
    let route: APRSTransmitRoute?
    let routeLabel: String
    let position: APRSPosition
    let path: [String]
    let symbol: String
    let comment: String
    let tnc2: String
    let createdAt: Date
    var updatedAt: Date
    let origin: Origin
    let positionSource: PositionSource
    var status: Status
    var detail: String?

    var valid: Bool {
        guard (try? APRSAddress(source).text) == source, position.valid,
              !sourceOwnerKey.isEmpty, sourceOwnerKey.utf8.count <= 256,
              !routeLabel.isEmpty, routeLabel.utf8.count <= 160,
              createdAt.timeIntervalSince1970.isFinite, updatedAt.timeIntervalSince1970.isFinite,
              updatedAt >= createdAt, (detail?.utf8.count ?? 0) <= 1_000,
              tnc2.utf8.count <= 512, tnc2.utf8.allSatisfy({ (32...126).contains($0) }),
              comment.utf8.count <= 43, comment.utf8.allSatisfy({ (32...126).contains($0) }),
              let packet = APRSPacket(tnc2: tnc2, time: createdAt), packet.source == source,
              packet.destination == "APRS", packet.path == path, packet.position == position,
              packet.symbol == symbol, ["=", "!"].contains(String(packet.body.prefix(1))),
              String(packet.body.dropFirst(20)) == comment,
              let addresses = try? APRSOutboundPacket.route(path.joined(separator: ",")),
              addresses.map(\.text) == path else { return false }
        if let route {
            guard route.valid, route.via.kind != .aprsIS,
                  (try? APRSAddress(route.callsign).text) == source,
                  (try? APRSOutboundPacket.route(route.path).map(\.text)) == path else { return false }
        }
        return true
    }
}

private struct APRSSentBeaconArchive: Codable {
    let version: Int
    let records: [APRSSentBeaconRecord]
}

@MainActor final class APRSSentBeaconHistoryStore: ObservableObject {
    static let maximumRecords = 500
    static let maximumArchiveBytes = 2_000_000
    let namespace: String
    @Published private(set) var records: [APRSSentBeaconRecord] = []
    @Published private(set) var storageError: String?
    @Published private(set) var needsReset = false
    var isPersistent: Bool { preferences != nil && writable && storageError == nil }
    var canClear: Bool { !records.contains { $0.status == .submitting } }
    var callsigns: [String] { Array(Set(records.map(\.source))).sorted() }
    private let preferences: UserDefaults?
    private let key: String
    private let now: () -> Date
    private var writable = true

    init(preferences: UserDefaults? = .standard, namespace: String, now: @escaping () -> Date = Date.init) {
        self.preferences = preferences; self.namespace = namespace; self.now = now
        key = namespace + ".rfSentBeaconHistory.v1"
        restore()
    }

    @discardableResult func begin(packet: APRSOutboundPacket, origin: APRSSentBeaconRecord.Origin,
        positionSource: APRSPositionSource? = nil, routeLabel: String, route: APRSTransmitRoute? = nil) throws -> UUID {
        let date = now()
        guard records.filter({ $0.status == .submitting }).count < Self.maximumRecords,
              let decoded = APRSPacket(tnc2: packet.tnc2, time: date), let position = decoded.position,
              let symbol = decoded.symbol else { throw APRSOperationError.invalid("The outgoing RF beacon could not be recorded.") }
        let record = APRSSentBeaconRecord(id: UUID(), source: packet.source.text, sourceOwnerKey: namespace,
            route: route, routeLabel: routeLabel, position: position, path: packet.path.map(\.text),
            symbol: symbol, comment: String(packet.body.dropFirst(20)), tnc2: packet.tnc2,
            createdAt: date, updatedAt: date, origin: origin, positionSource: .init(positionSource),
            status: .submitting, detail: nil)
        guard record.valid else { throw APRSOperationError.invalid("The outgoing RF beacon or route could not be recorded.") }
        records.insert(record, at: 0); persist()
        return record.id
    }

    func finish(_ id: UUID, status: APRSSentBeaconRecord.Status, detail: String? = nil) {
        guard status != .submitting, let index = records.firstIndex(where: { $0.id == id }),
              records[index].status == .submitting else { return }
        records[index].status = status
        let date = now()
        records[index].updatedAt = date.timeIntervalSince1970.isFinite ? max(date, records[index].createdAt) : records[index].createdAt
        records[index].detail = detail.map { Self.bounded($0, bytes: 1_000) }
        persist()
    }

    /// Stop cannot recall a host write already started. Late callbacks cannot
    /// turn an uncertain attempt into a confirmed delivery or trigger replay.
    func interruptPending(_ detail: String) {
        for id in records.filter({ $0.status == .submitting }).map(\.id) { finish(id, status: .uncertain, detail: detail) }
    }
    func clear() throws {
        guard canClear else { throw APRSOperationError.invalid("Wait for the current beacon attempt to finish before clearing sent history.") }
        records = []; writable = true; needsReset = false; persist()
    }
    func replaceUnreadableHistory() throws {
        guard canClear else { throw APRSOperationError.invalid("Wait for the current beacon attempt to finish before replacing sent history.") }
        guard needsReset else { return }
        writable = true; needsReset = false; persist()
    }
    func filtered(callsign: String? = nil) -> [APRSSentBeaconRecord] {
        guard let callsign, !callsign.isEmpty else { return records }
        return records.filter { $0.source == callsign }
    }
    static func trailSegments(_ records: [APRSSentBeaconRecord]) -> [[APRSSentBeaconRecord]] {
        var result: [[APRSSentBeaconRecord]] = []
        let keys = Set(records.filter { $0.status == .submitted }.map { $0.sourceOwnerKey + "|" + $0.source })
        for key in keys.sorted() {
            let points = records.filter { $0.status == .submitted && $0.sourceOwnerKey + "|" + $0.source == key }
                .sorted { $0.updatedAt < $1.updatedAt }
            var segment: [APRSSentBeaconRecord] = []
            for point in points {
                if let last = segment.last, point.updatedAt.timeIntervalSince(last.updatedAt) > 3_600 {
                    result.append(segment); segment = []
                }
                segment.append(point)
            }
            if !segment.isEmpty { result.append(segment) }
        }
        return result
    }
    static func csv(_ records: [APRSSentBeaconRecord]) -> String {
        func field(_ text: String, numeric: Bool = false) -> String {
            let unsafe = ["=", "+", "-", "@"].contains(String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)))
                || ["\t", "\r"].contains(String(text.prefix(1)))
            let value = !numeric && unsafe ? "'" + text : text
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let date = ISO8601DateFormatter()
        return "Callsign,Attempt UTC,Updated UTC,Mode,Status,Latitude,Longitude,Symbol,Comment,Path,Source owner,Transport,Position source,Detail,TNC2\n"
            + records.reversed().map { r in
                let values = [r.source, date.string(from: r.createdAt), date.string(from: r.updatedAt), r.origin.label,
                    r.status.label, String(r.position.latitude), String(r.position.longitude), r.symbol, r.comment,
                    r.path.joined(separator: ","), r.sourceOwnerKey, r.routeLabel, r.positionSource.label, r.detail ?? "", r.tnc2]
                return values.enumerated().map { field($0.element, numeric: $0.offset == 5 || $0.offset == 6) }.joined(separator: ",")
            }.joined(separator: "\n") + "\n"
    }
    static func tnc2(_ records: [APRSSentBeaconRecord]) -> String {
        let lines = records.reversed().filter { $0.status == .submitted }.map(\.tnc2)
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }
    static func gpx(_ records: [APRSSentBeaconRecord]) -> String {
        func xml(_ text: String) -> String {
            let valid = String(String.UnicodeScalarView(text.unicodeScalars.filter {
                [9, 10, 13].contains($0.value) || (0x20...0xD7FF).contains($0.value)
                    || (0xE000...0xFFFD).contains($0.value) || (0x10000...0x10FFFF).contains($0.value)
            }))
            return valid.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&apos;")
        }
        let date = ISO8601DateFormatter()
        let tracks = trailSegments(records).map { segment in
            let points = segment.map { r in
                "<trkpt lat=\"\(r.position.latitude)\" lon=\"\(r.position.longitude)\"><time>\(date.string(from: r.updatedAt))</time><name>\(xml(r.source))</name><desc>Handed to TNC; RF transmission and reception unconfirmed. \(xml(r.routeLabel)): \(xml(r.comment))</desc></trkpt>"
            }.joined(separator: "\n")
            return "<trk><name>\(xml(segment.first?.source ?? "Skywave")) outgoing RF positions</name><trkseg>\n\(points)\n</trkseg></trk>"
        }.joined(separator: "\n")
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Skywave SDR\" xmlns=\"http://www.topografix.com/GPX/1/1\"><metadata><name>Skywave outgoing RF positions</name><desc>Local host handoffs to TNC only. RF transmission, reception and the path between reports are unconfirmed.</desc></metadata>\n\(tracks)\n</gpx>\n"
    }
    private func restore() {
        guard let data = preferences?.data(forKey: key) else { return }
        guard data.count <= Self.maximumArchiveBytes,
              let archive = try? JSONDecoder().decode(APRSSentBeaconArchive.self, from: data), archive.version == 1,
              archive.records.count <= Self.maximumRecords, archive.records.allSatisfy({ $0.valid && $0.sourceOwnerKey == namespace }),
              Set(archive.records.map(\.id)).count == archive.records.count else {
            writable = false; needsReset = true
            storageError = "Saved sent RF beacon history could not be read and has been preserved. New attempts stay temporary until you replace the unreadable archive."
            return
        }
        records = archive.records.sorted { $0.createdAt > $1.createdAt }
        let interrupted = records.filter { $0.status == .submitting }.map(\.id)
        for id in interrupted { finish(id, status: .uncertain, detail: "Skywave ended during submission. The frame may have reached the TNC; it will not be replayed.") }
    }
    private func persist() {
        do {
            // Evict completed oldest attempts first, retaining live completion IDs.
            while records.count > Self.maximumRecords {
                guard let index = records.lastIndex(where: { $0.status != .submitting }) else { break }
                records.remove(at: index)
            }
            var data = try JSONEncoder().encode(APRSSentBeaconArchive(version: 1, records: records))
            while data.count > Self.maximumArchiveBytes, let index = records.lastIndex(where: { $0.status != .submitting }) {
                records.remove(at: index); data = try JSONEncoder().encode(APRSSentBeaconArchive(version: 1, records: records))
            }
            guard writable else { return }
            guard records.count <= Self.maximumRecords, data.count <= Self.maximumArchiveBytes,
                  records.allSatisfy(\.valid) else { throw APRSOperationError.invalid("The outgoing RF beacon archive exceeded its storage bound.") }
            preferences?.set(data, forKey: key); storageError = nil
        } catch { storageError = "Sent RF beacon history could not be saved: \(error.localizedDescription)" }
    }
    private static func bounded(_ text: String, bytes: Int) -> String {
        var result = ""
        for character in text {
            guard result.utf8.count + String(character).utf8.count <= bytes else { break }
            result.append(character)
        }
        return result
    }
}
