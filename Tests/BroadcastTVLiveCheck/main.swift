import AppKit
import SwiftUI
import AVFoundation
import CoreVideo
import Foundation

@main struct BroadcastTVLiveCheck {
    @MainActor static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<1_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        preconditionFailure("Timed out waiting for continuous TV")
    }

    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: ".build/atsc-continuous/test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--retention" {
            try await checkRetention(ffmpeg: URL(fileURLWithPath: CommandLine.arguments[2]),
                                     input: URL(fileURLWithPath: CommandLine.arguments[3]), folder: root)
            return
        }
        try await checkHTTP(in: root.appendingPathComponent("http"))
        if CommandLine.arguments.count >= 3 {
            try await checkLive(ffmpeg: URL(fileURLWithPath: CommandLine.arguments[1]),
                                input: URL(fileURLWithPath: CommandLine.arguments[2]),
                                folder: root.appendingPathComponent("live"))
        }
    }

    static func checkRetention(ffmpeg: URL, input: URL, folder: URL) async throws {
        let source = try Data(contentsOf: input)
        let repeated = folder.appendingPathComponent("input.ts")
        var transport = Data()
        for _ in 0..<3 { transport.append(source) }
        try transport.write(to: repeated)
        let process = Process(); process.executableURL = ffmpeg
        process.arguments = BroadcastTVLiveStream.arguments(program: nil)
        process.currentDirectoryURL = folder
        let stdin = try FileHandle(forReadingFrom: repeated)
        let output = folder.appendingPathComponent("encoder.log")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let log = try FileHandle(forWritingTo: output)
        process.standardInput = stdin; process.standardOutput = log; process.standardError = log
        defer { try? stdin.close(); try? log.close() }
        try process.run()
        await Task.detached { process.waitUntilExit() }.value
        let details = try String(contentsOf: output, encoding: .utf8)
        precondition(process.terminationStatus == 0, details)
        let playlist = BroadcastTVLivePlaylist(try Data(contentsOf: folder.appendingPathComponent(BroadcastTVLiveStream.playlistName)))!
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { BroadcastTVLiveStream.isSegment($0.lastPathComponent) }
        precondition(playlist.sequence > BroadcastTVLiveStream.retainedSegments)
        precondition(playlist.segments.count == BroadcastTVLiveStream.retainedSegments)
        precondition(files.count <= BroadcastTVLiveStream.retainedSegments * 2 + 1)
        precondition(playlist.segments.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) })
        print("PASS: bounded HLS disk retention after \(playlist.sequence + playlist.segments.count) segments: \(playlist.segments.count) listed, \(files.count) media files retained")
    }

    static func checkHTTP(in folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let playlist = "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:2,\nsegment-000000000.ts\n"
        try Data(playlist.utf8).write(to: folder.appendingPathComponent("stream.m3u8"))
        let bytes = Data((0..<1024).map { UInt8($0 % 256) })
        try bytes.write(to: folder.appendingPathComponent("segment-000000000.ts"))
        try Data("private".utf8).write(to: folder.appendingPathComponent("live-player.log"))
        let server = BroadcastTVStreamServer(folder: folder)
        let url = try await server.start()
        defer { server.stop() }
        precondition(url.host == "127.0.0.1")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func request(_ target: URL, method: String = "GET", range: String? = nil) async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: target); request.httpMethod = method; request.timeoutInterval = 3
            if let range { request.setValue(range, forHTTPHeaderField: "Range") }
            let result = try await session.data(for: request)
            return (result.0, result.1 as! HTTPURLResponse)
        }
        let base = url.deletingLastPathComponent()
        let (data, response) = try await request(url)
        precondition(data == Data(playlist.utf8) && response.statusCode == 200 && response.mimeType == "application/vnd.apple.mpegurl")
        let (part, partial) = try await request(base.appendingPathComponent("segment-000000000.ts"), range: "bytes=10-19")
        precondition(part == bytes.subdata(in: 10..<20) && partial.statusCode == 206 && partial.value(forHTTPHeaderField: "Content-Range") == "bytes 10-19/1024")
        let (empty, head) = try await request(base.appendingPathComponent("segment-000000000.ts"), method: "HEAD")
        precondition(empty.isEmpty && head.statusCode == 200 && head.value(forHTTPHeaderField: "Content-Length") == "1024")
        for target in [base.appendingPathComponent("live-player.log"), url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("stream.m3u8"), base.appendingPathComponent("segment-000000001.ts")] {
            let (_, rejected) = try await request(target); precondition(rejected.statusCode == 404)
        }
        let (_, invalid) = try await request(base.appendingPathComponent("segment-000000000.ts"), range: "bytes=2000-3000")
        precondition(invalid.statusCode == 416)
        let outside = folder.deletingLastPathComponent().appendingPathComponent("outside.ts")
        try bytes.write(to: outside)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("segment-000000002.ts"), withDestinationURL: outside)
        let (_, symlink) = try await request(base.appendingPathComponent("segment-000000002.ts")); precondition(symlink.statusCode == 404)
        server.stop()
        do { _ = try await request(url); preconditionFailure("Stopped server still accepted playback") } catch {}
        precondition(BroadcastTVStreamServer.byteRange("bytes=-10", count: 1024) == 1014..<1024)
        precondition(BroadcastTVStreamServer.byteRange("bytes=1000-999999", count: 1024) == 1000..<1024)
        precondition(BroadcastTVStreamServer.byteRange("bytes=0-1,3-4", count: 1024) == nil)
        precondition(BroadcastTVLivePlaylist(Data(playlist.utf8))?.segments == ["segment-000000000.ts"])
        precondition(BroadcastTVLivePlaylist(Data(playlist.replacingOccurrences(of: "segment-000000000.ts", with: "../outside.ts").utf8)) == nil)
        print("PASS: loopback HLS serving, private URL scope, GET/HEAD/ranges, missing-file and symlink isolation, playlist validation and port cleanup")
    }

    @MainActor static func checkLive(ffmpeg: URL, input: URL, folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let process = Process(); process.executableURL = ffmpeg
        process.arguments = ["-re"] + BroadcastTVLiveStream.arguments(program: nil)
        process.currentDirectoryURL = folder
        let stdin = try FileHandle(forReadingFrom: input)
        let logURL = folder.appendingPathComponent("encoder.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        process.standardInput = stdin; process.standardOutput = log; process.standardError = log
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = BroadcastTVLivePlayback(), player = AVQueuePlayer()
        player.isMuted = true
        let host = NSHostingView(rootView: BroadcastTVPlayerView(player: player).frame(width: 640, height: 360))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer {
            model.stop()
            window.contentView = nil; window.close()
            if process.isRunning { process.terminate() }; process.waitUntilExit()
            try? stdin.close(); try? log.close()
        }
        try await model.start(player: player, folder: folder, label: "Test TV")
        let url = model.streamURL!
        try process.run()
        try await wait { player.currentItem != nil }
        let item = player.currentItem!
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        try await wait { item.status != .unknown }
        precondition(item.status == .readyToPlay, item.error?.localizedDescription ?? "HLS failed")
        try await wait { player.timeControlStatus == .playing }
        precondition(item.duration.isIndefinite, "Live HLS appeared as another short clip")
        precondition(item.canUseNetworkResourcesForLiveStreamingWhilePaused)
        var previous = -Double.infinity, firstTime: Double?, lastTime = 0.0, frames = 0
        var lastFrame: ContinuousClock.Instant?, maxFrameGap = 0.0
        let deadline = ContinuousClock.now + .seconds(11)
        while ContinuousClock.now < deadline {
            precondition(player.currentItem === item && player.items().count == 1 && model.problem == nil)
            let time = item.currentTime().seconds
            precondition(time + 0.03 >= previous, "HLS playback clock reset at a segment boundary")
            previous = time; firstTime = firstTime ?? time; lastTime = time
            if output.hasNewPixelBuffer(forItemTime: item.currentTime()),
               output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) != nil {
                frames += 1
                if let lastFrame {
                    let elapsed = lastFrame.duration(to: .now).components
                    maxFrameGap = max(maxFrameGap, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
                }
                lastFrame = .now
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(lastTime - firstTime! > 8 && frames > 150 && maxFrameGap < 0.3)
        player.pause()
        try await wait { model.status.contains("paused") }
        let paused = item.currentTime().seconds
        let pausedEnd = item.seekableTimeRanges.last.map { CMTimeRangeGetEnd($0.timeRangeValue).seconds } ?? 0
        try await wait {
            let end = item.seekableTimeRanges.last.map { CMTimeRangeGetEnd($0.timeRangeValue).seconds } ?? 0
            return end > pausedEnd + 1
        }
        precondition(abs(item.currentTime().seconds - paused) < 0.1, "Playlist updates resumed user-paused playback")
        model.goLive()
        try await wait { player.timeControlStatus == .playing }
        precondition(player.currentItem === item)
        model.stop()
        precondition(player.currentItem == nil && model.streamURL == nil)
        do { _ = try await URLSession.shared.data(from: url); preconditionFailure("Live playback server leaked") } catch {}
        print("PASS: one HLS player item, continuous clock across at least four segment boundaries, \(frames) new decoded frames (maximum gap \(Int(maxFrameGap * 1_000)) ms), pause/Go Live and complete stop cleanup")
    }
}
