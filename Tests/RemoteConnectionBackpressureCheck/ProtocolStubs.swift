import Foundation

// The transport needs only a Codable message and framing for this focused check.
// Production codec/TLS interoperability is covered by RemoteCheck and lifecycle.
struct RemoteAudioChunk: Codable, Sendable { let pcm: Data }
enum RemoteMessage: Codable, Sendable { case ping, failure(String), audio(RemoteAudioChunk) }
enum RemoteError: LocalizedError {
    case invalidFrame
    var errorDescription: String? { "Invalid frame" }
}
enum SkywaveRemote {
    static func frame(_ message: RemoteMessage) throws -> Data {
        let payload = try JSONEncoder().encode(message)
        guard payload.count <= 262_144 else { throw RemoteError.invalidFrame }
        var size = UInt32(payload.count).bigEndian
        var data = withUnsafeBytes(of: &size) { Data($0) }
        data.append(payload)
        return data
    }
    static func frameSize(_ header: Data) throws -> Int {
        guard header.count == 4 else { throw RemoteError.invalidFrame }
        let size = header.reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0, size <= 262_144 else { throw RemoteError.invalidFrame }
        return size
    }
}
