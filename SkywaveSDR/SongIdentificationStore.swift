import AppKit
import Combine
import Foundation

enum SongIdentificationPhase: String, Sendable {
    case unavailable, ready, listening, matched, noMatch, failed
}

protocol SongRecognizing: AnyObject, Sendable {
    func start(requestID: UUID, completion: @escaping @Sendable (UUID, Result<SongMatch, SongRecognitionError>) -> Void)
    func append(samples: [Float], sampleRate: Int, requestID: UUID)
    func cancel(requestID: UUID)
}
extension ShazamSongRecognizer: SongRecognizing {}

protocol SongDetailsProviding: Sendable {
    func details(for match: SongMatch, key: String) async throws -> String
}
extension OpenAISongDetailsClient: SongDetailsProviding {}

/// The service consumes an existing receiver. Neither this model nor its future
/// Remote adapter opens hardware, tunes, or changes a playback subscription.
struct SongListeningTarget {
    var radio: (any ScanRadio)?
    var source: SongSourceContext?
    var unavailableReason: String?
}

@MainActor
final class SongIdentificationStore: ObservableObject {
    static let shared = SongIdentificationStore()

    @Published private(set) var source: SongSourceContext?
    @Published private(set) var phase: SongIdentificationPhase = .unavailable
    @Published private(set) var message = "Start live FM, AM or HD Radio in Receiver Desk."
    @Published private(set) var result: SongIdentificationResult?
    @Published private(set) var details: String?
    @Published private(set) var detailsLoading = false
    @Published private(set) var detailsError: String?
    @Published private(set) var hasOpenAIKey = false
    @Published private(set) var credentialError: String?

    private let recognizer: any SongRecognizing
    private let detailsClient: any SongDetailsProviding
    private let loadKey: @MainActor () throws -> String?
    private let recognitionTimeout: Duration
    private var sourceProvider: (@MainActor () -> SongListeningTarget)?
    private var engineIdentity: ObjectIdentifier?
    private var activeRequest: (id: UUID, context: SongSourceContext)?
    private var attachedRadio: (any ScanRadio)?
    private var monitorTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var detailsTask: Task<Void, Never>?
    private var sleepObserver: NSObjectProtocol?
    private var quitObserver: NSObjectProtocol?

    init(recognizer: any SongRecognizing = ShazamSongRecognizer(),
         detailsClient: any SongDetailsProviding = OpenAISongDetailsClient(),
         loadKey: @escaping @MainActor () throws -> String? = { try SongCredentialStore.load() },
         recognitionTimeout: Duration = .seconds(20), observeLifecycle: Bool = true) {
        self.recognizer = recognizer
        self.detailsClient = detailsClient
        self.loadKey = loadKey
        self.recognitionTimeout = recognitionTimeout
        refreshCredentials()
        if observeLifecycle {
            sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.invalidateResult() }
                }
            quitObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.unbindSource() }
                }
        }
    }

    func bindSource(_ provider: @escaping @MainActor () -> SongListeningTarget) {
        sourceProvider = provider
        refreshSource()
        guard monitorTask == nil else { return }
        monitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self else { return }
                self.refreshSource()
            }
        }
    }

    func unbindSource() {
        monitorTask?.cancel(); monitorTask = nil
        sourceProvider = nil
        refreshSource()
    }

    /// Also called immediately before accepting asynchronous work, so a retune
    /// cannot win the interval between the low-rate UI monitor's observations.
    func refreshSource() {
        let target = sourceProvider?() ?? SongListeningTarget(unavailableReason: "Open Receiver Desk and start live FM, AM or HD Radio.")
        let identity = target.radio.map { ObjectIdentifier($0 as AnyObject) }
        let changed = target.source != source || identity != engineIdentity
        if changed || target.unavailableReason != nil {
            if activeRequest != nil || result != nil || detailsLoading { invalidateResult() }
            if source != target.source { source = target.source }
            engineIdentity = identity
        }
        if let reason = target.unavailableReason {
            if phase != .unavailable { phase = .unavailable }
            if message != reason { message = reason }
        } else if changed || phase == .unavailable {
            phase = .ready
            message = "Identify the song on this live receiver."
        }
    }

    func identify() {
        refreshSource()
        guard phase != .unavailable, let context = source,
              let target = sourceProvider?(), target.unavailableReason == nil,
              let radio = target.radio else { return }
        stopRecognition()
        cancelDetails()
        result = nil; details = nil; detailsError = nil
        let id = UUID()
        activeRequest = (id, context)
        attachedRadio = radio
        phase = .listening
        message = "Listening to the live receiver. Your music keeps playing."
        recognizer.start(requestID: id) { [weak self] requestID, response in
            Task { @MainActor [weak self] in self?.finish(requestID: requestID, response: response) }
        }
        let recognizer = self.recognizer
        let subscribed = SongAudioBroker.shared.add(radio: radio, id: id) { frame in
            guard frame.generation == context.tuneEpoch, frame.frequency == context.frequency,
                  frame.mode.rawValue == context.mode,
                  frame.mode != .hdRadio || frame.program == context.program else { return }
            recognizer.append(samples: frame.samples, sampleRate: frame.sampleRate, requestID: id)
        }
        guard subscribed else {
            finish(requestID: id, response: .failure(.unavailable("Song identification is busy. Wait for another request to finish, then try again.")))
            return
        }
        let timeout = recognitionTimeout
        timeoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.finish(requestID: id, response: .failure(.noMatch))
        }
    }

    func cancel() {
        stopRecognition()
        cancelDetails()
        if phase == .listening {
            phase = .ready
            message = "Identification cancelled."
        }
        refreshSource()
    }

    private func finish(requestID: UUID, response: Result<SongMatch, SongRecognitionError>) {
        refreshSource()
        guard let request = activeRequest, request.id == requestID, request.context == source else { return }
        stopRecognition()
        switch response {
        case .success(let match):
            result = SongIdentificationResult(requestID: requestID, source: request.context, match: match, matchedAt: Date())
            phase = .matched
            message = "Matched by Shazam"
        case .failure(.noMatch):
            phase = .noMatch
            message = "No song matched. Try again during a clearer section of music."
        case .failure(let error):
            phase = .failed
            message = error.localizedDescription
        }
    }

    func requestDetails() {
        refreshSource()
        refreshCredentials()
        guard let result, result.source == source, !detailsLoading, details == nil else { return }
        let key: String
        do {
            guard let saved = try loadKey(), !saved.isEmpty else {
                detailsError = "Add an OpenAI API key in Settings to read song details."
                return
            }
            key = saved
        } catch {
            detailsError = "Couldn’t read the OpenAI key from Keychain. Open Settings to check it."
            return
        }
        detailsError = nil; detailsLoading = true
        let client = detailsClient
        detailsTask = Task { @MainActor [weak self] in
            do {
                let text = try await client.details(for: result.match, key: key)
                guard !Task.isCancelled, let self else { return }
                self.refreshSource()
                guard self.result?.requestID == result.requestID, self.source == result.source else { return }
                self.details = text
                self.detailsLoading = false
                self.detailsTask = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.refreshSource()
                guard self.result?.requestID == result.requestID else { return }
                self.detailsError = error.localizedDescription
                self.detailsLoading = false
                self.detailsTask = nil
            }
        }
    }

    func refreshCredentials() {
        do {
            hasOpenAIKey = try loadKey()?.isEmpty == false
            credentialError = nil
        } catch {
            hasOpenAIKey = false
            credentialError = "Couldn’t read the OpenAI key from this Mac’s Keychain."
        }
        if !hasOpenAIKey { cancelDetails(); details = nil }
    }

    private func stopRecognition() {
        if let request = activeRequest {
            if let radio = attachedRadio { SongAudioBroker.shared.remove(radio: radio, id: request.id) }
            recognizer.cancel(requestID: request.id)
        }
        attachedRadio = nil
        activeRequest = nil
        timeoutTask?.cancel(); timeoutTask = nil
    }

    private func cancelDetails() {
        detailsTask?.cancel(); detailsTask = nil
        detailsLoading = false
    }

    private func invalidateResult() {
        stopRecognition()
        cancelDetails()
        result = nil; details = nil; detailsError = nil
        phase = source == nil ? .unavailable : .ready
        message = "Identify the song on this live receiver."
    }
}
