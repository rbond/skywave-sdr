import Foundation

// Minimal compile-time surface used by the production coordinator. These stubs
// deliberately expose no tuning, recording, playback or network operations.
protocol ScanRadio: AnyObject {
    func setSongAudioTap(_ receive: (@Sendable (SongAudioFrame) -> Void)?)
}

enum ReceiverMode: String, Sendable {
    case broadcastFM = "Broadcast FM"
    case broadcastAM = "Broadcast AM"
    case hdRadio = "HD Radio"
    case amateurUSB = "Amateur USB"
}

struct SongAudioFrame: Sendable {
    let samples: [Float]
    let sampleRate: Int
    let frequency: UInt32
    let mode: ReceiverMode
    let program: UInt32
    let generation: Int
}

// The injected fakes below are used by every test. Default implementations are
// supplied only so the production initializer and its protocol extensions link.
final class ShazamSongRecognizer: @unchecked Sendable {
    func start(requestID: UUID, completion: @escaping @Sendable (UUID, Result<SongMatch, SongRecognitionError>) -> Void) {}
    func append(samples: [Float], sampleRate: Int, requestID: UUID) {}
    func cancel(requestID: UUID) {}
}
struct OpenAISongDetailsClient: Sendable {
    func details(for match: SongMatch, key: String) async throws -> String {
        throw CheckFailure("Unexpected use of the default details client")
    }
}
enum SongCredentialStore {
    static func load() throws -> String? { nil }
}

struct CheckFailure: Error, CustomStringConvertible, Sendable {
    let description: String
    init(_ description: String) { self.description = description }
}

final class FakeRadio: ScanRadio, @unchecked Sendable {
    private let lock = NSLock()
    private var tap: (@Sendable (SongAudioFrame) -> Void)?

    var attached: Bool { lock.withLock { tap != nil } }

    func setSongAudioTap(_ receive: (@Sendable (SongAudioFrame) -> Void)?) {
        lock.withLock { tap = receive }
    }

    func emit(_ frame: SongAudioFrame) {
        let receive = lock.withLock { tap }
        receive?(frame)
    }
}

final class ControlledRecognizer: SongRecognizing, @unchecked Sendable {
    struct Append: Sendable {
        let samples: [Float]
        let sampleRate: Int
        let requestID: UUID
    }
    private let lock = NSLock()
    private var completions: [UUID: @Sendable (UUID, Result<SongMatch, SongRecognitionError>) -> Void] = [:]
    private var startedIDs: [UUID] = []
    private var cancelledIDs: [UUID] = []
    private var receivedFrames: [Append] = []

    var starts: [UUID] { lock.withLock { startedIDs } }
    var cancellations: [UUID] { lock.withLock { cancelledIDs } }
    var frames: [Append] { lock.withLock { receivedFrames } }

    func start(requestID: UUID, completion: @escaping @Sendable (UUID, Result<SongMatch, SongRecognitionError>) -> Void) {
        lock.withLock { startedIDs.append(requestID); completions[requestID] = completion }
    }
    func append(samples: [Float], sampleRate: Int, requestID: UUID) {
        lock.withLock { receivedFrames.append(Append(samples: samples, sampleRate: sampleRate, requestID: requestID)) }
    }
    func cancel(requestID: UUID) { lock.withLock { cancelledIDs.append(requestID) } }

    // Keep completions after cancel: a real provider may already have queued a
    // reply when cancellation happens. Tests must exercise that race.
    func deliver(_ requestID: UUID, _ response: Result<SongMatch, SongRecognitionError>) {
        let completion = lock.withLock { completions[requestID] }
        completion?(requestID, response)
    }
}

actor ControlledDetails: SongDetailsProviding {
    struct Call: Sendable {
        let matchID: String
        let key: String
    }
    private(set) var calls: [Call] = []
    private var pending: [String: CheckedContinuation<String, Error>] = [:]

    func details(for match: SongMatch, key: String) async throws -> String {
        calls.append(Call(matchID: match.id, key: key))
        return try await withCheckedThrowingContinuation { pending[match.id] = $0 }
    }

    // Ignore task cancellation intentionally, simulating an external operation
    // whose response reaches the coordinator after the request was replaced.
    func complete(_ matchID: String, with text: String) {
        pending.removeValue(forKey: matchID)?.resume(returning: text)
    }
}

@MainActor final class TargetBox {
    var target: SongListeningTarget
    init(_ target: SongListeningTarget) { self.target = target }
}

@MainActor final class Fixture {
    let radio: FakeRadio
    let recognizer: ControlledRecognizer
    let details: ControlledDetails
    let box: TargetBox
    let store: SongIdentificationStore

    init(key: String? = nil, timeout: Duration = .seconds(5), mode: ReceiverMode = .broadcastFM) {
        let radio = FakeRadio()
        let recognizer = ControlledRecognizer()
        let details = ControlledDetails()
        let source = SongSourceContext(receiverID: "sdr:first", receiverName: "Test SDR",
            frequency: 101_100_000, mode: mode.rawValue, program: 0, tuneEpoch: 7)
        let box = TargetBox(SongListeningTarget(radio: radio, source: source, unavailableReason: nil))
        self.radio = radio; self.recognizer = recognizer; self.details = details; self.box = box
        self.store = SongIdentificationStore(recognizer: recognizer, detailsClient: details,
            loadKey: { key }, recognitionTimeout: timeout, observeLifecycle: false)
        store.bindSource { box.target }
    }

    func frame(frequency: UInt32? = nil, generation: Int? = nil,
               mode: ReceiverMode? = nil, program: UInt32? = nil, sampleRate: Int = 48_000) -> SongAudioFrame {
        let source = box.target.source!
        return SongAudioFrame(samples: [0.25, -0.125, 0.5, 0.375], sampleRate: sampleRate,
            frequency: frequency ?? source.frequency,
            mode: mode ?? ReceiverMode(rawValue: source.mode)!,
            program: program ?? source.program, generation: generation ?? source.tuneEpoch)
    }
}
