import Foundation

/// Header facts only. A used address/alias is not a measured RF hop or a
/// verified transmitter identity. References: APRS101 chapter 17 and APRS-IS q.
struct APRSRouteHeader: Codable, Equatable, Sendable {
    let source: String
    let destination: String
    let path: [String]
    var valid: Bool {
        Self.token(source) && Self.token(destination) && path.count <= 16 && path.allSatisfy(Self.token)
    }
    private static func token(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 40 && value.utf8.allSatisfy { (33...126).contains($0) && ![44, 58, 62].contains($0) }
    }
    var text: String { "\(source)>\(destination)\(path.map { "," + $0 }.joined())" }
}

struct APRSReceptionHeader: Codable, Equatable, Sendable {
    let outer: APRSRouteHeader
    let thirdParty: Bool
    let embedded: APRSRouteHeader?
    let nestedThirdParty: Bool
    init(packet: APRSPacket) {
        outer = .init(source: packet.source, destination: packet.destination, path: packet.path)
        thirdParty = packet.body.utf8.first == 125
        // One bounded header layer only. Do not recursively interpret arbitrary
        // payloads or require the embedded position/message to be supported.
        let bytes = thirdParty ? Array(packet.body.utf8.dropFirst().prefix(512)) : []
        if thirdParty, let colon = bytes.firstIndex(of: 58) {
            let text = String(decoding: bytes[..<colon], as: UTF8.self)
            let header = text.split(separator: ">", omittingEmptySubsequences: false)
            if header.count == 2 {
                let parts = header[1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                let candidate = APRSRouteHeader(source: String(header[0]), destination: parts.first ?? "", path: Array(parts.dropFirst()))
                embedded = candidate.valid ? candidate : nil
                nestedThirdParty = candidate.valid && bytes.dropFirst(colon + 1).first == 125
            } else { embedded = nil; nestedThirdParty = false }
        } else { embedded = nil; nestedThirdParty = false }
    }
    var valid: Bool {
        outer.valid && (embedded?.valid ?? true) && (thirdParty || (embedded == nil && !nestedThirdParty))
            && (!nestedThirdParty || embedded != nil)
    }
    var portable: Self? { valid ? self : nil }
}

struct APRSRouteInspection: Sendable {
    enum Kind: String, Sendable { case likelyDirect = "Likely direct", relayed = "Relay use indicated", network = "Internet markers present", unknown = "Path unclear" }
    enum Use: String, Sendable { case marked = "Marked used", inferred = "Before last used marker", unused = "Not marked used", directive = "Gating hint", network = "Internet metadata", unknown = "Unrecognized" }
    struct Step: Identifiable, Sendable {
        let id: Int
        let raw: String
        let address: String
        let use: Use
        let alias: Bool
    }
    let steps: [Step]
    let kind: Kind
    let explanation: String
    var used: [Step] { steps.filter { $0.use == .marked || $0.use == .inferred } }
    var lastUsed: Step? { used.last }
    static let qConstructs: Set<String> = ["qAC", "qAX", "qAU", "qAo", "qAO", "qAS", "qAr", "qAR", "qAZ", "qAI"]

    init(_ header: APRSRouteHeader) {
        let rawPath = Array(header.path.prefix(16))
        let addresses = rawPath.map { $0.hasSuffix("*") ? String($0.dropLast()) : $0 }
        let boundary = addresses.firstIndex { ["TCPIP", "TCPXX"].contains($0) || Self.qConstructs.contains($0) }
        let limit = boundary ?? rawPath.count
        let lastMarked = rawPath.indices.last { index in
            index < limit && rawPath[index].hasSuffix("*") && Self.isAddress(addresses[index])
                && !["NOGATE", "RFONLY"].contains(addresses[index])
        }
        steps = rawPath.indices.map { index in
            let address = addresses[index]
            let use: Use
            if let boundary, index >= boundary { use = .network }
            else if ["NOGATE", "RFONLY"].contains(address) { use = .directive }
            else if !Self.isAddress(address) || Self.qConstructs.contains(where: { $0.caseInsensitiveCompare(address) == .orderedSame }) { use = .unknown }
            else if rawPath[index].hasSuffix("*") { use = .marked }
            else if let lastMarked, index < lastMarked { use = .inferred }
            else { use = .unused }
            let alias = ["RELAY", "WIDE", "TRACE"].contains(address)
                || address.range(of: "^(WIDE|TRACE)[0-9](-[0-9]{1,2})?$", options: .regularExpression) != nil
            return Step(id: index, raw: rawPath[index], address: address, use: use, alias: alias)
        }
        if boundary != nil {
            kind = .network
            explanation = "TCPIP/TCPXX or an APRS-IS q construct appears in the header. These are Internet/gateway metadata, not additional RF digipeaters. They do not establish how this particular copy reached the receiver."
        } else if !header.valid || header.path.count > 8 || !Self.isAddress(header.source) || !Self.isAddress(header.destination) || steps.contains(where: { $0.use == .unknown }) {
            kind = .unknown
            explanation = "The header contains unsupported or malformed addresses. The inspector cannot safely infer direct reception or a relay route."
        } else if lastMarked != nil {
            kind = .relayed
            explanation = "The received header marks a used path entry. Earlier entries may be implicit in TNC2 last-star notation. This indicates a digipeated path; aliases and rewritten headers prevent an exact physical hop count."
        } else {
            kind = .likelyDirect
            explanation = "No used digipeater is marked in this header. An unstarred WIDE/TRACE path is a request, not evidence that those relays were used. Direct reception is an inference; stripped or rewritten headers can hide relay use."
        }
    }
    private static func isAddress(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), (1...6).contains(parts[0].utf8.count),
              parts[0].utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return false }
        return parts.count == 1 || (parts[1].utf8.count <= 2 && !parts[1].isEmpty
            && parts[1].utf8.allSatisfy { (48...57).contains($0) } && Int(parts[1]).map { (0...15).contains($0) } == true)
    }
}

/// A frozen inspection of one recorded packet. Matching copies ignore the path
/// but require equal outer source/destination and exact stored UTF-8 payload text.
struct APRSReceptionRecord: Identifiable, Sendable {
    struct Variant: Identifiable, Sendable {
        var id: String { (receivedVia.map { $0.kind.rawValue + ($0.radioID?.uuidString ?? "") } ?? "unknown") + "|" + path.map { "\($0.utf8.count):\($0)" }.joined(separator: "|") }
        let path: [String]
        let copies: Int
        let firstAt: Date
        let lastAt: Date
        var receivedVia: APRSReceiveSource? = nil
    }
    let id: UUID
    let recordedAt: Date
    let header: APRSReceptionHeader
    let receivedVia: APRSReceiveSource?
    let isSample: Bool
    let matchingCopies: Int?
    let variants: [Variant]
    let omittedVariants: Int
    static let copyWindow: TimeInterval = 30

    init(packet: APRSPacket, recent: [APRSPacket], isSample: Bool = false) {
        id = packet.id; recordedAt = packet.time; header = .init(packet: packet); self.isSample = isSample
        receivedVia = packet.receivedVia
        var candidates = Array(recent.prefix(400)).filter {
            $0.source == packet.source && $0.destination == packet.destination
                && abs($0.time.timeIntervalSince(packet.time)) <= Self.copyWindow
                && $0.body.utf8.elementsEqual(packet.body.utf8)
        }
        if !candidates.contains(where: { $0.id == packet.id }) { candidates.append(packet) }
        // A malformed transport/archive must not double count the same record ID.
        var ids: Set<UUID> = []
        candidates = candidates.filter { ids.insert($0.id).inserted }
        matchingCopies = candidates.count
        struct Route: Hashable { let path: [String]; let source: APRSReceiveSource? }
        let grouped = Dictionary(grouping: candidates) { Route(path: $0.path, source: $0.receivedVia) }
        var all: [Variant] = []
        for group in grouped.values {
            guard let first = group.first else { continue }
            let firstAt = group.reduce(first.time) { min($0, $1.time) }
            let lastAt = group.reduce(first.time) { max($0, $1.time) }
            all.append(Variant(path: first.path, copies: group.count, firstAt: firstAt, lastAt: lastAt, receivedVia: first.receivedVia))
        }
        all.sort { left, right in
            if left.lastAt == right.lastAt { return left.id < right.id }
            return left.lastAt > right.lastAt
        }
        variants = Array(all.prefix(8)); omittedVariants = max(0, all.count - variants.count)
    }

    /// Through Mac supplies bounded header facts, not an abbreviated payload
    /// from which duplicate/matching-copy claims could be guessed.
    init(id: UUID = UUID(), header: APRSReceptionHeader, recordedAt: Date, receivedVia: APRSReceiveSource? = nil) {
        self.id = id; self.header = header; self.recordedAt = recordedAt; isSample = false
        matchingCopies = nil; variants = []; omittedVariants = 0
        self.receivedVia = receivedVia
    }
    var title: String {
        if isSample { return "Sample packet" }
        return header.thirdParty ? "Third-party packet" : APRSRouteInspection(header.outer).kind.rawValue
    }
}

/// Display grouping only. Every reception remains in the archive and live
/// counters/ACK handling still see each original packet.
struct APRSPacketGroup: Identifiable {
    let packet: APRSPacket
    var packets: [APRSPacket]
    var id: UUID { packet.id }
    var copies: Int { packets.count }
    var sourceLabels: [String] { Array(Set(packets.map { $0.receivedVia?.receptionLabel ?? "Input not recorded" })).sorted() }
    static func grouped(_ recent: [APRSPacket]) -> [Self] {
        struct Key: Hashable { let source: String; let destination: String; let payload: Data }
        var groups: [Self] = []
        var bucket: [Key: Int] = [:]
        var ids: Set<UUID> = []
        for packet in recent.prefix(400).sorted(by: { $0.time > $1.time }) {
            guard ids.insert(packet.id).inserted else { continue }
            let key = Key(source: packet.source, destination: packet.destination, payload: Data(packet.body.utf8))
            if let index = bucket[key], abs(groups[index].packet.time.timeIntervalSince(packet.time)) <= APRSReceptionRecord.copyWindow {
                groups[index].packets.append(packet)
            } else {
                bucket[key] = groups.count
                groups.append(.init(packet: packet, packets: [packet]))
            }
        }
        return groups
    }
}
