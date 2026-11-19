import AppKit
import AVFoundation
import AVKit
import CoreVideo
import SwiftUI

@MainActor private final class PlayerModel: ObservableObject {
    @Published var player = AVQueuePlayer()
    @Published var visible = true
}

private struct PlayerHarness: View {
    @ObservedObject var model: PlayerModel
    var body: some View {
        if model.visible { BroadcastTVPlayerView(player: model.player).clipShape(RoundedRectangle(cornerRadius: 12)) }
    }
}

@main struct BroadcastTVPlayerCheck {
    @MainActor private static func playerView(in root: NSView) -> AVPlayerView? {
        if let player = root as? AVPlayerView { return player }
        return root.subviews.lazy.compactMap { playerView(in: $0) }.first
    }

    @MainActor private static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        preconditionFailure("Timed out waiting for native TV playback")
    }

    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = PlayerModel()
        model.player.isMuted = true
        let host = NSHostingView(rootView: PlayerHarness(model: model).frame(width: 640, height: 360))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            model.player.pause(); model.player.removeAllItems()
            window.contentView = nil; window.close()
        }
        host.layoutSubtreeIfNeeded()
        try await wait { playerView(in: host) != nil }
        let native = playerView(in: host)!
        precondition(native.player === model.player)
        precondition(native.controlsStyle == .floating && native.videoGravity == .resizeAspect)
        precondition(native.showsFullScreenToggleButton && native.allowsPictureInPicturePlayback)
        precondition(NSClassFromString("AVPlayerView") != nil)

        let replacement = AVQueuePlayer()
        replacement.isMuted = true
        model.player = replacement
        try await wait { native.player === replacement }
        model.visible = false
        try await wait { native.player == nil }
        model.visible = true
        try await wait { playerView(in: host)?.player === replacement }
        print("PASS: native player creation, playback controls, player replacement, view teardown and recreation")

        let files = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        if files.count >= 2 {
            let first = AVPlayerItem(url: files[0]), second = AVPlayerItem(url: files[1])
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            first.add(output)
            replacement.insert(first, after: nil)
            replacement.insert(second, after: first)
            replacement.play()
            try await wait { first.status != .unknown }
            precondition(first.status == .readyToPlay, first.error?.localizedDescription ?? "The first video segment failed")
            var frame: CVPixelBuffer?
            try await wait {
                frame = output.copyPixelBuffer(forItemTime: first.currentTime(), itemTimeForDisplay: nil)
                return frame != nil
            }
            precondition(CVPixelBufferGetWidth(frame!) > 0 && CVPixelBufferGetHeight(frame!) > 0)
            replacement.advanceToNextItem()
            replacement.play()
            try await wait { second.status != .unknown && second.currentTime().seconds > 0.1 }
            precondition(second.status == .readyToPlay && replacement.error == nil)
            print("PASS: two video segments loaded, a decoded pixel buffer received, and queued playback advanced without a radio or audible audio")
        }
    }
}
