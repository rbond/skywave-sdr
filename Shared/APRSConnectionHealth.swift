import Foundation

/// Evidence from a matched response to a message sent on this connection.
/// This is deliberately ephemeral; restored inbox history is not link evidence.
struct APRSPeerReceipt: Codable, Equatable, Sendable {
    let peer: String
    let localStation: String
    let identifier: String
    let receivedAt: Date
    let rejected: Bool

    var valid: Bool {
        peer.utf8.count <= 9 && localStation.utf8.count <= 9
            && (try? APRSAddress(peer).text) == peer && (try? APRSAddress(localStation).text) == localStation
            && APRSMessage.validIdentifier(identifier) && receivedAt.timeIntervalSince1970.isFinite
    }
}

/// Transport connectivity, packet reception and peer delivery are separate facts.
/// No probes, signal-strength estimates or persisted evidence are involved.
struct APRSConnectionHealth: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable { case stopped, connecting, connected, recovering, closing, attention }
    enum Tone { case neutral, good, attention }
    struct Row {
        let title: String
        let value: String
        let detail: String
        let tone: Tone
    }

    let transport: String
    let phase: Phase
    var adapterRadioConnected: Bool? = nil
    var adapterRadioReportedAt: Date? = nil
    var lastBytesAt: Date? = nil
    var packetCount = 0
    var lastPacketAt: Date? = nil
    var waitingMessages = 0
    var peerReceipt: APRSPeerReceipt? = nil

    var valid: Bool {
        !transport.isEmpty && transport.utf8.count <= 160 && (0...1_000_000_000).contains(packetCount)
            && (0...5).contains(waitingMessages) && (peerReceipt?.valid ?? true)
            && [adapterRadioReportedAt, lastBytesAt, lastPacketAt].allSatisfy { $0?.timeIntervalSince1970.isFinite ?? true }
    }

    func rows(at date: Date) -> [Row] {
        let connected = phase == .connected
        let state: String = switch phase {
        case .stopped: "Stopped"
        case .connecting: "Connecting"
        case .connected: "Connected"
        case .recovering: "Recovering"
        case .closing: "Closing"
        case .attention: "Needs attention"
        }
        var rows = [Row(title: transport, value: state,
            detail: "This is the local transport connection; it does not establish over-the-air delivery.",
            tone: connected ? .good : phase == .attention ? .attention : .neutral)]
        if let reported = adapterRadioConnected {
            let current = connected && Self.recent(adapterRadioReportedAt, at: date, seconds: 6)
            rows.append(Row(title: "B.B. Link → Kenwood",
                value: current ? (reported ? "Reported connected" : "Reported disconnected") : "Current status unconfirmed",
                detail: adapterRadioReportedAt.map { "Adapter last reported \(reported ? "connected" : "disconnected") · \(Self.age($0, at: date)). This is a separate Bluetooth hop." }
                    ?? "Waiting for the adapter's paired-radio status.",
                tone: current ? (reported ? .good : .attention) : .neutral))
        }
        if packetCount > 0, let heard = lastPacketAt {
            let recent = connected && Self.recent(heard, at: date, seconds: APRSPacket.recentReceptionInterval)
            rows.append(Row(title: "APRS reception", value: recent ? "Recent packet received" : "No recent packet",
                detail: "Packets decoded on this connection: \(packetCount) · last received \(Self.age(heard, at: date)). Recent means within \(APRSPacket.recentReceptionMinutes) minutes. A quiet channel can be normal.",
                tone: recent ? .good : .neutral))
        } else {
            rows.append(Row(title: "APRS reception", value: "Not yet confirmed",
                detail: lastBytesAt.map { "Transport data arrived \(Self.age($0, at: date)), but no valid APRS packet has been decoded on this connection." }
                    ?? "No valid APRS packet on this connection. Saved history does not establish current reception.", tone: .neutral))
        }
        if let receipt = peerReceipt {
            let recent = connected && Self.recent(receipt.receivedAt, at: date, seconds: 300)
            let pending = waitingMessages > 0 ? " Messages still awaiting a response: \(waitingMessages)." : ""
            rows.append(Row(title: "Peer delivery",
                value: receipt.rejected ? "\(receipt.peer) rejected a message" : recent ? "Acknowledged by \(receipt.peer)" : "Earlier acknowledgement from \(receipt.peer)",
                detail: "Message \(receipt.identifier) from \(receipt.localStation) to \(receipt.peer) · \(Self.age(receipt.receivedAt, at: date)). Matched both callsigns/SSIDs and message ID; this confirms that exchange, not a continuously available RF link.\(pending)",
                tone: recent ? (receipt.rejected ? .attention : .good) : .neutral))
        } else {
            rows.append(Row(title: "Peer delivery", value: waitingMessages > 0 ? "Awaiting peer acknowledgement" : "Not yet confirmed",
                detail: waitingMessages > 0 ? "Messages awaiting a matching peer response: \(waitingMessages). A USB or Bluetooth write alone does not confirm delivery."
                    : "No matched response to a message sent on this connection. Listening and receiving beacons do not test outgoing delivery.", tone: .neutral))
        }
        return rows
    }

    private static func recent(_ value: Date?, at date: Date, seconds: TimeInterval) -> Bool {
        guard let value else { return false }
        return (-3...seconds).contains(date.timeIntervalSince(value))
    }
    static func age(_ value: Date, at date: Date) -> String {
        let seconds = date.timeIntervalSince(value)
        guard seconds.isFinite, seconds >= -3 else { return "clock changed" }
        if seconds < 1 { return "just now" }
        if seconds < 60 { return "\(Int(seconds)) s ago" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600)) hr ago" }
        return "\(Int(min(seconds / 86_400, 1_000_000))) days ago"
    }
}
