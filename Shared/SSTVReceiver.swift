import AVFoundation
import Combine
import CoreGraphics
#if os(iOS)
import UIKit
#endif

struct SSTVAudioBlock: Sendable {
    let samples: [Float]
    let rate: Double
    var sequence: UInt64?
    var stereo = false

    func send(to input: AsyncStream<Self>.Continuation) {
        // Never block playback or splice across a local buffer overrun.
        if case .dropped = input.yield(self) { input.finish() }
    }

    var mono: [Float] {
        guard stereo else { return samples }
        return stride(from: 0, to: samples.count, by: 2).map { (samples[$0] + samples[$0 + 1]) * 0.5 }
    }
}

/// Decodes one picture at a time from a live receiver or the local microphone.
/// An attached receiver owns its playback. Detaching only removes our tap.
@MainActor
final class SSTVReceiver: ObservableObject {
    typealias Attach = (AsyncStream<SSTVAudioBlock>.Continuation) -> (() -> Void)?
    @Published private(set) var owner: UUID?
    var active: Bool { owner != nil }
    @Published private(set) var status = "Ready to receive"
    @Published var manualMode: SSTVMode?
    @Published private(set) var mode: SSTVMode?
    @Published private(set) var rows = 0
    @Published private(set) var image: CGImage?
    @Published private(set) var level: Double?
    private var task: Task<Void, Never>?
    private var detach: (() -> Void)?
    private var engine: AVAudioEngine?
    private var configurationChange: AnyCancellable?
    #if os(iOS)
    private var previousSession: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var previousIdleSetting = false
    #endif

    func start(from window: UUID, attach: Attach? = nil) {
        guard !active else { return }
        owner = window
        #if os(iOS)
        previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
        let (stream, input) = AsyncStream<SSTVAudioBlock>.makeStream(bufferingPolicy: .bufferingOldest(16))
        if let attach {
            guard let cleanup = attach(input) else {
                stop("Receiver audio is unavailable. Check the receiver and try again.")
                return
            }
            detach = cleanup
        }
        mode = nil
        rows = 0
        image = nil
        let selection = manualMode
        let microphone = attach == nil
        status = microphone ? "Starting microphone…" : "Waiting for receiver audio…"
        task = Task {
            if microphone {
                let allowed = await AVAudioApplication.requestRecordPermission()
                guard !Task.isCancelled else { return }
                guard allowed else {
                    #if os(iOS)
                    stop("Allow microphone access for Skywave Remote in Settings or use Mac Live Audio.")
                    #else
                    stop("Allow Skywave audio input in System Settings → Privacy & Security → Microphone.")
                    #endif
                    return
                }
                do {
                    try startMicrophone(input)
                } catch {
                    stop("Couldn’t start the microphone. \(error.localizedDescription)")
                    return
                }
            }
            let result = await decode(stream, manualMode: selection)
            if !Task.isCancelled { stop(result) }
        }
    }

    private func startMicrophone(_ input: AsyncStream<SSTVAudioBlock>.Continuation) throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        previousSession = (session.category, session.mode, session.categoryOptions)
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        #endif
        let engine = AVAudioEngine()
        let mic = engine.inputNode
        let format = mic.outputFormat(forBus: 0)
        guard format.channelCount > 0, (8_000...192_000).contains(format.sampleRate), !format.isInterleaved,
              format.commonFormat == .pcmFormatFloat32 else {
            throw CocoaError(.featureUnsupported)
        }
        self.engine = engine
        configurationChange = NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange, object: engine)
            .receive(on: DispatchQueue.main).sink { _ in input.finish() }
        let frames = AVAudioFrameCount((format.sampleRate * 0.1).rounded(.up))
        mic.installTap(onBus: 0, bufferSize: frames, format: format) { @Sendable buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            SSTVAudioBlock(samples: samples, rate: buffer.format.sampleRate).send(to: input)
        }
        try engine.start()
    }

    func stop(_ message: String = "Stopped") {
        guard active else { return }
        task?.cancel()
        task = nil
        detach?()
        detach = nil
        configurationChange = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        #if os(iOS)
        if let (category, mode, options) = previousSession {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(category, mode: mode, options: options)
            previousSession = nil
        }
        UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
        #endif
        owner = nil
        level = nil
        status = message
    }

    // Consume the bounded stream away from both the main actor and the audio
    // producer. Only new rows and an occasional meter reading go to SwiftUI.
    private nonisolated func decode(_ stream: AsyncStream<SSTVAudioBlock>, manualMode: SSTVMode?) async -> String {
        let decoder = SSTVDecoder(manualMode: manualMode)
        var lastSequence: UInt64?
        var lastUpdate = -Double.infinity
        var peak: Float = 0
        for await block in stream {
            guard !Task.isCancelled else { break }
            if let previous = lastSequence, let next = block.sequence, next != previous &+ 1 {
                decoder.discontinuity()
            }
            lastSequence = block.sequence
            let samples = block.mono
            for sample in samples { peak = max(peak, abs(sample)) }
            decoder.feed(samples, sampleRate: block.rate)
            if let problem = decoder.problem { return problem }
            let now = ProcessInfo.processInfo.systemUptime
            if decoder.finished || now - lastUpdate >= 0.1 {
                await update(decoder.frame, peak: peak, recovering: decoder.recovering)
                lastUpdate = now
                peak = 0
            }
            if decoder.finished {
                return decoder.frame?.complete == true ? "Picture complete" : "Reception ended · Partial picture"
            }
        }
        return "Audio changed or was interrupted. Start again before the next picture."
    }

    private func update(_ frame: SSTVFrame?, peak: Float, recovering: Bool) {
        guard !Task.isCancelled else { return }
        level = min(0, 20 * log10(max(Double(peak), 0.001)))
        let message: String
        if recovering {
            message = "Recovering line sync…"
        } else if let frame {
            message = frame.partial ? "Receiving partial picture" : "Receiving picture"
        } else {
            message = manualMode.map { "Listening for \($0.name) sync…" } ?? "Listening for the SSTV header or line sync…"
        }
        if status != message { status = message }
        guard let frame else { return }
        if mode == nil { mode = frame.mode }
        guard frame.rows > rows, let provider = CGDataProvider(data: Data(frame.rgba) as CFData) else { return }
        rows = frame.rows
        image = CGImage(width: frame.mode.width, height: frame.mode.height, bitsPerComponent: 8,
                        bitsPerPixel: 32, bytesPerRow: frame.mode.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
