import Foundation

/// The exact live receiver session that supplied a song query. Keep this model
/// independent of ShazamKit so a future paired client can display the same result.
struct SongSourceContext: Codable, Equatable, Sendable {
    var receiverID: String
    var receiverName: String
    var frequency: UInt32
    var mode: String
    var program: UInt32
    var tuneEpoch: Int

    init(receiverID: String, receiverName: String = "Receiver", frequency: UInt32,
         mode: String, program: UInt32 = 0, tuneEpoch: Int = 0) {
        self.receiverID = receiverID
        self.receiverName = receiverName
        self.frequency = frequency
        self.mode = mode
        self.program = program
        self.tuneEpoch = tuneEpoch
    }
}

struct SongMatch: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var artist: String?
    var artworkURL: URL?
    var appleMusicURL: URL?
    var shazamURL: URL?
    var genres: [String]

    init(id: String = UUID().uuidString, title: String, artist: String? = nil,
         artworkURL: URL? = nil, appleMusicURL: URL? = nil, shazamURL: URL? = nil,
         genres: [String] = []) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artworkURL = artworkURL
        self.appleMusicURL = appleMusicURL
        self.shazamURL = shazamURL
        self.genres = genres
    }
}

struct SongIdentificationResult: Codable, Equatable, Sendable {
    var requestID: UUID
    var source: SongSourceContext
    var match: SongMatch
    var matchedAt: Date

    init(requestID: UUID, source: SongSourceContext, match: SongMatch, matchedAt: Date = Date()) {
        self.requestID = requestID
        self.source = source
        self.match = match
        self.matchedAt = matchedAt
    }
}

enum SongRecognitionError: Error, LocalizedError, Sendable {
    case noMatch
    case invalidAudio
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .noMatch:
            "No song matched. Try again during a clearer section of the music."
        case .invalidAudio:
            "The receiver audio could not be used for song identification. Try again while live music is playing."
        case .unavailable(let message):
            message
        }
    }
}
