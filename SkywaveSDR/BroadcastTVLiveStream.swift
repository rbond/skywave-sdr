import Foundation

enum BroadcastTVLiveStream {
    static let playlistName = "stream.m3u8"
    static let bufferedSegments = 3
    static let retainedSegments = 12

    static func arguments(program: Int?) -> [String] {
        let stream = program.map { "0:p:\($0)" } ?? "0"
        return [
            "-hide_banner", "-loglevel", "fatal", "-nostdin", "-y", "-f", "mpegts",
            "-probesize", "4000000", "-analyzeduration", "3000000", "-dts_delta_threshold", "2", "-i", "pipe:0",
            "-map", "\(stream):v:0", "-map", "\(stream):a:0?",
            "-vf", "yadif=deint=interlaced", "-c:v", "libx264", "-threads", "2", "-preset", "ultrafast",
            "-pix_fmt", "yuv420p", "-fps_mode", "vfr", "-flags", "+cgop",
            "-force_key_frames", "expr:gte(t,n_forced*2)", "-c:a", "aac",
            "-f", "hls", "-hls_time", "2", "-hls_list_size", String(retainedSegments),
            "-hls_delete_threshold", String(retainedSegments),
            "-hls_flags", "delete_segments+independent_segments+temp_file+program_date_time",
            "-hls_segment_filename", "segment-%09d.ts", playlistName
        ]
    }

    static func isSegment(_ name: String) -> Bool {
        guard name.hasPrefix("segment-"), name.hasSuffix(".ts") else { return false }
        let digits = name.dropFirst(8).dropLast(3)
        return digits.count == 9 && digits.utf8.allSatisfy { (48...57).contains($0) }
    }
}

struct BroadcastTVLivePlaylist {
    let sequence: Int
    let segments: [String]

    init?(_ data: Data) {
        guard data.count <= 65_536, let text = String(data: data, encoding: .utf8),
              text.hasPrefix("#EXTM3U") else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let header = lines.first(where: { $0.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") }),
              let sequence = Int(header.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)), sequence >= 0 else { return nil }
        let segments = lines.filter { !$0.hasPrefix("#") && !$0.isEmpty }
        guard segments.allSatisfy(BroadcastTVLiveStream.isSegment) else { return nil }
        self.sequence = sequence; self.segments = segments
    }
}
