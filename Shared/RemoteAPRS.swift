import Foundation

struct RemoteAPRSStation: Codable, Identifiable, Sendable {
    let id: String
    let source: String
    let heardAt: Date
    let latitude: Double?
    let longitude: Double?
    let positionAt: Date?
    let detail: String
    let weather: String
    var valid: Bool {
        id.utf8.count <= 80 && source.utf8.count <= 40 && detail.utf8.count <= 256 && weather.utf8.count <= 160
            && heardAt.timeIntervalSince1970.isFinite
            && (positionAt?.timeIntervalSince1970.isFinite ?? true)
            && ((latitude == nil && longitude == nil) || RemoteBeaconDraft.validPosition(latitude, longitude))
    }
}

struct RemoteAPRSPacket: Codable, Identifiable, Sendable {
    let id: UUID
    let time: Date
    let source: String
    let line: String
    let message: String?
    var valid: Bool {
        time.timeIntervalSince1970.isFinite && source.utf8.count <= 40 && line.utf8.count <= 512
            && (message?.utf8.count ?? 0) <= 256
    }
}

/// Bounded snapshots are sent only while the APRS tab is visible, at most twice a second.
struct RemoteAPRSState: Codable, Sendable {
    let revision: Int
    let receiver: String
    let status: String
    let connected: Bool
    let callsign: String
    let path: String
    let beaconBlocker: String?
    let stations: [RemoteAPRSStation]
    let packets: [RemoteAPRSPacket]
    var service: RemoteAPRSServiceState? = nil
    var valid: Bool {
        receiver.utf8.count <= 256 && status.utf8.count <= 512 && callsign.utf8.count <= 40 && path.utf8.count <= 160
            && (beaconBlocker?.utf8.count ?? 0) <= 512 && stations.count <= 80 && packets.count <= 60
            && stations.allSatisfy(\.valid) && packets.allSatisfy(\.valid)
            && Set(stations.map(\.id)).count == stations.count && Set(packets.map(\.id)).count == packets.count
            && (service?.valid ?? true)
    }
}

struct RemoteAPRSServiceState: Codable, Sendable {
    let running: Bool
    let canStart: Bool
    let canStop: Bool
    let portName: String
    let startBlocker: String?
    let transmitEnabled: Bool
    var valid: Bool { portName.utf8.count <= 256 && (startBlocker?.utf8.count ?? 0) <= 512 }
}

struct RemoteBeaconDraft: Codable, Sendable {
    let id: UUID
    let latitude: Double
    let longitude: Double
    let symbol: String
    let comment: String
    let positionDescription: String
    static func validPosition(_ latitude: Double?, _ longitude: Double?) -> Bool {
        guard let latitude, let longitude else { return false }
        return latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
    var valid: Bool {
        Self.validPosition(latitude, longitude) && ["-", ">", "["].contains(symbol)
            && comment.utf8.count <= 43 && comment.utf8.allSatisfy { (32...126).contains($0) }
            && positionDescription.utf8.count <= 160
    }
}

struct RemoteBeaconPreview: Codable, Identifiable, Sendable {
    let id: UUID // Request identity, preserved through the result.
    let token: UUID
    let tnc2: String
    let expiresAt: Date
    let positionDescription: String
    var valid: Bool {
        tnc2.utf8.count <= 512 && expiresAt.timeIntervalSince1970.isFinite && positionDescription.utf8.count <= 160
    }
}

struct RemoteBeaconResult: Codable, Sendable {
    let id: UUID
    let message: String
}

/// Approvals belong to one peer and one radio/settings generation. Consume before
/// handing data to a TNC: retries, disconnects and late confirmations cannot resend.
struct RemoteBeaconApprovals {
    struct Entry {
        let request: UUID
        let token: UUID
        let context: UUID
        let expiresAt: Date
    }
    private var entries: [UUID: Entry] = [:]
    mutating func prepare(owner: UUID, request: UUID, context: UUID, now: Date = .now) -> Entry {
        let entry = Entry(request: request, token: UUID(), context: context, expiresAt: now.addingTimeInterval(60))
        entries[owner] = entry
        return entry
    }
    mutating func consume(owner: UUID, token: UUID, context: UUID, now: Date = .now) -> Entry? {
        guard let entry = entries[owner], entry.token == token else { return nil }
        entries[owner] = nil
        guard entry.context == context, now < entry.expiresAt else { return nil }
        return entry
    }
    mutating func remove(_ owner: UUID) { entries[owner] = nil }
    mutating func clear() { entries.removeAll() }
}
