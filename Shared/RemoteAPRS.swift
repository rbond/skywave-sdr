import Foundation

/// Optional read-only telemetry. Each row is a historical read, never a command
/// target or an assertion that both bands are independently available.
struct RemoteKenwoodBandStatus: Codable, Equatable, Identifiable, Sendable {
    let band: Int
    let frequency: UInt32?
    let mode: Int?
    let memoryMode: Int?
    let squelch: Int?
    let power: Int?
    let readAt: Date
    let isDataBand: Bool
    var memoryChannel: Int? = nil
    var configuration: String? = nil
    var id: Int { band }
    var title: String { "Band \(band == 0 ? "A" : "B")\(isDataBand ? " · Last-read data band" : "")" }
    var detail: String {
        let frequency = frequency.map { String(format: "%.6f MHz", Double($0) / 1_000_000) } ?? "Frequency unknown"
        let modes = [0: "FM", 1: "DV", 2: "AM", 3: "LSB", 4: "USB", 5: "CW", 6: "NFM", 7: "DR", 8: "Wide FM", 9: "Reverse CW"]
        let sources = [0: "VFO", 1: memoryChannel.map { String(format: "Memory %03d", $0) } ?? "Memory", 2: "Call", 3: "DV"]
        let powers = [0: "High", 1: "Medium", 2: "Low", 3: "Economic Low"]
        return [frequency, mode.flatMap { modes[$0] } ?? "Mode unknown",
                memoryMode.flatMap { sources[$0] } ?? "Source unknown",
                squelch.map { "Squelch \($0)" } ?? "Squelch unknown",
                "Configured TX power: " + (power.flatMap { powers[$0] } ?? "unknown")].joined(separator: " · ")
    }
    var valid: Bool {
        (0...1).contains(band) && readAt.timeIntervalSince1970.isFinite
            && (memoryChannel.map { (0...999).contains($0) } ?? true) && (configuration?.utf8.count ?? 0) <= 1200
            && (frequency.map { (100_000...524_000_000).contains($0) } ?? true)
            && (mode.map { (0...9).contains($0) } ?? true)
            && (memoryMode.map { (0...3).contains($0) } ?? true)
            && (squelch.map { (0...5).contains($0) } ?? true)
            && (power.map { (0...3).contains($0) } ?? true)
    }
    static func validRows(_ rows: [Self]?) -> Bool {
        guard let rows else { return true }
        return rows.count <= 2 && rows.allSatisfy(\.valid)
            && Set(rows.map(\.band)).count == rows.count && rows.filter(\.isDataBand).count <= 1
    }
}

/// Immutable radio settings verified on the current packet transport.
struct RemoteAPRSPacketConnection: Codable, Equatable, Sendable {
    let id: UUID
    let band: Int
    let frequency: UInt32
    let bitsPerSecond: Int
    let power: Int?
    let verifiedAt: Date
    let kiss: Bool
    var summary: String {
        let level = power.flatMap { [0: "High", 1: "Medium", 2: "Low", 3: "Economic Low"][$0] } ?? "unknown"
        return "Band \(band == 0 ? "A" : "B") · \(kiss ? "KISS" : "APRS output") · "
            + String(format: "%.6f MHz", Double(frequency) / 1_000_000)
            + " · \(bitsPerSecond) bps · TX \(level)"
    }
    var valid: Bool {
        (0...1).contains(band) && (100_000...524_000_000).contains(frequency)
            && [1200, 9600].contains(bitsPerSecond) && (power.map { (0...3).contains($0) } ?? true)
            && verifiedAt.timeIntervalSince1970.isFinite
    }
}

struct RemoteAPRSTrailPoint: Codable, Sendable {
    let latitude: Double
    let longitude: Double
    let time: Date
    var valid: Bool { RemoteBeaconDraft.validPosition(latitude, longitude) && time.timeIntervalSince1970.isFinite }
}

struct RemoteAPRSStation: Codable, Identifiable, Sendable {
    let id: String
    let source: String
    let heardAt: Date
    let latitude: Double?
    let longitude: Double?
    let positionAt: Date?
    let detail: String
    let weather: String
    var trail: [RemoteAPRSTrailPoint]? = nil
    var reception: APRSReceptionHeader? = nil
    var valid: Bool {
        id.utf8.count <= 80 && source.utf8.count <= 40 && detail.utf8.count <= 256 && weather.utf8.count <= 160
            && heardAt.timeIntervalSince1970.isFinite
            && (positionAt?.timeIntervalSince1970.isFinite ?? true)
            && ((latitude == nil && longitude == nil) || RemoteBeaconDraft.validPosition(latitude, longitude))
            && (trail.map { $0.count <= 8 && $0.allSatisfy(\.valid) } ?? true)
            && (reception.map { $0.valid && $0.outer.source == source } ?? true)
    }
}

struct RemoteAPRSPacket: Codable, Identifiable, Sendable {
    let id: UUID
    let time: Date
    let source: String
    let line: String
    let message: String?
    var reception: APRSReceptionHeader? = nil
    /// Complete relevant body only, never reconstructed from a truncated line.
    var dataBody: String? = nil
    var dataPacket: APRSPacket? {
        guard valid, let body = dataBody, let header = reception,
              let packet = APRSPacket(source: header.outer.source, destination: header.outer.destination,
                path: header.outer.path, body: body, time: time, id: id), APRSReceptionHeader(packet: packet) == header else { return nil }
        return packet
    }
    var valid: Bool {
        time.timeIntervalSince1970.isFinite && source.utf8.count <= 40 && line.utf8.count <= 512
            && (message?.utf8.count ?? 0) <= 256
            && (dataBody?.utf8.count ?? 0) <= 512
            && (reception.map { $0.valid && $0.outer.source == source } ?? true)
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
    var kenwoodBands: [RemoteKenwoodBandStatus]? = nil
    var packetConnection: RemoteAPRSPacketConnection? = nil
    /// Missing means the legacy USB service. Bluetooth relay is read-only.
    var origin: String? = nil
    var packetsPerMinute: Int? = nil
    var valid: Bool {
        receiver.utf8.count <= 256 && status.utf8.count <= 512 && callsign.utf8.count <= 40 && path.utf8.count <= 160
            && (beaconBlocker?.utf8.count ?? 0) <= 512 && stations.count <= 80 && packets.count <= 60
            && stations.allSatisfy(\.valid) && packets.allSatisfy(\.valid)
            && Set(stations.map(\.id)).count == stations.count && Set(packets.map(\.id)).count == packets.count
            && (service?.valid ?? true)
            && RemoteKenwoodBandStatus.validRows(kenwoodBands)
            && (packetConnection?.valid ?? true)
            && (origin == nil || origin == "usb" || origin == "kenwoodBluetooth")
            && (packetsPerMinute.map { (0...6_000).contains($0) } ?? true)
    }
}

extension RemoteAPRSState {
    /// Header/data inspection is optional enrichment. Preserve legacy history/control
    /// fields if a full snapshot would exceed the existing 256 KiB wire budget.
    func boundingReceptionMetadata() -> Self {
        guard stations.contains(where: { $0.reception != nil }) || packets.contains(where: { $0.reception != nil || $0.dataBody != nil }),
              (try? SkywaveRemote.frame(.aprs(self))) == nil else { return self }
        let leanStations = stations.map { item in var copy = item; copy.reception = nil; return copy }
        let leanPackets = packets.map { item in var copy = item; copy.reception = nil; copy.dataBody = nil; return copy }
        return Self(revision: revision, receiver: receiver, status: status, connected: connected,
            callsign: callsign, path: path, beaconBlocker: beaconBlocker, stations: leanStations, packets: leanPackets,
            service: service, kenwoodBands: kenwoodBands, packetConnection: packetConnection,
            origin: origin, packetsPerMinute: packetsPerMinute)
    }
}

struct RemoteAPRSServiceState: Codable, Sendable {
    let running: Bool
    let canStart: Bool
    let canStop: Bool
    let portName: String
    let startBlocker: String?
    let transmitEnabled: Bool
    var configurationHint: String? = nil
    var valid: Bool { portName.utf8.count <= 256 && (startBlocker?.utf8.count ?? 0) <= 512 && (configurationHint?.utf8.count ?? 0) <= 512 }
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
    var packetConnection: RemoteAPRSPacketConnection? = nil
    var valid: Bool {
        tnc2.utf8.count <= 512 && expiresAt.timeIntervalSince1970.isFinite && positionDescription.utf8.count <= 160 && (packetConnection?.valid ?? true)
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
