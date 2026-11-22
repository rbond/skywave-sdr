import Foundation

/// A bounded, recent average sampled by the existing status refresh. No extra
/// packets, timers or main-actor work on the audio producer are required.
struct RemoteThroughput: Sendable {
    private var history: [(time: TimeInterval, bytes: UInt64)] = []
    private(set) var bytesPerSecond: Double = 0

    mutating func sample(totalBytes: UInt64, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        guard now.isFinite else { history = []; bytesPerSecond = 0; return 0 }
        guard let last = history.last, now >= last.time, now - last.time <= 4,
              totalBytes >= last.bytes else {
            history = [(now, totalBytes)]; bytesPerSecond = 0; return 0
        }
        guard now - last.time >= 0.25 else { return bytesPerSecond }
        history.append((now, totalBytes))
        while history.count > 2 && history[1].time <= now - 2 { history.removeFirst() }
        let first = history[0]
        bytesPerSecond = Double(totalBytes - first.bytes) / (now - first.time)
        return bytesPerSecond
    }

    static func label(_ bytesPerSecond: Double) -> String {
        let bits = bytesPerSecond.isFinite ? max(0, bytesPerSecond) * 8 : 0
        if bits >= 1_000_000 { return String(format: "%.2f Mb/s", bits / 1_000_000) }
        return String(format: "%.0f kb/s", bits / 1_000)
    }
}
