import Foundation

extension PhysicalRadioInventory {
    mutating func associate(endpoint: RadioEndpoint, info: FerriteIdentity) throws -> UUID {
        guard let identity = info.hardwareIdentity else { throw FerriteError.identity }
        return try register(endpoint: endpoint, driver: .ferrite, identity: identity,
            name: "Radtel RT-950 Pro", firmware: info.firmware, evidence: .reportedHardware)
    }
}

/// Native implementation of Ferrite Link v1. No Console/firmware runtime is
/// bundled. Reference: FerriteFW/ferrite at 54a1c62, link.rs and link/state.rs.
enum FerriteError: Error, LocalizedError, Equatable {
    case framing, incompatible, malformed, identity, inventory, timeout, disconnected, transport, authentication, locked, refused, busy
    var errorDescription: String? {
        switch self {
        case .framing: "A damaged Ferrite reply was discarded. Check cable contact or Bluetooth signal."
        case .incompatible: "This firmware uses an unsupported Ferrite protocol or state format."
        case .malformed: "The radio returned an incomplete or invalid Ferrite record."
        case .identity: "The radio has not reported a valid hardware identity. Wait for startup, then reconnect."
        case .inventory: "The saved radio inventory is unavailable or full. Existing records have been preserved."
        case .timeout: "No Ferrite reply arrived. Check cable contact, close other clients, and select Auto/Link instead of KISS or Terminal on this connection."
        case .disconnected: "The radio connection closed. Connect again to read its current state."
        case .transport: "The connection could not be opened or completed. Check the cable, Bluetooth access and other radio clients."
        case .authentication: "The Bluetooth PIN was refused. Check it on the radio before trying again."
        case .locked: "The radio is temporarily refusing PIN attempts. Wait before trying again."
        case .refused: "The radio refused this read-only request in its current mode."
        case .busy: "The radio is busy. Stop the other operation before reconnecting."
        }
    }
}

enum FerriteReadRequest: UInt8, Sendable {
    case hello = 0x01, info = 0x02, authenticate = 0x04, slot = 0x16, state = 0x34
    // SLOT reads have exactly one slot byte. A separately reviewed tuning path
    // may use only FREQ | MODE | VFO, never KEY/CMD/WRITE/BEACON/packet sends.
}

struct FerriteFrame: Equatable, Sendable {
    let type: UInt8
    let sequence: UInt8
    let payload: [UInt8]
}

enum FerriteWire {
    static let maxPayload = 240
    static let maxWire = 246
    static func crc(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc &<< 1) ^ 0x1021 : crc &<< 1 }
        }
        return crc
    }
    static func encode(_ frame: FerriteFrame) throws -> [UInt8] {
        guard frame.payload.count <= maxPayload else { throw FerriteError.malformed }
        var body = [frame.type, frame.sequence] + frame.payload
        let checksum = crc(body)
        body += [UInt8(truncatingIfNeeded: checksum), UInt8(truncatingIfNeeded: checksum >> 8)]
        var out: [UInt8] = [0]
        var at = 0, count: UInt8 = 1
        for byte in body {
            if byte == 0 {
                out[at] = count; at = out.count; out.append(0); count = 1
            } else {
                out.append(byte); count += 1
                if count == 255 { out[at] = count; at = out.count; out.append(0); count = 1 }
            }
        }
        out[at] = count; out.append(0)
        return out
    }
    static func decode(_ wire: [UInt8]) throws -> FerriteFrame {
        guard !wire.isEmpty, wire.count < maxWire else { throw FerriteError.framing }
        var body: [UInt8] = [], i = 0
        while i < wire.count {
            let code = Int(wire[i]); i += 1
            guard code > 0, i + code - 1 <= wire.count else { throw FerriteError.framing }
            body += wire[i..<(i + code - 1)]; i += code - 1
            if code < 255, i < wire.count { body.append(0) }
        }
        guard body.count >= 4, body.count <= maxPayload + 4,
              crc(Array(body.dropLast(2))) == UInt16(body[body.count - 2]) | UInt16(body.last!) << 8 else { throw FerriteError.framing }
        return .init(type: body[0], sequence: body[1], payload: Array(body[2..<(body.count - 2)]))
    }
}

struct FerriteStreamDecoder: Sendable {
    private var buffer: [UInt8] = []
    private var discarding = false
    private(set) var rejected = 0
    mutating func append(_ bytes: [UInt8]) -> [FerriteFrame] {
        var frames: [FerriteFrame] = []
        for byte in bytes {
            if byte == 0 {
                if !buffer.isEmpty, !discarding {
                    if let frame = try? FerriteWire.decode(buffer) { frames.append(frame) }
                    else { rejected = min(rejected + 1, 1_000_000) }
                }
                buffer.removeAll(keepingCapacity: true); discarding = false
            } else if !discarding {
                buffer.append(byte)
                if buffer.count >= FerriteWire.maxWire { buffer.removeAll(keepingCapacity: true); discarding = true; rejected = min(rejected + 1, 1_000_000) }
            }
        }
        return frames
    }
}

private struct FerriteReader {
    let bytes: [UInt8]
    var index = 0
    mutating func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, index + count <= bytes.count else { throw FerriteError.malformed }
        defer { index += count }
        return Array(bytes[index..<(index + count)])
    }
    mutating func byte() throws -> UInt8 { try take(1)[0] }
    mutating func text() throws -> String {
        let count = Int(try byte())
        let data = try take(count)
        guard let text = String(bytes: data, encoding: .utf8), !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw FerriteError.malformed }
        return text
    }
}

struct FerriteHello: Equatable, Sendable {
    let firmware: String
    let authorised: Bool
    let supportsCableAudio: Bool
    init(_ bytes: [UInt8]) throws {
        var r = FerriteReader(bytes: bytes)
        guard try r.byte() == 1, try r.byte() == 240 else { throw FerriteError.incompatible }
        let auth = try r.byte()
        guard auth <= 1 else { throw FerriteError.malformed }
        authorised = auth == 1
        firmware = try r.text()
        _ = try r.byte() // build flags, not the git commit
        supportsCableAudio = try r.byte() & 2 != 0
        _ = try r.take(6) // data layouts and lists generation
        guard firmware.hasPrefix("v"), firmware.count <= 32 else { throw FerriteError.incompatible }
    }
}

struct FerriteIdentity: Equatable, Sendable {
    let firmware: String
    let uid: [UInt8]
    var hardwareIdentity: String? {
        guard uid.count == 12, uid.contains(where: { $0 != 0 }), uid.contains(where: { $0 != 255 }) else { return nil }
        return uid.map { String(format: "%02x", $0) }.joined()
    }
    init(firmware: String, uid: [UInt8]) { self.firmware = firmware; self.uid = uid }
    init(_ bytes: [UInt8]) throws {
        var r = FerriteReader(bytes: bytes)
        firmware = try r.text()
        _ = try r.take(8)
        _ = try r.text() // callsign is intentionally not retained in this reader
        _ = try r.byte()
        uid = try r.take(12)
        _ = try r.take(2)
        guard firmware.count <= 32, hardwareIdentity != nil else { throw FerriteError.identity }
    }
}

struct FerriteSlotState: Equatable, Sendable, Identifiable {
    let id: Int
    let flags: UInt8
    let channel: UInt16
    let frequencyHz: UInt64
    let mode: UInt8
    let power: UInt8
    let signalDBm: Int16?
    let name: String
    var label: String { ["A", "B", "C"][id] }
    var source: String { flags & 16 != 0 ? "APRS" : flags & 1 != 0 && channel != 65535 ? "Channel \(Int(channel) + 1)" : "VFO" }
    var modeLabel: String { [0: "FM", 1: "NFM", 2: "AM", 6: "WFM", 7: "NAM"][Int(mode)] ?? "Mode \(mode)" }
}

struct FerriteLiveState: Equatable, Sendable {
    let activeSlot: Int
    let flags: UInt8
    let batteryPercent: Int
    let batteryMillivolts: Int
    let gps: UInt8
    let satellites: Int
    let slots: [FerriteSlotState]
    let readAt: Date
    func isFresh(at now: Date = .now) -> Bool { (0..<12).contains(now.timeIntervalSince(readAt)) }
    init(_ b: [UInt8], at date: Date = .now) throws {
        guard b.count == 103 else { throw FerriteError.malformed }
        guard b[0] == 1 else { throw FerriteError.incompatible }
        guard b[1] < 3, b[3] <= 100, b[6] <= 2 else { throw FerriteError.malformed }
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        func u32(_ i: Int) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }
        activeSlot = Int(b[1]); flags = b[2]; batteryPercent = Int(b[3]); batteryMillivolts = Int(u16(4))
        gps = b[6]; satellites = Int(b[7]); readAt = date
        // Coordinates are deliberately not retained for this read-only milestone.
        slots = (0..<3).map { i in
            let at = 16 + i * 29
            let signal = Int16(bitPattern: u16(at + 11))
            let name = String(decoding: b[(at + 13)..<(at + 29)].prefix(while: { $0 != 0 }), as: UTF8.self)
                .unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(String.init).joined()
            return .init(id: i, flags: b[at], channel: u16(at + 1), frequencyHz: UInt64(u32(at + 5)) * 10,
                         mode: b[at + 9], power: b[at + 10], signalDBm: signal == Int16.min ? nil : signal, name: name)
        }
    }
}
