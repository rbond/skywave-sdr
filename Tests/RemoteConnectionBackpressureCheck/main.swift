import Foundation
import Network

@main @MainActor
struct BackpressureChecks {
    static func ready() async throws -> (RemoteConnection, NWConnection) {
        let raw = NWConnection(), peer = RemoteConnection(raw)
        peer.start()
        let deadline = Date().addingTimeInterval(3)
        while !peer.ready {
            precondition(Date() < deadline, "Transport did not become ready")
            try await Task.sleep(for: .milliseconds(5))
        }
        return (peer, raw)
    }

    static func main() async throws {
        let (peer, raw) = try await ready()
        defer { peer.close(nil) }
        let large = RemoteMessage.failure(String(repeating: "x", count: 20_000))
        let update = RemoteMessage.failure("unchanged digital/song state")
        let resume = raw.pauseWorker()
        precondition(peer.send(large))
        precondition(peer.send(update, droppingIfBusy: true), "An idle transport should admit the update")
        resume.signal(); raw.drainWorker()
        precondition(raw.sentData.count == 2,
                     "An admitted update must still be sent when an earlier queued frame creates congestion")
        let updateFrame = try SkywaveRemote.frame(update)
        precondition(raw.sentData[1] == updateFrame)
        let count = raw.sentData.count
        precondition(!peer.send(update, droppingIfBusy: true), "Congestion must reject synchronously so callers retry")
        raw.drainWorker()
        precondition(raw.sentData.count == count)
        raw.completeSends()
        let bytes = raw.sentData.reduce(UInt64(0)) { $0 + UInt64($1.count) }
        precondition(peer.transmittedByteCount == bytes)
        precondition(peer.send(update, droppingIfBusy: true), "The unchanged update must be retryable after recovery")
        raw.drainWorker()
        precondition(raw.sentData.count == count + 1)
        raw.completeSends()
        print("PASS: accepted updates survive subsequent congestion; busy admission returns false; unchanged state retries after recovery")

        let (pendingPeer, pendingRaw) = try await ready()
        defer { pendingPeer.close(nil) }
        let pendingResume = pendingRaw.pauseWorker()
        for _ in 0..<3 { precondition(pendingPeer.send(.ping, droppingIfBusy: true)) }
        precondition(!pendingPeer.send(.ping, droppingIfBusy: true), "Only three busy-droppable tasks may wait for the worker")
        pendingResume.signal(); pendingRaw.drainWorker()
        precondition(pendingRaw.sentData.count == 3)
        pendingRaw.completeSends()
        let allResume = pendingRaw.pauseWorker()
        for _ in 0..<128 { precondition(pendingPeer.send(.ping)) }
        precondition(!pendingPeer.send(.ping), "All sends retain the 128-task admission cap")
        allResume.signal(); pendingRaw.drainWorker()
        precondition(pendingRaw.sentData.count == 131)
        pendingRaw.completeSends()
        print("PASS: droppable and total pending-task caps remain bounded")

        let (overflowPeer, overflowRaw) = try await ready()
        defer { overflowPeer.close(nil) }
        var closeReason: String?
        overflowPeer.onClose = { closeReason = $0 }
        let overflowResume = overflowRaw.pauseWorker()
        let oversizedQueue = RemoteMessage.failure(String(repeating: "x", count: 200_000))
        for _ in 0..<3 { precondition(overflowPeer.send(oversizedQueue)) }
        overflowResume.signal(); overflowRaw.drainWorker()
        precondition(overflowRaw.isCancelled && overflowRaw.sentData.count == 2,
                     "A slow connection must close before exceeding 512 KiB of outstanding frames")
        let closeDeadline = Date().addingTimeInterval(3)
        while !overflowPeer.closed {
            precondition(Date() < closeDeadline, "Overflow close was not delivered")
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(closeReason == "The remote connection is too slow. Reconnect to try again.")
        precondition(!overflowPeer.send(.ping))
        overflowRaw.completeSends()
        precondition(overflowPeer.transmittedByteCount == overflowRaw.sentData.reduce(0) { $0 + UInt64($1.count) })
        peer.close(nil)
        precondition(!peer.send(.ping, droppingIfBusy: true), "Closed connections reject immediately")
        print("PASS: outstanding-byte overflow closes explicitly; completions remain balanced; closed sends reject")
    }
}
