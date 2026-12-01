import Foundation

enum DStarDataMode: String, CaseIterable, Identifiable, Sendable {
    case normal = "Normal DV data", fast = "Fast data"
    var id: Self { self }
}

enum DStarDataFormat: String, CaseIterable, Identifiable, Sendable {
    case text = "UTF-8 text", hex = "Hex bytes"
    var id: Self { self }
}

enum DStarDataEnding: String, CaseIterable, Identifiable, Sendable {
    case none = "None", lf = "LF", crlf = "CRLF"
    var id: Self { self }
    var bytes: [UInt8] { switch self { case .none: []; case .lf: [10]; case .crlf: [13, 10] } }
}

struct DStarDataEndpoint: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case usb = "USB", bluetooth = "Bluetooth serial" }
    let id: String
    let name: String
    let path: String
    let kind: Kind

    /// Enumerates metadata only. Bluetooth is supported when macOS exposes an
    /// already-paired TH-D74 SPP callout port; this does not scan or pair devices.
    static func discover() -> [Self] {
        var result = SerialPacketPort.discover().filter(\.supportsKenwoodSetup).map {
            Self(id: $0.id, name: $0.name, path: $0.path, kind: .usb)
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        for name in names.sorted() where name.hasPrefix("cu.") {
            let normalized = name.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
            guard normalized.contains("thd74"), !result.contains(where: { $0.path == "/dev/" + name }) else { continue }
            result.append(Self(id: "bluetooth:" + name, name: name, path: "/dev/" + name, kind: .bluetooth))
            _ = try? RadioRegistry.shared.registerKenwood(RadioConnectionIdentity.kenwoodPort("bluetooth:" + name))
        }
        return result
    }

    func open(allowSending: Bool) throws -> any SerialPacketTransport {
        // No CAT handshake, KISS framing/exit, terminal echo or startup bytes.
        try SerialPacketConnection(port: SerialPacketPort(id: id, name: name, path: path, isKenwood: true),
                                   baud: 115_200, allowWrites: allowSending)
    }
}

enum DStarDataCodec {
    static let maximumSendBytes = 256
    static func encode(_ text: String, format: DStarDataFormat, ending: DStarDataEnding) throws -> [UInt8] {
        guard !text.isEmpty, text.utf8.count <= 8192 else { throw KenwoodControlError.message("Enter a nonempty, bounded text or hexadecimal payload.") }
        let bytes: [UInt8]
        switch format {
        case .text:
            guard text.unicodeScalars.allSatisfy({ $0.value >= 32 || [9, 10, 13].contains($0.value) }) else {
                throw KenwoodControlError.message("Text contains control characters. Use Hex bytes to review binary data explicitly.")
            }
            bytes = Array(text.utf8) + ending.bytes
        case .hex:
            let compact = text.filter { !$0.isWhitespace }
            guard !compact.isEmpty, compact.count.isMultiple(of: 2), compact.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
                throw KenwoodControlError.message("Enter complete hexadecimal byte pairs, separated by spaces if desired.")
            }
            var decoded: [UInt8] = []
            var index = compact.startIndex
            while index < compact.endIndex {
                let end = compact.index(index, offsetBy: 2)
                decoded.append(UInt8(compact[index..<end], radix: 16)!)
                index = end
            }
            bytes = decoded
        }
        guard !bytes.isEmpty, bytes.count <= maximumSendBytes else {
            throw KenwoodControlError.message("Send between 1 and \(maximumSendBytes) bytes at a time, including the text line ending.")
        }
        return bytes
    }
    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }
    static func display(_ bytes: [UInt8]) -> String {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return "Binary · " + hex(Array(bytes.prefix(64))) + (bytes.count > 64 ? " …" : "") }
        return text.unicodeScalars.map { scalar in
            if scalar.value == 10 { return "⏎" }
            if scalar.value == 13 { return "␍" }
            if scalar.value == 9 { return "⇥" }
            if scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format {
                return String(format: "\\u{%X}", scalar.value)
            }
            return String(scalar)
        }.joined()
    }
}

struct DStarDataRecord: Identifiable, Sendable {
    enum Direction: String, Sendable { case received = "Received bytes", sent = "Written to radio", failed = "Send uncertain", cancelled = "Not sent" }
    let id: UUID
    let time: Date
    let direction: Direction
    let bytes: [UInt8]
    let detail: String
    var connection: String
    init(direction: Direction, bytes: [UInt8], detail: String, connection: String = "") {
        id = UUID(); time = .now; self.direction = direction; self.bytes = bytes; self.detail = detail; self.connection = connection
    }
}

/// Transparent serial data is a byte stream, not APRS/KISS or an authenticated
/// chat protocol. Line/idle/size boundaries are presentation boundaries only.
struct DStarDataFramer {
    private var pending: [UInt8] = []
    private var lastByteAt: ContinuousClock.Instant?
    mutating func append(_ bytes: [UInt8], now: ContinuousClock.Instant = .now) -> [DStarDataRecord] {
        guard !bytes.isEmpty else { return [] }
        var records: [DStarDataRecord] = []
        lastByteAt = now
        for byte in bytes {
            pending.append(byte)
            if byte == 10 || pending.count >= 1024 { records.append(take()) }
        }
        return records
    }
    mutating func flush(now: ContinuousClock.Instant = .now, force: Bool = false) -> [DStarDataRecord] {
        guard !pending.isEmpty, force || lastByteAt.map({ $0.duration(to: now) >= .milliseconds(300) }) == true else { return [] }
        return [take()]
    }
    private mutating func take() -> DStarDataRecord {
        let bytes = pending; pending.removeAll(keepingCapacity: true)
        return DStarDataRecord(direction: .received, bytes: bytes, detail: "Stream segment · source/callsign and over-air integrity not inferred")
    }
}

struct DStarDataReview: Identifiable, Equatable, Sendable {
    let id: UUID
    let session: UUID
    let endpoint: String
    let mode: DStarDataMode
    let bytes: [UInt8]
    let expires: Date
}

final class DStarDataMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: DStarDataReview?
    func put(_ review: DStarDataReview) -> Bool { lock.withLock { guard pending == nil else { return false }; pending = review; return true } }
    func take() -> DStarDataReview? { lock.withLock { let next = pending; pending = nil; return next } }
}
