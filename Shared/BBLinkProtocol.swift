import Foundation

/// Island Magic's BLE KISS service and extended hardware commands.
/// https://github.com/islandmagic/bb-link
enum BBLinkProtocol {
    static let service = "00000001-ba2a-46c9-ae49-01b0961f68bb"
    static let transmit = "00000002-ba2a-46c9-ae49-01b0961f68bb"
    static let receive = "00000003-ba2a-46c9-ae49-01b0961f68bb"
    static let pairedRadio: UInt8 = 0xF1

    static func query(_ command: UInt8) -> [UInt8] { [0xC0, 0x06, command, 0xC0] }
}

/// Notifications are arbitrary byte fragments, not packet boundaries.
struct KISSStreamDecoder {
    struct Frame: Equatable {
        let command: UInt8
        let payload: [UInt8]
    }
    private var buffer: [UInt8] = []
    private var collecting = false
    private var escaped = false
    private var discarding = false

    mutating func append(_ bytes: [UInt8]) -> [Frame] {
        var frames: [Frame] = []
        for byte in bytes {
            if byte == 0xC0 {
                if collecting, !discarding, !escaped, let command = buffer.first {
                    frames.append(Frame(command: command, payload: Array(buffer.dropFirst())))
                }
                buffer.removeAll(keepingCapacity: true)
                collecting = true; escaped = false; discarding = false
            } else if collecting, !discarding {
                if escaped {
                    escaped = false
                    switch byte {
                    case 0xDC: buffer.append(0xC0)
                    case 0xDD: buffer.append(0xDB)
                    default: discarding = true
                    }
                } else if byte == 0xDB { escaped = true }
                else { buffer.append(byte) }
                if buffer.count > 2_048 { buffer.removeAll(keepingCapacity: true); discarding = true }
            }
        }
        return frames
    }
}

struct BBLinkDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
}

enum BBLinkTransportEvent {
    case devices([BBLinkDevice])
    case opened(String)
    /// A native radio channel, distinct from the bridge's two connection legs.
    case radioOpened(name: String, address: [UInt8])
    case bytes([UInt8])
    case closed(String)
    case scanStopped(String)
}

/// All callbacks and writes are serialized on the main actor. A completed write
/// means BLE submission only; it never asserts RF transmission or delivery.
@MainActor
protocol BBLinkTransport: AnyObject {
    var usesAdapterStatus: Bool { get }
    var onEvent: ((BBLinkTransportEvent) -> Void)? { get set }
    func scan()
    func connect(_ id: UUID)
    func setForeground(_ foreground: Bool)
    func disconnect(completion: @escaping () -> Void)
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void)
}

extension BBLinkTransport {
    var usesAdapterStatus: Bool { true }
}
