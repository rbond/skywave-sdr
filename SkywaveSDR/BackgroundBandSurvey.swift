import Foundation

private extension SpectrumRange {
    init(lowerHz: UInt32, upperHz: UInt32) {
        lower = lowerHz
        upper = upperHz
    }
}

/// One receiver tuning and the part of its spectrum owned by this visit.
/// Adjacent captures overlap, but their inclusive notebook ranges never do.
struct BackgroundBandSlice {
    let station: PinnedStation
    let range: SpectrumRange
    let requested: SpectrumRange
    let patrol: PatrolBand?
    let dwell: TimeInterval
    let hunting: Bool

    private static let maximumSlices = 128
    private static let guardHz: UInt32 = 128_000

    static func usableWidth(for mode: ReceiverMode, on device: RadioDevice?) -> UInt32 {
        // Normal capture on the RSP uses a 1.536 MHz IF filter.
        let passband = device?.family == .sdrplay ? min(mode.radioRate, 1_536_000) : mode.radioRate
        return passband > 2 * guardHz ? passband - 2 * guardHz : 0
    }

    @MainActor static func slices(for plan: ActivityMonitorPlan, session: RadioSession,
                                  device: RadioDevice?) throws -> [Self] {
        guard !plan.ranges.isEmpty else { throw RadioError.message("Add a frequency range for Band Discovery.") }
        let tooMany = RadioError.message("Choose narrower bands. A plan can cover up to \(maximumSlices) SDR captures.")
        guard plan.ranges.count <= maximumSlices else { throw tooMany }
        let antenna = device.map { ActivityMonitorPlan.input(for: $0, in: session) }
        var hardware = device?.family.frequencyRange ?? PinnedStation.frequencyRange
        if device?.family == .sdrplay && antenna == .highZ { hardware = hardware.lowerBound...30_000_000 }
        var result = [Self]()
        for (index, band) in plan.ranges.enumerated() {
            let mode = band.mode
            guard mode.supportsWideCapture, mode != .hdRadio, mode.radioRate > 2 * guardHz else {
                throw RadioError.message("Choose an analog audio mode for Band Discovery.")
            }
            let resolution = mode.radioRate / (mode == .broadcastFM ? 256 : 8192)
            guard band.lower < band.upper, band.upper - band.lower >= resolution else {
                throw RadioError.message("Enter an ascending band at least \(resolution) Hz wide.")
            }
            guard hardware.contains(band.lower), hardware.contains(band.upper) else {
                throw RadioError.message("Band \(index + 1) is outside the receiver or antenna input range.")
            }
            if let issue = mode.dialIssue(at: band.lower) ?? mode.dialIssue(at: band.upper) {
                throw RadioError.message(issue)
            }
            guard !result.contains(where: { $0.range.lower <= band.upper && band.lower <= $0.range.upper }) else {
                throw RadioError.message("Use non-overlapping bands in a discovery plan.")
            }

            // Divide evenly so the last hop never covers just a tiny remnant.
            // Keep successive tunings on the same FFT grid wherever possible.
            let requested = SpectrumRange(lowerHz: band.lower, upperHz: band.upper)
            let usable = usableWidth(for: mode, on: device)
            let width = band.upper - band.lower
            let count = Int((width + usable - 1) / usable)
            guard count <= maximumSlices - result.count else { throw tooMany }
            var dialOverride: UInt32?
            var dwell: TimeInterval = 8
            if let patrol = band.patrol {
                guard (1...1440).contains(patrol.minutes), patrol.validTime else {
                    throw RadioError.message("Band \(index + 1) · Use 1–1,440 minutes and different local start and end times.")
                }
                dwell = max(8, Double(patrol.minutes * 60) / Double(count))
                if let value = patrol.listen, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard count == 1, let hz = SignalDial.parseMHz(value, within: requested.hz),
                          hardware.contains(hz), hardware.contains(hz + mode.tunerOffset),
                          (hz + mode.tunerOffset) <= band.lower + usable / 2,
                          (hz + mode.tunerOffset) + usable / 2 >= band.upper else {
                        throw RadioError.message("Band \(index + 1) · Choose a dial that covers this range in one capture or clear Dial for automatic tuning.")
                    }
                    dialOverride = hz
                }
            }
            let grid = UInt32(count) * resolution
            let stride = ((width + grid - 1) / grid) * resolution
            let firstDial = mode == .shortwaveAM ? max(hardware.lowerBound, ReceiverMode.shortwaveRange.lowerBound)
                                                : hardware.lowerBound
            for i in 0..<count {
                let lower = band.lower + UInt32(i) * stride
                let upper = i == count - 1 ? band.upper : lower + stride - 1
                let range = SpectrumRange(lowerHz: lower, upperHz: upper)
                // The decoder's RF center is dial + offset. Near the lower
                // tuning limit, move the center inward to keep the dial legal.
                let halfBins = (upper - lower + resolution) / (2 * resolution)
                let center = max(firstDial + mode.tunerOffset, lower + halfBins * resolution)
                let dial = dialOverride ?? (min(center, hardware.upperBound) - mode.tunerOffset)
                if let device, let issue = session.receptionIssue(dial, mode: mode, receiver: device, antenna: antenna) {
                    throw RadioError.message("Band \(index + 1) · " + issue)
                }
                let station = PinnedStation(frequency: dial, mode: mode, name: plan.name)
                result.append(Self(station: station, range: range, requested: requested,
                                   patrol: band.patrol, dwell: dwell,
                                   hunting: plan.shortwaveHunting == true && mode == .shortwaveAM))
            }
        }
        return result
    }
}

/// A visit owns its detector. No live Discovery stream, audio taps or Desk
/// state are needed to feed the shared notebook.
struct BackgroundBandDetector {
    private(set) var valid = false
    var noiseFloor: Float? { detector.floor }
    // Present only for a completed check and keyed exactly like notebook
    // readings. Excluded and suppressed peaks cannot trigger a capture.
    private(set) var captureSignals = [UInt32: WaterfallSignal]()
    var captureRow: Int { detector.row }
    private let slice: BackgroundBandSlice
    private let threshold: Float
    private let analysis: SpectrumRange
    private var detector = WaterfallDetector()
    private let filterDCSpikes: Bool
    private var dc = MonitorDCSpike()
    private(set) var dcSuppressed = Set<UInt32>()
    private(set) var spikeCenter: UInt32?
    private var frame: Int?
    private var lastFrameAt = Date.distantPast
    private var lastSample = Date.distantPast

    init(slice: BackgroundBandSlice, threshold: Float, filterDCSpikes: Bool = true) {
        self.slice = slice
        self.threshold = threshold
        self.filterDCSpikes = filterDCSpikes
        // Find the whole peak before assigning it to a slice. Cropping at
        // interior boundaries would turn one wide signal into two detections.
        let pad: UInt32 = slice.station.mode == .broadcastFM ? 128_000 : 16_000
        analysis = SpectrumRange(lowerHz: max(slice.range.lower, pad) - pad,
                                 upperHz: slice.range.upper + pad)
    }

    mutating func receive(_ sample: RadioSnapshot, at date: Date, rules: DiscoveryRules,
                          learned: [UInt32: NoiseFingerprint]) -> [UInt32: DiscoveryReading]? {
        valid = false
        captureSignals.removeAll(keepingCapacity: true)
        dcSuppressed.removeAll(keepingCapacity: true)
        spikeCenter = nil
        var bins = sample.activitySpectrum.isEmpty ? sample.spectrum : sample.activitySpectrum
        guard sample.tunedFrequency == slice.station.frequency, sample.mode == slice.station.mode,
              sample.tunerOffset == sample.mode.tunerOffset, sample.inputRate == sample.mode.radioRate,
              sample.streamFailure == nil, !sample.rfOverload, slice.range.issue(sample) == nil,
              bins.count >= 256, bins.allSatisfy(\.isFinite) else {
            detector = WaterfallDetector()
            dc = MonitorDCSpike()
            frame = nil
            return nil
        }
        if let frame, detector.observationSource?.tuneEpoch == sample.tuneEpoch, sample.frame <= frame { return nil }
        let elapsed = date.timeIntervalSince(lastFrameAt)
        if detector.observationSource?.tuneEpoch != sample.tuneEpoch || elapsed > 1.5 || elapsed < 0 {
            detector = WaterfallDetector()
            dc = MonitorDCSpike()
            lastSample = date
        }
        frame = sample.frame
        lastFrameAt = date
        let center = sample.tunedFrequency + sample.tunerOffset
        let filtered: Bool
        if filterDCSpikes, sample.mode != .broadcastFM,
           let floor = dc.replacement(in: bins, at: date, threshold: slice.hunting ? min(7, threshold) : threshold) {
            let mid = bins.count / 2
            for i in (mid - 1)...(mid + 1) { bins[i] = floor }
            filtered = true
        } else { filtered = false }
        detector.receive(sample, rows: [bins], sensitivity: .normal, threshold: threshold,
                         hunting: slice.hunting, range: analysis, now: date)
        detector.clearHistory()
        valid = detector.floor != nil
        guard valid, date.timeIntervalSince(lastSample) >= 1 else { return nil }
        lastSample = date

        let eligible = detector.active.filter { signal in
            let halfBin = signal.step / 2
            // Hunting also admits persistent weak peaks after the detector
            // has integrated at least 16 frames of the same shortwave bin.
            return signal.endRow == detector.row && signal.duration >= 1 && (slice.hunting || signal.margin >= threshold) &&
                signal.observedHz >= Double(slice.requested.lower) - halfBin &&
                signal.observedHz <= Double(slice.requested.upper) + halfBin && !rules.blocks(signal)
        }
        var readings = [UInt32: DiscoveryReading]()
        let profile = SpectrumProfile.automatic.resolved(sample.mode, hunting: slice.hunting)
        let directory = SpectrumDirectory()
        for signal in SignalHunt.grouped(eligible, watches: [], profile: profile) {
            var hint = HuntHint()
            hint.range = slice.requested
            hint.wideFM = profile == .broadcast
            if let (channel, label) = directory.match(profile, hz: signal.observedHz),
               let channel, slice.requested.hz.contains(Double(channel)) {
                hint.channel = channel
                hint.context = label
            }
            let channel = min(slice.requested.upper, max(slice.requested.lower, hint.group(for: signal)))
            guard (slice.range.lower...slice.range.upper).contains(channel),
                  !rules.exclusions.contains(where: { $0.lower <= channel && channel <= $0.upper }) else { continue }
            let hidden = rules.suppressLearned && !rules.allowed.contains(channel) &&
                hint.context == nil && learned[channel]?.matches(signal) == true
            let reading = DiscoveryReading(margin: Double(signal.margin),
                narrow: signal.high - signal.low <= 1000, visible: !hidden)
            if let old = readings[channel] {
                if old.visible && !reading.visible { continue }
                if old.visible == reading.visible && old.margin >= reading.margin { continue }
            }
            readings[channel] = reading
            if reading.visible { captureSignals[channel] = signal }
        }
        if filtered {
            spikeCenter = center
            // The channel list groups to kHz, while a Calendar lookup can use
            // exact Hz. Never mask a real neighboring reading in the same group.
            let grouped = UInt32((Double(center) / 1000).rounded()) * 1000
            for hz in [center, grouped] where (slice.range.lower...slice.range.upper).contains(hz)
                && readings[hz] == nil {
                dcSuppressed.insert(hz)
            }
        }
        return readings
    }
}
