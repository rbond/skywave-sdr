import Foundation
import AVFAudio
import ShazamKit

/// One live query at a time. All conversion and ShazamKit work happen on this
/// worker queue; the receiver callback only enqueues a bounded, immutable block.
final class ShazamSongRecognizer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "skywave.song-identification.shazam", qos: .utility)
    private let ingressLock = NSLock()
    private var ingressID: UUID?
    private var ingressGeneration = UUID()
    private var queuedSamples = 0
    private var acceptingAudio = false
    private let maximumQueuedSamples = 384_000 // Four seconds of stereo 48 kHz Float PCM.
    private var active: Query?

    init() {}

    func start(requestID: UUID,
               completion: @escaping @Sendable (UUID, Result<SongMatch, SongRecognitionError>) -> Void) {
        let generation = UUID()
        ingressLock.lock()
        ingressID = requestID
        ingressGeneration = generation
        acceptingAudio = true
        ingressLock.unlock()
        queue.async { [weak self] in
            guard let self, self.isCurrent(requestID, generation) else { return }
            self.active?.session.delegate = nil
            let delegate = MatchDelegate { [weak self] result in
                self?.queue.async { [weak self] in
                    self?.finish(requestID, generation: generation, result: result)
                }
            }
            let session = SHSession()
            session.delegate = delegate
            self.active = Query(id: requestID, generation: generation, session: session,
                delegate: delegate, completion: completion)
        }
    }

    func append(samples: [Float], sampleRate: Int, requestID: UUID) {
        guard !samples.isEmpty else { return }
        // Lock protects counters only; it is never held during conversion,
        // Shazam matching, a completion callback, or network activity.
        ingressLock.lock()
        guard ingressID == requestID, acceptingAudio else { ingressLock.unlock(); return }
        let generation = ingressGeneration
        let valid = (sampleRate == 48_000 || sampleRate == 44_100)
            && samples.count.isMultiple(of: 2)
            && samples.count <= maximumQueuedSamples - queuedSamples
        guard valid else {
            acceptingAudio = false
            ingressLock.unlock()
            queue.async { [weak self] in
                self?.finish(requestID, generation: generation, result: .failure(.invalidAudio))
            }
            return
        }
        queuedSamples += samples.count
        ingressLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.release(samples.count) }
            guard self.isCurrent(requestID, generation), let query = self.active,
                  query.id == requestID, query.generation == generation else { return }
            guard query.sampleRate == nil || query.sampleRate == sampleRate,
                  let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                    sampleRate: Double(sampleRate), channels: 1, interleaved: false),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format,
                    frameCapacity: AVAudioFrameCount(samples.count / 2)),
                  let destination = buffer.floatChannelData?[0] else {
                self.finish(requestID, generation: generation, result: .failure(.invalidAudio))
                return
            }
            let frames = samples.count / 2
            for frame in 0..<frames {
                let left = samples[frame * 2], right = samples[frame * 2 + 1]
                guard left.isFinite, right.isFinite else {
                    self.finish(requestID, generation: generation, result: .failure(.invalidAudio))
                    return
                }
                destination[frame] = max(-1, min(1, left * 0.5 + right * 0.5))
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            query.sampleRate = sampleRate
            let time = AVAudioTime(sampleTime: query.samplePosition, atRate: Double(sampleRate))
            query.samplePosition += AVAudioFramePosition(frames)
            query.session.matchStreamingBuffer(buffer, at: time)
        }
    }

    func cancel(requestID: UUID) {
        ingressLock.lock()
        guard ingressID == requestID else { ingressLock.unlock(); return }
        let generation = ingressGeneration
        ingressID = nil
        acceptingAudio = false
        ingressLock.unlock()
        queue.async { [weak self] in
            guard let self, self.active?.id == requestID,
                  self.active?.generation == generation else { return }
            self.active?.session.delegate = nil
            self.active = nil
        }
    }

    private func isCurrent(_ id: UUID, _ generation: UUID) -> Bool {
        ingressLock.lock(); defer { ingressLock.unlock() }
        return ingressID == id && ingressGeneration == generation
    }

    private func release(_ count: Int) {
        ingressLock.lock(); defer { ingressLock.unlock() }
        queuedSamples = max(0, queuedSamples - count)
    }

    private func finish(_ id: UUID, generation: UUID,
                        result: Result<SongMatch, SongRecognitionError>) {
        guard isCurrent(id, generation), let query = active,
              query.id == id, query.generation == generation else { return }
        ingressLock.lock()
        guard ingressID == id, ingressGeneration == generation else { ingressLock.unlock(); return }
        ingressID = nil
        acceptingAudio = false
        ingressLock.unlock()
        query.session.delegate = nil
        active = nil
        query.completion(id, result)
    }

    private final class Query {
        let id: UUID
        let generation: UUID
        let session: SHSession
        let delegate: MatchDelegate
        let completion: @Sendable (UUID, Result<SongMatch, SongRecognitionError>) -> Void
        var sampleRate: Int?
        var samplePosition: AVAudioFramePosition = 0
        init(id: UUID, generation: UUID, session: SHSession, delegate: MatchDelegate,
             completion: @escaping @Sendable (UUID, Result<SongMatch, SongRecognitionError>) -> Void) {
            self.id = id; self.generation = generation; self.session = session
            self.delegate = delegate; self.completion = completion
        }
    }

    private final class MatchDelegate: NSObject, SHSessionDelegate {
        let receive: @Sendable (Result<SongMatch, SongRecognitionError>) -> Void
        init(receive: @escaping @Sendable (Result<SongMatch, SongRecognitionError>) -> Void) {
            self.receive = receive
        }

        func session(_ session: SHSession, didFind match: SHMatch) {
            guard let item = match.mediaItems.first,
                  let rawTitle = item.title else { return }
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return }
            let artist = item.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
            receive(.success(SongMatch(id: String((item.shazamID ?? item.appleMusicID ?? item.id.uuidString).prefix(256)),
                title: String(title.prefix(500)), artist: artist.flatMap { $0.isEmpty ? nil : String($0.prefix(500)) },
                artworkURL: Self.httpsURL(item.artworkURL), appleMusicURL: Self.httpsURL(item.appleMusicURL),
                shazamURL: Self.httpsURL(item.webURL), genres: Array(item.genres.prefix(12)).map { String($0.prefix(80)) })))
        }

        func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: Error?) {
            // Streaming matching can report a provisional no-match while more
            // audio is arriving. The owning store applies the overall deadline.
            guard let error else { return }
            let failure: SongRecognitionError
            if let shazam = error as? SHError,
               [.invalidAudioFormat, .audioDiscontinuity, .signatureInvalid, .signatureDurationInvalid].contains(shazam.code) {
                failure = .invalidAudio
            } else {
                failure = .unavailable("Shazam could not complete the match. Check your internet connection and try again. If this continues, check this app’s ShazamKit configuration.")
            }
            receive(.failure(failure))
        }

        private static func httpsURL(_ url: URL?) -> URL? {
            guard let url, url.scheme?.lowercased() == "https", url.host != nil,
                  url.user == nil, url.password == nil, url.absoluteString.count <= 4096 else { return nil }
            return url
        }
    }
}
