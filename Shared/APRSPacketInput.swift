import Foundation

enum APRSInputSource: String, CaseIterable, Identifiable, Sendable {
    case sdr, kenwood, kiss, kenwoodBluetooth
    case radtel = "radtelUSB"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .sdr: "SDR receiver"
        case .kenwood: "Kenwood APRS output"
        case .kiss: "KISS TNC (USB)"
        case .kenwoodBluetooth: "Kenwood Bluetooth (direct)"
        case .radtel: "Radtel USB / Bluetooth (KISS)"
        }
    }

    var supportsTransmission: Bool { self == .kiss || self == .radtel }
    var usesKISSFraming: Bool { self == .kiss || self == .radtel }
    var activityPanels: [APRSActivityPanel] { supportsTransmission || self == .kenwoodBluetooth || self == .radtel ? APRSActivityPanel.allCases : [.packets, .messages] }

    func supportedPanel(_ panel: APRSActivityPanel) -> APRSActivityPanel {
        activityPanels.contains(panel) ? panel : .packets
    }
}

enum APRSActivityPanel: String, CaseIterable, Identifiable {
    case packets = "Packets", messages = "Messages", beacon = "Beacon"
    var id: Self { self }
}

/// Incremental framing only. The shared APRS parser interprets the packet contents.
/// KISS data frames contain AX.25 without an HDLC flag or FCS.
struct APRSPacketInput {
    let source: APRSInputSource
    private var buffer: [UInt8] = []
    private var escaped = false
    private var collecting = false
    private var discarding = false
    private static let maximumFrameBytes = 2_048

    mutating func append(_ bytes: [UInt8], at time: Date) -> [APRSPacket] {
        var packets: [APRSPacket] = []
        for byte in bytes {
            if source.usesKISSFraming {
                if byte == 0xC0 {
                    if collecting, !discarding, !escaped, let command = buffer.first,
                       command & 0x0F == 0,
                       (source != .radtel || command == 0),
                       let packet = APRSPacket(ax25: Array(buffer.dropFirst()), time: time) {
                        packets.append(packet)
                    }
                    buffer.removeAll(keepingCapacity: true)
                    escaped = false
                    discarding = false
                    collecting = true
                    continue
                }
                guard collecting, !discarding else { continue }
                if escaped {
                    escaped = false
                    switch byte {
                    case 0xDC: buffer.append(0xC0)
                    case 0xDD: buffer.append(0xDB)
                    default: discarding = true
                    }
                } else if byte == 0xDB {
                    escaped = true
                } else {
                    buffer.append(byte)
                }
            } else {
                if byte == 10 || byte == 13 {
                    if !discarding, !buffer.isEmpty,
                       let packet = APRSPacket(tnc2: String(decoding: buffer, as: UTF8.self), time: time) {
                        packets.append(packet)
                    }
                    buffer.removeAll(keepingCapacity: true)
                    discarding = false
                    continue
                }
                guard !discarding else { continue }
                buffer.append(byte)
            }
            if buffer.count > Self.maximumFrameBytes {
                buffer.removeAll(keepingCapacity: true)
                discarding = true
            }
        }
        return packets
    }
}
