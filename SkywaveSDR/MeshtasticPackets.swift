import Foundation

struct MeshtasticPacket: Identifiable {
    let id = UUID()
    let time: Date
    let sender: UInt32
    let destination: UInt32
    let kind: String
    let detail: String
    let rssi: Int32?
    let snr: Float?
    let hopsRemaining: UInt32?
    let viaMQTT: Bool

    static func nodeID(_ number: UInt32) -> String { String(format: "!%08x", number) }
}

enum MeshtasticEvent {
    case packet(MeshtasticPacket)
    case node(UInt32, String)
    case configured(UInt32)
    case rebooted
}

// Meshtastic USB uses framed FromRadio/ToRadio protobufs. Only the fields used by the monitor are interpreted.
struct MeshtasticStream {
    private static let sync: [UInt8] = [0x94, 0xc3]
    private static let maximumPayload = 512
    private var pending: [UInt8] = []

    static func frame(_ bytes: [UInt8]) -> [UInt8] {
        sync + [UInt8(bytes.count >> 8), UInt8(truncatingIfNeeded: bytes.count)] + bytes
    }

    mutating func ingest(_ bytes: ArraySlice<UInt8>) -> [MeshtasticEvent] {
        pending.append(contentsOf: bytes)
        var events: [MeshtasticEvent] = []
        while let start = pending.firstIndex(of: Self.sync[0]) {
            pending.removeFirst(start)
            guard pending.count >= 2 else { return events }
            guard pending[1] == Self.sync[1] else { pending.removeFirst(); continue }
            guard pending.count >= 4 else { return events }
            let size = Int(pending[2]) << 8 | Int(pending[3])
            guard (1...Self.maximumPayload).contains(size) else { pending.removeFirst(); continue }
            guard pending.count >= size + 4 else { return events }
            if let message = MeshProto(pending[4..<4 + size]), let event = Self.event(message) { events.append(event) }
            pending.removeFirst(4 + size)
        }
        pending.removeAll(keepingCapacity: true)
        return events
    }

    private static func event(_ message: MeshProto) -> MeshtasticEvent? {
        if let packet = message.message(2), let sender = packet.number(1), let destination = packet.number(2) {
            let content = packet.message(4)
            let payload = content?.bytes(2) ?? []
            let (kind, detail) = content.map { describe(port: $0.number(1), payload: payload) }
                ?? (packet.bytes(5) != nil ? ("Encrypted", "The node reported a header without readable payload.")
                    : ("Packet", "The node did not supply a decoded payload."))
            let timestamp = packet.number(7).flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
            return .packet(MeshtasticPacket(time: timestamp ?? .now, sender: sender, destination: destination,
                                            kind: kind, detail: detail, rssi: packet.number(12).map(Int32.init(bitPattern:)),
                                            snr: packet.float(8), hopsRemaining: packet.number(9), viaMQTT: packet.number(14) == 1))
        }
        if let node = message.message(4), let id = node.number(1), let user = node.message(2),
           let name = user.text(2) ?? user.text(3) { return .node(id, name) }
        if let nonce = message.number(7) { return .configured(nonce) }
        return message.number(8) == 1 ? .rebooted : nil
    }

    private static func describe(port: UInt32?, payload: [UInt8]) -> (String, String) {
        switch port {
        case 1:
            return ("Text", String(decoding: payload, as: UTF8.self))
        case 3:
            if let position = MeshProto(payload[...]), let rawLat = position.number(1), let rawLon = position.number(2) {
                let lat = Double(Int32(bitPattern: rawLat)) / 10_000_000
                let lon = Double(Int32(bitPattern: rawLon)) / 10_000_000
                if abs(lat) <= 90, abs(lon) <= 180 {
                    return ("Position", String(format: "%.5f°, %.5f°", lat, lon))
                }
            }
            return ("Position", "The sender reported position data without usable coordinates.")
        case 4:
            let user = MeshProto(payload[...])
            return ("Node info", user?.text(2) ?? user?.text(3) ?? "The node announced its identity.")
        case 5:
            return ("Routing", "A mesh acknowledgement or routing status packet.")
        case 67:
            let telemetry = MeshProto(payload[...])
            if let device = telemetry?.message(2), let battery = device.number(1), battery <= 100 {
                return ("Telemetry", "Battery reported at \(battery)%.")
            }
            if let environment = telemetry?.message(3), let temperature = environment.float(1) {
                return ("Telemetry", String(format: "Temperature reported at %.1f °C.", temperature))
            }
            return ("Telemetry", "The node reported device or sensor measurements.")
        case 70:
            return ("Traceroute", "A packet used to examine the relay path.")
        case 71:
            return ("Neighbor info", "The node reported information about nearby nodes.")
        default:
            return ("Port \(port ?? 0)", "Application-specific payload · \(payload.count) bytes")
        }
    }
}

private struct MeshProto {
    private enum Field {
        case number(UInt32)
        case bytes([UInt8])
    }
    private var fields: [UInt64: Field] = [:]

    init?(_ bytes: ArraySlice<UInt8>) {
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            guard let tag = Self.varint(bytes, cursor: &cursor), tag >> 3 != 0 else { return nil }
            let key = tag >> 3
            switch tag & 7 {
            case 0:
                guard let value = Self.varint(bytes, cursor: &cursor) else { return nil }
                fields[key] = .number(UInt32(truncatingIfNeeded: value))
            case 1:
                guard bytes.endIndex - cursor >= 8 else { return nil }
                cursor += 8
            case 2:
                guard let size = Self.varint(bytes, cursor: &cursor), size <= bytes.endIndex - cursor else { return nil }
                let end = cursor + Int(size)
                fields[key] = .bytes(Array(bytes[cursor..<end]))
                cursor = end
            case 5:
                guard bytes.endIndex - cursor >= 4 else { return nil }
                var value: UInt32 = 0
                for index in 0..<4 { value |= UInt32(bytes[cursor + index]) << (8 * index) }
                fields[key] = .number(value)
                cursor += 4
            default:
                return nil
            }
        }
    }

    func number(_ key: UInt64) -> UInt32? {
        if case .number(let value) = fields[key] { return value }
        return nil
    }

    func bytes(_ key: UInt64) -> [UInt8]? {
        if case .bytes(let value) = fields[key] { return value }
        return nil
    }

    func message(_ key: UInt64) -> Self? { bytes(key).flatMap { Self($0[...]) } }

    func text(_ key: UInt64) -> String? {
        bytes(key).flatMap { $0.isEmpty ? nil : String(decoding: $0, as: UTF8.self) }
    }

    func float(_ key: UInt64) -> Float? { number(key).map(Float.init(bitPattern:)).flatMap { $0.isFinite ? $0 : nil } }

    private static func varint(_ bytes: ArraySlice<UInt8>, cursor: inout Int) -> UInt64? {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard cursor < bytes.endIndex else { return nil }
            let byte = bytes[cursor]
            cursor += 1
            if shift == 63, byte > 1 { return nil }
            value |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return value }
        }
        return nil
    }
}
