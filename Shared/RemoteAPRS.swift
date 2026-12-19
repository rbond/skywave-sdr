import Foundation

/// Model choice is separate from whether its packet connection is running.
enum RemoteAPRSRelaySource: String, Codable, CaseIterable, Identifiable, Sendable {
    case kenwood, radtel, aprsIS
    var id: Self { self }
    var label: String { switch self { case .kenwood: "Kenwood"; case .radtel: "Radtel"; case .aprsIS: "APRS-IS" } }
    static func resolve(_ requested: Self?, macRadtelSelected: Bool) -> Self {
        requested ?? (macRadtelSelected ? .radtel : .kenwood)
    }
}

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
    var receivedVia: APRSReceiveSource? = nil
    var symbol: String? = nil
    var valid: Bool {
        RemoteBeaconDraft.validPosition(latitude, longitude) && time.timeIntervalSince1970.isFinite
            && (symbol.map(APRSPacket.validSymbol) ?? true)
    }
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
    var receivedVia: APRSReceiveSource? = nil
    var lastRFHeardAt: Date? = nil
    var lastInternetHeardAt: Date? = nil
    /// Position provenance is independent of the input of the latest packet.
    var positionReceivedVia: APRSReceiveSource? = nil
    /// Latest position per RF/Internet/unknown bucket survives the shorter trail.
    var positionObservations: [RemoteAPRSTrailPoint]? = nil
    var positionSymbol: String? = nil
    var valid: Bool {
        id.utf8.count <= 80 && source.utf8.count <= 40 && detail.utf8.count <= 256 && weather.utf8.count <= 160
            && (positionSymbol.map(APRSPacket.validSymbol) ?? true)
            && (lastRFHeardAt?.timeIntervalSince1970.isFinite ?? true) && (lastInternetHeardAt?.timeIntervalSince1970.isFinite ?? true)
            && heardAt.timeIntervalSince1970.isFinite
            && (positionAt?.timeIntervalSince1970.isFinite ?? true)
            && ((latitude == nil && longitude == nil) || RemoteBeaconDraft.validPosition(latitude, longitude))
            && (trail.map { $0.count <= 8 && $0.allSatisfy(\.valid) } ?? true)
            && (positionObservations.map { observations in
                observations.count <= 3 && observations.allSatisfy(\.valid)
                    && Set(observations.map { $0.receivedVia.map { $0.isRF ? "rf" : "internet" } ?? "unknown" }).count == observations.count
            } ?? true)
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
    var receivedVia: APRSReceiveSource? = nil
    /// This packet's own position symbol, independent of later station reports.
    /// Optional for existing archives and older paired Macs/phones.
    var reportedSymbol: String? = nil
    var dataPacket: APRSPacket? {
        guard valid, let body = dataBody, let header = reception,
              let packet = APRSPacket(source: header.outer.source, destination: header.outer.destination,
                path: header.outer.path, body: body, time: time, id: id), APRSReceptionHeader(packet: packet) == header else { return nil }
        var result = packet; result.receivedVia = receivedVia; return result
    }
    var valid: Bool {
        time.timeIntervalSince1970.isFinite && source.utf8.count <= 40 && line.utf8.count <= 512
            && (message?.utf8.count ?? 0) <= 256
            && (dataBody?.utf8.count ?? 0) <= 512
            && (reportedSymbol.map(APRSPacket.validSymbol) ?? true)
            && (reception.map { $0.valid && $0.outer.source == source } ?? true)
    }
}

/// Read-only details of the Mac-owned Internet feed. No login credentials,
/// network configuration commands or radio transmit permissions are relayed.
struct RemoteAPRSISState: Codable, Sendable {
    let server: String
    let filter: String
    let loginStatus: String
    var lastLineAt: Date? = nil
    var lastPacketAt: Date? = nil
    /// Optional display-only submission, never included in received station/packet counts.
    var submittedBeacon: APRSSubmittedBeacon? = nil
    /// Includes login and retry. Older Mac relays report only connected.
    var running: Bool? = nil
    var receiveBlocker: String? = nil
    var valid: Bool {
        (submittedBeacon?.valid ?? true) && server.utf8.count <= 256 && filter.utf8.count <= 512 && loginStatus.utf8.count <= 512
            && (receiveBlocker?.utf8.count ?? 0) <= 512
            && (lastLineAt?.timeIntervalSince1970.isFinite ?? true)
            && (lastPacketAt?.timeIntervalSince1970.isFinite ?? true)
    }
}

/// Captured outgoing RF evidence. These fields neither choose a writer nor assert reception.
/// Keep the wire DTO independent of the local history store for older standalone peers.
struct RemoteAPRSSentBeaconRecord: Codable, Identifiable, Sendable {
    let id: UUID
    let sourceOwnerKey: String
    let tnc2: String
    let createdAt: Date
    let updatedAt: Date
    let origin: String
    let positionSource: String
    let status: String
    let detail: String?
    let routeLabel: String
    let route: APRSTransmitRoute?

    var packet: APRSPacket? { APRSPacket(tnc2: tnc2, time: createdAt) }
    var valid: Bool {
        guard !sourceOwnerKey.isEmpty, sourceOwnerKey.utf8.count <= 256,
              tnc2.utf8.count <= 512, tnc2.utf8.allSatisfy({ (32...126).contains($0) }),
              createdAt.timeIntervalSince1970.isFinite, updatedAt.timeIntervalSince1970.isFinite,
              updatedAt >= createdAt, ["manual", "fixed", "movement"].contains(origin),
              ["manual", "device", "radio"].contains(positionSource),
              ["submitting", "submitted", "cancelled", "failed", "uncertain"].contains(status),
              (detail?.utf8.count ?? 0) <= 1_000, !routeLabel.isEmpty, routeLabel.utf8.count <= 160,
              let packet, packet.position != nil, let symbol = packet.symbol,
              APRSPacket.validSymbol(symbol), ["=", "!"].contains(String(packet.body.prefix(1))),
              packet.body.dropFirst(20).utf8.count <= 43,
              (try? APRSAddress(packet.source).text) == packet.source,
              packet.destination == "APRS", (try? APRSOutboundPacket.route(packet.path.joined(separator: ",")).map(\.text)) == packet.path
        else { return false }
        return route.map { $0.valid && $0.via.isRF && (try? APRSAddress($0.callsign).text) == packet.source
            && (try? APRSOutboundPacket.route($0.path).map(\.text)) == packet.path } ?? true
    }
}

struct RemoteAPRSSentBeaconHistory: Codable, Identifiable, Sendable {
    let sourceID: String
    let sourceLabel: String
    let sourceOrigin: String
    let capturedAt: Date
    var records: [RemoteAPRSSentBeaconRecord]
    let totalRecords: Int
    let persistent: Bool
    var id: String { sourceID }
    var valid: Bool {
        !sourceID.isEmpty && sourceID.utf8.count <= 256 && !sourceLabel.isEmpty && sourceLabel.utf8.count <= 160
            && ["usb", "kenwoodBluetooth", "radtel"].contains(sourceOrigin)
            && capturedAt.timeIntervalSince1970.isFinite && records.count <= 30
            && (records.count...500).contains(totalRecords) && records.allSatisfy { $0.valid && $0.sourceOwnerKey == sourceID }
            && Set(records.map(\.id)).count == records.count
            && records.allSatisfy { row in
                guard let kind = row.route?.via.kind else { return true }
                switch sourceOrigin {
                case "usb": return kind == .kenwoodUSB || kind == .usbTNC
                case "kenwoodBluetooth": return kind == .kenwoodBluetooth || kind == .bbLink
                default: return kind == .radtelUSB || kind == .radtelBluetooth
                }
            }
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
    /// Missing means the legacy USB service. Bluetooth beacon/control relay remains read-only.
    var origin: String? = nil
    var packetsPerMinute: Int? = nil
    /// Optional read-only evidence; older peers retain their existing status UI.
    var connectionHealth: APRSConnectionHealth? = nil
    var radtel: RemoteRadtelAPRSState? = nil
    var kenwoodMessages: RemoteAPRSMessageState? = nil
    var internet: RemoteAPRSISState? = nil
    /// Missing means this peer has not supplied captured outgoing RF history.
    var sentBeaconHistory: RemoteAPRSSentBeaconHistory? = nil
    var isInternet: Bool { origin == "aprsIS" }
    var valid: Bool {
        receiver.utf8.count <= 256 && status.utf8.count <= 512 && callsign.utf8.count <= 40 && path.utf8.count <= 160
            && (beaconBlocker?.utf8.count ?? 0) <= 512 && stations.count <= 80 && packets.count <= 60
            && stations.allSatisfy(\.valid) && packets.allSatisfy(\.valid)
            && Set(stations.map(\.id)).count == stations.count && Set(packets.map(\.id)).count == packets.count
            && (service?.valid ?? true)
            && RemoteKenwoodBandStatus.validRows(kenwoodBands)
            && (packetConnection?.valid ?? true)
            && (origin == nil || origin == "usb" || origin == "kenwoodBluetooth" || origin == "radtel" || origin == "aprsIS")
            && (packetsPerMinute.map { (0...6_000).contains($0) } ?? true)
            && (connectionHealth?.valid ?? true)
            && (kenwoodMessages?.valid ?? true) && (kenwoodMessages == nil || radtel == nil)
            && (radtel?.valid ?? true) && ((origin == "radtel") == (radtel != nil))
            && (internet?.valid ?? true) && (isInternet == (internet != nil))
            && (internet?.submittedBeacon.map { $0.source == callsign } ?? true)
            && (sentBeaconHistory.map { $0.valid && $0.sourceOrigin == (origin ?? "usb") && !isInternet } ?? true)
            && (sentBeaconHistory?.records.allSatisfy { record in
                guard let expected = radtel?.radioID, let actual = record.route?.via.radioID else { return true }
                return actual == expected
            } ?? true)
            && (!isInternet || (service == nil && packetConnection == nil && kenwoodBands == nil
                && connectionHealth == nil && radtel == nil && kenwoodMessages == nil && path.isEmpty && beaconBlocker != nil
                && packets.allSatisfy { $0.receivedVia?.isRF != true }
                && stations.allSatisfy { $0.receivedVia?.isRF != true && $0.positionReceivedVia?.isRF != true && $0.lastRFHeardAt == nil
                    && ($0.trail?.allSatisfy { $0.receivedVia?.isRF != true } ?? true)
                    && ($0.positionObservations?.allSatisfy { $0.receivedVia?.isRF != true } ?? true) }))
    }
}

/// Shared conversation payload; Radtel retains its existing wire fields.
struct RemoteAPRSMessageState: Codable, Sendable {
    let context: UUID
    let messageBlocker: String?
    var messages: [APRSMessageRecord]
    let guidance: String
    var valid: Bool {
        guidance.utf8.count <= 1200 && RemoteRadtelAPRSState(context: context, radioID: nil, connectionID: nil,
            setup: APRSSetupSummary(callsign: "", path: "", transport: "", connected: false, transmitAccess: ""),
            messageBlocker: messageBlocker, messages: messages).valid
    }
}

extension RemoteAPRSState {
    /// Objects/items share their reporter's source but do not locate that station.
    func receivedPositionTime(forStation source: String) -> Date? {
        stations.first { $0.id == source && $0.source == source }?.positionAt
    }

    var messageState: RemoteAPRSMessageState? {
        if let radtel {
            return .init(context: radtel.context, messageBlocker: radtel.messageBlocker, messages: radtel.messages,
                guidance: "Enable messages in the Radtel Start review or on the Mac. Configure automatic ACKs on the Mac. Up to four attempts at 0/30/90/210 seconds, within 330 seconds.")
        }
        return kenwoodMessages
    }

    var packetSetupSummary: APRSSetupSummary {
        if isInternet {
            return APRSSetupSummary(callsign: callsign, path: "", transport: "Through Mac → APRS-IS",
                connected: connected, transmitAccess: "Receive only · no radio transmit route")
        }
        if let radtel { return radtel.setup }
        var summary = APRSSetupSummary(callsign: callsign, path: path,
            transport: origin == "kenwoodBluetooth" ? "Through Mac → Kenwood Bluetooth" : "Through Mac → USB radio",
            connected: connected,
            transmitAccess: origin == "kenwoodBluetooth" ? (kenwoodMessages.map { $0.messageBlocker ?? "Reviewed messages through Mac · beacon reviews on Mac" } ?? "Phone relay: receive only")
                : service.map { $0.transmitEnabled ? "Mac KISS transmit enabled" : "Receive only" } ?? "Not reported by Mac")
        if let connection = packetConnection, connection.valid {
            summary.band = connection.band == 0 ? "A" : "B"
            summary.packetMode = connection.kiss ? "KISS · last verified by Mac" : "APRS output · last verified by Mac"
            summary.frequencyHz = UInt64(connection.frequency)
            summary.modem = "\(connection.bitsPerSecond) bps"
            summary.power = connection.power.flatMap { [0: "High", 1: "Medium", 2: "Low", 3: "Economic Low"][$0] }
            summary.readAt = connection.verifiedAt
            summary.settingsSource = origin == "kenwoodBluetooth" ? "Mac Bluetooth Packet Setup read" : "Mac USB verification at Start"
            summary.note = "Reported by the Mac. Use the existing Mac/Packet Setup controls to change settings; this summary does not read, tune or transmit."
        }
        return summary
    }

    /// Header/data inspection is optional enrichment. Preserve legacy history/control
    /// fields if a full snapshot would exceed the existing 256 KiB wire budget.
    func boundingReceptionMetadata() -> Self {
        var bounded = self
        // Outgoing history is optional. Trim it before sacrificing existing received
        // packet, station, setup or control evidence. Preserve the total so an empty
        // bounded capture never claims that the Mac has no history.
        while (try? SkywaveRemote.frame(.aprs(bounded))) == nil,
              let history = bounded.sentBeaconHistory, !history.records.isEmpty {
            bounded.sentBeaconHistory?.records = Array(history.records.prefix(history.records.count / 2))
        }
        if (try? SkywaveRemote.frame(.aprs(bounded))) == nil, bounded.sentBeaconHistory != nil {
            bounded.sentBeaconHistory = nil
        }
        if sentBeaconHistory != nil {
            // Re-enter only after removing this invocation's optional history, or
            // return an already-fitting capture without touching older metadata.
            if (try? SkywaveRemote.frame(.aprs(bounded))) != nil { return bounded }
            return bounded.boundingReceptionMetadata()
        }
        let hasMessageOrigins = (radtel?.messages ?? kenwoodMessages?.messages ?? []).contains {
            $0.receivedVia != nil || $0.deliveryReceivedVia != nil || $0.deliveryReceivedAt != nil
        }
        guard internet?.submittedBeacon != nil || hasMessageOrigins || stations.contains(where: { $0.reception != nil || $0.receivedVia != nil || $0.lastRFHeardAt != nil || $0.lastInternetHeardAt != nil || $0.positionReceivedVia != nil || $0.positionObservations != nil || $0.positionSymbol != nil || $0.trail?.contains(where: { $0.receivedVia != nil || $0.symbol != nil }) == true }) || packets.contains(where: { $0.reception != nil || $0.dataBody != nil || $0.receivedVia != nil || $0.reportedSymbol != nil }),
              (try? SkywaveRemote.frame(.aprs(self))) == nil else { return self }
        let leanStations = stations.map { item in
            var copy = item
            copy.reception = nil; copy.receivedVia = nil; copy.lastRFHeardAt = nil; copy.lastInternetHeardAt = nil
            copy.positionReceivedVia = nil; copy.positionObservations = nil; copy.positionSymbol = nil
            copy.trail = item.trail?.map { point in var lean = point; lean.receivedVia = nil; lean.symbol = nil; return lean }
            return copy
        }
        let leanPackets = packets.map { item in var copy = item; copy.reception = nil; copy.dataBody = nil; copy.receivedVia = nil; copy.reportedSymbol = nil; return copy }
        func leanMessages(_ messages: [APRSMessageRecord]) -> [APRSMessageRecord] {
            messages.map { item in
                var copy = item
                copy.receivedVia = nil; copy.deliveryReceivedVia = nil; copy.deliveryReceivedAt = nil
                return copy
            }
        }
        var leanRadtel = radtel
        if let messages = leanRadtel?.messages { leanRadtel?.messages = leanMessages(messages) }
        var leanKenwoodMessages = kenwoodMessages
        if let messages = leanKenwoodMessages?.messages { leanKenwoodMessages?.messages = leanMessages(messages) }
        var leanInternet = internet
        leanInternet?.submittedBeacon = nil
        return Self(revision: revision, receiver: receiver, status: status, connected: connected,
            callsign: callsign, path: path, beaconBlocker: beaconBlocker, stations: leanStations, packets: leanPackets,
            service: service, kenwoodBands: kenwoodBands, packetConnection: packetConnection,
            origin: origin, packetsPerMinute: packetsPerMinute, connectionHealth: connectionHealth, radtel: leanRadtel, kenwoodMessages: leanKenwoodMessages, internet: leanInternet)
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
    var radtelContext: UUID? = nil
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
    var radtelContext: UUID? = nil
    var route: APRSTransmitRoute? = nil
    var valid: Bool {
        tnc2.utf8.count <= 512 && expiresAt.timeIntervalSince1970.isFinite && positionDescription.utf8.count <= 160 && (packetConnection?.valid ?? true) && (route?.valid ?? true)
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

/// Only exchanged after radtel-aprs-relay-v1 negotiation. All actions bind to
/// the Mac selection, transport generation, station and transmit permissions.
struct RemoteRadtelAPRSState: Codable, Sendable {
    let context: UUID
    let radioID: UUID?
    let connectionID: UUID?
    let setup: APRSSetupSummary
    let messageBlocker: String?
    var messages: [APRSMessageRecord]
    var control: RemoteRadtelControlState? = nil
    var valid: Bool {
        setup.valid && (control?.valid ?? true) && (messageBlocker?.utf8.count ?? 0) <= 512 && messages.count <= 80
            && Set(messages.map(\.id)).count == messages.count
            && messages.allSatisfy { row in
                row.source.utf8.count <= 40 && row.addressee.utf8.count <= 40 && row.text.utf8.count <= 256
                    && (row.identifier?.utf8.count ?? 0) <= 5 && (row.detail?.utf8.count ?? 0) <= 512
                    && row.time.timeIntervalSince1970.isFinite && row.lastHeard.timeIntervalSince1970.isFinite
                    && (row.deliveryReceivedAt?.timeIntervalSince1970.isFinite ?? true)
                    && (0...4).contains(row.attempts) && (0...1_000_000_000).contains(row.copies)
                    && (row.transmitRoute?.valid ?? true)
            }
    }
}
struct RemoteRadtelMessageDraft: Codable, Sendable {
    let id: UUID
    let context: UUID
    let recipient: String
    let text: String
    var valid: Bool { (try? APRSMessageDraft(recipient: recipient, text: text)) != nil }
}
struct RemoteRadtelMessagePreview: Codable, Identifiable, Sendable {
    let id: UUID
    let token: UUID
    let context: UUID
    let station: String
    let path: String
    let recipient: String
    let text: String
    let expiresAt: Date
    var route: APRSTransmitRoute? = nil
    var valid: Bool {
        station.utf8.count <= 40 && path.utf8.count <= 160 && expiresAt.timeIntervalSince1970.isFinite && (route?.valid ?? true)
            && (try? APRSOutboundPacket.message(from: station, to: recipient, path: path, text: text, identifier: "00001")) != nil
    }
}

/// Connection choices are verified on the Mac; they are never supplied as
/// arbitrary device paths by the phone. Opening KISS does not configure it.
struct RemoteRadtelEndpoint: Codable, Equatable, Identifiable, Sendable {
    enum Transport: String, Codable, Sendable { case usb = "USB", bluetooth = "Bluetooth" }
    let id: String
    let label: String
    let transport: Transport
    let blocker: String?
    // Older Macs omit this field. The blocker also protects older phone clients
    // that do not understand the optional saved-connection filter.
    var savedOnly: Bool? = nil
    var selectable: Bool { savedOnly != true && blocker == nil }
    var valid: Bool {
        !id.isEmpty && id.utf8.count <= 512 && label.utf8.count <= 256 && (blocker?.utf8.count ?? 0) <= 512
            && (savedOnly != true || (transport == .usb && blocker != nil))
    }
}
struct RemoteRadtelControlState: Codable, Equatable, Sendable {
    let running: Bool
    let canStop: Bool
    let endpoints: [RemoteRadtelEndpoint]
    let preferredEndpointID: String?
    let transmitBlocker: String?
    var canStart: Bool { !running && endpoints.contains(where: \.selectable) }
    func visibleEndpoints(showSaved: Bool) -> [RemoteRadtelEndpoint] {
        endpoints.filter { showSaved || $0.savedOnly != true }
    }
    var valid: Bool {
        endpoints.count <= 16 && endpoints.allSatisfy(\.valid) && Set(endpoints.map(\.id)).count == endpoints.count
            && (!canStop || running) && (transmitBlocker?.utf8.count ?? 0) <= 512
            && (preferredEndpointID.map { selected in endpoints.contains { $0.id == selected } } ?? true)
    }
}
struct RemoteRadtelServiceRequest: Codable, Sendable {
    let id: UUID
    let context: UUID
    let running: Bool
    let endpointID: String?
    let confirmsKISS: Bool
    let allowBeacons: Bool
    let allowMessages: Bool
    var valid: Bool {
        if running { return confirmsKISS && endpointID.map { !$0.isEmpty && $0.utf8.count <= 512 } == true }
        return endpointID == nil && !confirmsKISS && !allowBeacons && !allowMessages
    }
}
