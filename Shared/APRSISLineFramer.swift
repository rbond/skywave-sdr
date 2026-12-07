import Foundation

/// Incremental APRS-IS byte framing. A body may include ASCII Mic-E controls;
/// only the CRLF terminator is consumed. An oversized line is discarded through
/// its LF, so a suffix can never be mistaken for a fresh packet or comment.
struct APRSISLineFramer {
    enum Output: Equatable, Sendable {
        case line(Data)
        case rejected
    }
    private var buffer: [UInt8] = []
    private var discarding = false
    var bufferedByteCount: Int { buffer.count }

    mutating func append(_ bytes: Data) -> [Output] {
        var output: [Output] = []
        for byte in bytes {
            if byte == 10 {
                if !discarding, buffer.last == 13, buffer.count <= 511 {
                    let body = buffer.dropLast()
                    if !body.isEmpty, !body.contains(13) { output.append(.line(Data(body))) }
                    else { output.append(.rejected) }
                } else { output.append(.rejected) }
                buffer.removeAll(keepingCapacity: true); discarding = false
            } else if !discarding {
                buffer.append(byte)
                if buffer.count > 511 { buffer.removeAll(keepingCapacity: true); discarding = true }
            }
        }
        return output
    }
}
