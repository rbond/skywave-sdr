import Foundation

/// A phone-owned query/view token. Receiver routing remains the existing remote
/// receiver choice contract; no hardware connection or tuning is requested here.
struct RemoteSongIdentificationRequest: Codable, Equatable, Sendable {
    var id: UUID
    var receiverID: String
    var frequency: UInt32
    var mode: String

    init(id: UUID = UUID(), receiverID: String, frequency: UInt32, mode: String) {
        self.id = id; self.receiverID = receiverID; self.frequency = frequency; self.mode = mode
    }

    var valid: Bool {
        !receiverID.isEmpty && receiverID.utf8.count <= 512 && frequency > 0
            && !mode.isEmpty && mode.utf8.count <= 80
    }
}

enum RemoteSongIdentificationPhase: String, Codable, Sendable {
    case unavailable, ready, listening, matched, noMatch, failed
}

/// Bounded display data only. The OpenAI credential and PCM remain on the Mac.
struct RemoteSongIdentificationState: Codable, Equatable, Sendable {
    var id: UUID
    var receiverID: String
    var phase: RemoteSongIdentificationPhase
    var message: String
    var result: SongIdentificationResult?
    var details: String?
    var detailsLoading: Bool
    var detailsError: String?
    var hasOpenAIKey: Bool

    init(id: UUID, receiverID: String, phase: RemoteSongIdentificationPhase = .ready,
         message: String = "Identify the song on this live receiver.",
         result: SongIdentificationResult? = nil, details: String? = nil,
         detailsLoading: Bool = false, detailsError: String? = nil, hasOpenAIKey: Bool = false) {
        self.id = id; self.receiverID = receiverID; self.phase = phase; self.message = message
        self.result = result; self.details = details; self.detailsLoading = detailsLoading
        self.detailsError = detailsError; self.hasOpenAIKey = hasOpenAIKey
    }

    var valid: Bool {
        guard !receiverID.isEmpty, receiverID.utf8.count <= 512,
              message.utf8.count <= 2048, details.map({ $0.utf8.count <= 24_000 }) ?? true,
              detailsError.map({ $0.utf8.count <= 2048 }) ?? true,
              (phase == .matched) == (result != nil),
              result != nil || (details == nil && !detailsLoading && detailsError == nil) else { return false }
        guard let result else { return true }
        let source = result.source, match = result.match
        return !source.receiverID.isEmpty && source.receiverID.utf8.count <= 512
            && source.receiverName.utf8.count <= 320 && source.frequency > 0
            && !source.mode.isEmpty && source.mode.utf8.count <= 80 && source.program < 8
            && result.matchedAt.timeIntervalSinceReferenceDate.isFinite
            && !match.id.isEmpty && match.id.utf8.count <= 1024
            && !match.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && match.title.utf8.count <= 2048 && (match.artist.map({ $0.utf8.count <= 2048 }) ?? true)
            && match.genres.count <= 12 && match.genres.allSatisfy({ $0.utf8.count <= 320 })
            && Self.validURL(match.artworkURL) && Self.validURL(match.appleMusicURL) && Self.validURL(match.shazamURL)
    }

    private static func validURL(_ url: URL?) -> Bool {
        guard let url else { return true }
        return url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
            && url.user == nil && url.password == nil && url.absoluteString.utf8.count <= 4096
    }
}
