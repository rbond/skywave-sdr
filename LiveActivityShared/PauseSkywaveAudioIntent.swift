import AppIntents
import Foundation

/// AudioPlaybackIntent executes in the containing app, where the live client
/// owns playback. The extension never opens its own network/radio connection.
struct PauseSkywaveAudioIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Pause Skywave Audio"
    static var description = IntentDescription("Pause the current Skywave audio stream.")
    static var isDiscoverable = false
    static var openAppWhenRun = false
    @Parameter(title: "Listening session") var sessionID: String

    init() { sessionID = "" }
    init(sessionID: UUID) { self.sessionID = sessionID.uuidString }
    @MainActor func perform() async throws -> some IntentResult {
        RemoteActivityActions.pause?(sessionID)
        return .result()
    }
}

@MainActor enum RemoteActivityActions {
    static var pause: ((String) -> Void)?
}
