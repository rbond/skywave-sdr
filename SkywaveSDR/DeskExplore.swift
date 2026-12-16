import SwiftUI

/// Explore is a Desk presentation. Pins, playback and Remote still use real decoder modes.
enum ExploreAudio: String, CaseIterable, Sendable {
    case am = "AM", narrowFM = "NFM", wideFM = "WFM", usb = "USB", lsb = "LSB"

    init(_ mode: ReceiverMode) {
        if mode.isAM { self = .am }
        else if mode.sideband == .upper { self = .usb }
        else if mode.sideband == .lower { self = .lsb }
        else if mode == .broadcastFM || mode == .hdRadio { self = .wideFM }
        else { self = .narrowFM }
    }

    func decoder(at frequency: UInt32) -> ReceiverMode {
        switch self {
        case .am:
            if ReceiverMode.shortwaveRange.contains(frequency) { return .shortwaveAM }
            return frequency < ReceiverMode.shortwaveRange.lowerBound ? .broadcastAM : .amateurAM
        case .narrowFM: return .amateurFM
        case .wideFM: return .broadcastFM
        case .usb: return .amateurUSB
        case .lsb: return .amateurLSB
        }
    }
}

struct ExploreAdvice: Equatable {
    let audio: ExploreAudio?
    let reason: String
    let fromPin: Bool
    init(_ audio: ExploreAudio?, _ reason: String, fromPin: Bool = false) {
        self.audio = audio
        self.reason = reason
        self.fromPin = fromPin
    }
    static let waiting = Self(nil, "Listening for a steady signal at the dial…")
    static let unclear = Self(nil, "Unclear signal · center a trace or try a listening mode.")
}

/// Average successive FFT levels at the dial. Shapes suggest listening settings,
/// not station identities. No recording, training or receiver control happens here.
struct ExploreAnalyzer {
    private struct Source: Equatable {
        let device: UInt32?
        let epoch: Int
        let frequency: UInt32
        let mode: ReceiverMode
        let offset: UInt32
    }
    private var source: Source?
    private var lastFrame: Int?
    private var lastUpdate = Date.distantPast
    private var sum = [Float]()
    private var count = 0
    private var previous: ExploreAudio?
    private var lastFMLock: Date?
    private(set) var advice = ExploreAdvice.waiting

    // A saved listening setting is useful when the live estimate is inconclusive.
    // Resolve it against the current profile, never a scan from a different radio.
    func suggestion(pins: [PinnedStation]) -> ExploreAdvice {
        guard advice == .unclear, let source else { return advice }
        let matches = pins.filter { $0.frequency == source.frequency }
        guard matches.count == 1, let pin = matches.first, pin.mode != .adsb, pin.mode != .ais else { return advice }
        return ExploreAdvice(ExploreAudio(pin.mode), "\(pin.name) · live signal unclear", fromPin: true)
    }

    mutating func update(_ snapshot: RadioSnapshot, now: Date) {
        let next = Source(device: snapshot.deskGainDevice, epoch: snapshot.tuneEpoch,
                          frequency: snapshot.tunedFrequency, mode: snapshot.mode, offset: snapshot.tunerOffset)
        let stalled = now.timeIntervalSince(lastUpdate) > 1.5
        if source != next || stalled {
            // Changing Listen as resets the decoder and briefly empties the FFT.
            // Carry only a recent lock across that gap, never the old bins.
            let sameDial = source?.device == next.device && source?.frequency == next.frequency &&
                source?.epoch == next.epoch && source?.mode != next.mode
            let lock = sameDial && !stalled ? lastFMLock : nil
            let stale = source == next && lastFrame == snapshot.frame
            self = Self()
            source = next
            lastFMLock = lock
            lastUpdate = now
            if stale { lastFrame = snapshot.frame }
        }
        guard snapshot.running, !snapshot.replaying, !snapshot.rfOverload else {
            self = Self()
            advice = ExploreAdvice(nil, !snapshot.running ? "Start the receiver to analyze the dial." :
                snapshot.replaying ? "Return to live audio for suggestions." : "Overload · reduce gain for suggestions.")
            return
        }
        guard snapshot.receiving else {
            count = 0
            previous = nil
            advice = .waiting
            return
        }
        guard snapshot.frame != lastFrame else { return }
        lastFrame = snapshot.frame
        lastUpdate = now
        if snapshot.mode == .broadcastFM && (snapshot.rds.receiving || snapshot.stereoLocked) {
            lastFMLock = now
            count = 0
            previous = nil
            advice = ExploreAdvice(.wideFM, snapshot.rds.receiving ? "RDS decoded on this dial." : "FM stereo pilot locked.")
            return
        }
        let bins = snapshot.exploreSpectrum.isEmpty ? snapshot.activitySpectrum : snapshot.exploreSpectrum
        // All five listening decoders sample at 2.048 MS/s, giving 250 Hz per raw bin.
        guard bins.count == 8192, snapshot.inputRate == 2_048_000 else {
            self = Self()
            return
        }
        let center = bins.count / 2 - Int(snapshot.tunerOffset) / 250
        let radius = 960
        guard center >= radius, center + radius < bins.count else { self = Self(); return }
        if count == 0 { sum = Array(repeating: 0, count: 2 * radius + 1) }
        for i in sum.indices { sum[i] += bins[center - radius + i] }
        count += 1
        guard count == 8 else { return }
        count = 0
        let result = Self.classify(sum.map { $0 / 8 }, center: radius, frequency: next.frequency)
        // Require two agreeing windows for spectral guesses. An actual lock
        // can also guide the listener through a short, ambiguous passage.
        if result == .unclear, let lastFMLock, (0...15).contains(now.timeIntervalSince(lastFMLock)) {
            advice = ExploreAdvice(.wideFM, "Recent FM lock on this dial.")
        } else {
            advice = result.audio == nil || result.audio == previous ? result : .waiting
        }
        previous = result.audio
    }

    private static func classify(_ bins: [Float], center: Int, frequency: UInt32) -> ExploreAdvice {
        guard bins.allSatisfy(\.isFinite) else { return .waiting }
        func level(_ offset: Int) -> Float { bins[center + offset] }
        let background = stride(from: 64, through: 960, by: 8).flatMap { [level($0), level(-$0)] }.sorted()
        let floor = background[background.count / 4]
        func occupied(_ range: ClosedRange<Int>, above threshold: Float? = nil) -> Int {
            let cutoff = threshold ?? (floor + 7)
            return range.reduce(0) { $0 + (level($1) >= cutoff ? 1 : 0) }
        }
        let left = occupied(-12 ... -3), right = occupied(3...12)
        let core = (-2...2).map(level).max()! - floor
        let low = occupied(-28 ... -3), high = occupied(3...28)
        let outer = occupied(-64 ... -32) + occupied(32...64)
        if low >= 16 && high >= 16 && occupied(-300 ... -65) > 105 && occupied(65...300) > 105 {
            return ExploreAdvice(.wideFM, "Broad energy on both sides of the dial.")
        }
        if (FullFMSpectrum.lowerHz...FullFMSpectrum.upperHz).contains(frequency) {
            // Quiet broadcast audio may occupy only ±20 kHz. Compare both inner
            // shoulders to the edges of this channel, away from the next station
            // and the tuner's DC spike at +128 kHz in AM. Each bin is 250 Hz.
            let edges = stride(from: 340, through: 448, by: 4).flatMap { [level(-$0), level($0)] }.sorted()
            let threshold = edges[edges.count / 4] + 4
            if occupied(-31 ... -4, above: threshold) >= 16 && occupied(4...31, above: threshold) >= 16 &&
                occupied(-88 ... -40, above: threshold) >= 26 && occupied(40...88, above: threshold) >= 26 {
                return ExploreAdvice(.wideFM, "Broad signal centered in the FM band.")
            }
        }
        let shoulder = (4...12).map { max(level(-$0), level($0)) }.max()! - floor
        if core >= 14 && core >= shoulder + 6 && left >= 2 && right >= 2 && abs(left - right) <= 5 && outer < 14 {
            return ExploreAdvice(.am, "Central carrier with energy on both sides.")
        }
        // A 300–500 Hz voice component reaches the two bins beside the dial.
        // Compare the actual dial bin with the sideband before ruling out SSB.
        let suppressed = core < 9 || shoulder - (level(0) - floor) >= 10
        if suppressed && max(left, right) >= 5 && min(left, right) <= 1 && low + high <= 15 && outer < 10 {
            return right > left ? ExploreAdvice(.usb, "Voice-width energy above the dial.") :
                ExploreAdvice(.lsb, "Voice-width energy below the dial.")
        }
        if core >= 9 && low >= 10 && high >= 10 && abs(low - high) <= 8 && outer < 12 && core < shoulder + 6 {
            return ExploreAdvice(.narrowFM, "Narrow, balanced signal around the dial.")
        }
        if core >= 12 && left + right < 4 { return ExploreAdvice(nil, "Carrier only · modulation unclear.") }
        return .unclear
    }
}

@MainActor final class DeskExplorer {
    let engine: ObjectIdentifier
    let device: UInt32
    private weak var receiver: ReceiverRadio?
    private(set) var analyzer = ExploreAnalyzer()
    var requestID: UUID?

    init(_ radio: any ScanRadio, device: UInt32) {
        engine = ObjectIdentifier(radio as AnyObject)
        self.device = device
        receiver = radio as? ReceiverRadio
        receiver?.setExploring(true)
    }
    func stop() { receiver?.setExploring(false) }
    func update(_ state: RadioSnapshot) { analyzer.update(state, now: .now) }
}

struct ExploreListeningControls: View {
    let current: ExploreAudio
    let advice: ExploreAdvice
    let choose: (ExploreAudio) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Picker("Listen as", selection: Binding(get: { current }, set: choose)) {
                ForEach(ExploreAudio.allCases, id: \.self) { audio in Text(audio.rawValue).tag(audio) }
            }.pickerStyle(.segmented).fixedSize()
                .help("AM, narrow FM, wide FM, upper or lower sideband. Changes the decoder at this frequency.")
            VStack(alignment: .leading, spacing: 1) {
                Text(advice.audio.map { (advice.fromPin ? "Pinned · " : "Suggested · ") + $0.rawValue } ?? "Modulation")
                    .font(.callout.weight(.medium)).foregroundStyle(.mint)
                Text(advice.reason).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(advice.reason)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button(advice.audio == current ? "In use" : "Apply") {
                if let audio = advice.audio { choose(audio) }
            }.disabled(advice.audio == nil || advice.audio == current)
                .help("Use the suggested decoder. Spectral clues cannot confirm the modulation.")
            SkywaveHelpButton(.desk, status: advice.reason, compact: true)
        }.frame(height: 36)
    }
}
