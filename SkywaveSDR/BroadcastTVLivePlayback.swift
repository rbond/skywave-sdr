import AVFoundation
import Combine
import Foundation

/// One AVPlayerItem for an entire live session. AVFoundation follows the HLS
/// timeline and buffers segment boundaries without creating new player items.
@MainActor final class BroadcastTVLivePlayback: ObservableObject {
    @Published private(set) var status = "Waiting for live TV."
    @Published private(set) var packetErrorPercent: Double?
    @Published private(set) var problem: String?
    @Published private(set) var streamURL: URL?
    private weak var player: AVQueuePlayer?
    private var item: AVPlayerItem?
    private var server: BroadcastTVStreamServer?
    private var task: Task<Void, Never>?
    private var run: UUID?

    deinit { task?.cancel(); server?.stop() }

    func start(player: AVQueuePlayer, folder: URL, label: String) async throws {
        stop()
        let id = UUID(); run = id
        self.player = player; problem = nil; packetErrorPercent = nil
        status = "Looking for a TV signal · \(label)"
        let server = BroadcastTVStreamServer(folder: folder); self.server = server
        do {
            let url = try await server.start()
            guard run == id, !Task.isCancelled else { server.stop(); throw CancellationError() }
            streamURL = url
            task = Task { [weak self] in
                while !Task.isCancelled {
                    guard self?.run == id else { return }
                    self?.refresh(folder: folder, url: url, label: label)
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                }
            }
        } catch {
            server.stop()
            if run == id { self.server = nil; self.player = nil; run = nil }
            throw error
        }
    }

    func stop() {
        run = nil; task?.cancel(); task = nil
        if let item, player?.currentItem === item { player?.pause(); player?.removeAllItems() }
        item = nil; player = nil
        server?.stop(); server = nil; streamURL = nil
    }

    func goLive() {
        guard let player, let range = item?.seekableTimeRanges.last?.timeRangeValue else { return }
        let target = CMTimeMaximum(range.start, CMTimeSubtract(CMTimeRangeGetEnd(range), CMTime(seconds: 6, preferredTimescale: 600)))
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    private func refresh(folder: URL, url: URL, label: String) {
        struct Health: Decodable { let packetErrorPercent: Double }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("transport.json")),
           let health = try? JSONDecoder().decode(Health.self, from: data),
           health.packetErrorPercent.isFinite, (0...100).contains(health.packetErrorPercent),
           packetErrorPercent != health.packetErrorPercent { packetErrorPercent = health.packetErrorPercent }
        guard let player else { return }
        if item == nil {
            let playlist = (try? Data(contentsOf: folder.appendingPathComponent(BroadcastTVLiveStream.playlistName)))
                .flatMap(BroadcastTVLivePlaylist.init)
            guard let playlist, playlist.segments.count >= BroadcastTVLiveStream.bufferedSegments else {
                status = packetErrorPercent == nil ? "Waiting for ATSC lock · \(label)" : "Buffering live TV · \(label)"
                return
            }
            let item = AVPlayerItem(url: url)
            item.preferredForwardBufferDuration = 4
            // Keep the moving seekable window fresh so Go Live still works
            // after a pause outlasts the retained media window.
            item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
            self.item = item
            player.replaceCurrentItem(with: item)
            player.play()
        }
        if item?.status == .failed {
            if problem == nil {
                if let error = item?.error { SkywaveLog.failure(.decoder, "Live TV playback failed.", error) }
                problem = "Live TV playback stopped. Stop and start Watch Live again."
            }
            status = problem!; return
        }
        switch player.timeControlStatus {
        case .playing: status = "Watching live · \(label)"
        case .paused: status = "Live playback paused · \(label)"
        default: status = "Buffering live TV · \(label)"
        }
    }
}
