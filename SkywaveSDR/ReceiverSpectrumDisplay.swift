import Darwin
import Foundation

enum SpectrumLevelRange: String, CaseIterable {
    case automatic = "Auto"
    case db30 = "30 dB"
    case db35 = "35 dB"
    case db50 = "50 dB"
    case db70 = "70 dB"

    static let standard: ClosedRange<Float> = -90...0

    func limits(noiseFloor: Float?, peak: Float?) -> ClosedRange<Float> {
        guard let noiseFloor, let peak else { return Self.standard }
        let floor = (noiseFloor / 5).rounded(.down) * 5 - 5
        let span: Float
        switch self {
        case .automatic:
            let ceiling = min(0, (peak / 5).rounded(.up) * 5 + 5)
            span = max(30, ceiling - floor)
        case .db30: span = 30
        case .db35: span = 35
        case .db50: span = 50
        case .db70: span = 70
        }
        let ceiling = min(0, floor + span)
        return (ceiling - span)...ceiling
    }
}

enum SpectrumSmoothing: String, CaseIterable {
    case raw = "Raw"
    case smooth = "Smooth"
    case smoother = "Smoother"

    var newFrameWeight: Float {
        switch self {
        case .raw: 1
        case .smooth: 0.35
        case .smoother: 0.12
        }
    }
}

/// Full-trace peak, matching the thresholds in the Skywave Live viewer.
/// This is relative dBFS across the sampled span, including adjacent stations.
struct SpectrumPeak {
    let dbFS: Float
    var bars: Int {
        guard dbFS.isFinite else { return 0 }
        return ([-100, -85, -70, -55, -40] as [Float]).filter { dbFS >= $0 }.count
    }
}

struct ReceiverSpectrumTrace {
    private(set) var bins: [Float] = []
    private(set) var noiseFloor: Float?

    private var peak: SpectrumPeak?
    private var updated: TimeInterval = 0

    func livePeak(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> SpectrumPeak? {
        (0..<1.2).contains(uptime - updated) ? peak : nil
    }

    mutating func update(_ frame: [Float], smoothing: SpectrumSmoothing,
                         at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let levels = frame.map { $0.isFinite ? $0 : -120 }
        let weight = smoothing.newFrameWeight
        if smoothing == .raw || bins.count != levels.count {
            bins = levels
        } else {
            for index in levels.indices {
                bins[index] += weight * (levels[index] - bins[index])
            }
        }
        let sorted = bins.sorted()
        noiseFloor = sorted.isEmpty ? nil : sorted[sorted.count / 2]
        peak = sorted.last.map { SpectrumPeak(dbFS: $0) }
        updated = uptime
    }
}

/// The Desk's second trace is parallel to the decoder trace. Discovery, Signal ID
/// and Remote all need the decoder's original sample rate and bin coordinates.
struct WideCaptureDeskTrace {
    private(set) var trace = ReceiverSpectrumTrace()
    private(set) var rows = [[Float]]()

    mutating func receive(_ next: RadioSnapshot, after previous: RadioSnapshot, smoothing: SpectrumSmoothing) {
        guard next.receiving, next.wideCaptureRate > 0, !next.wideSpectrum.isEmpty,
              next.mode.supportsWideCapture else {
            if !rows.isEmpty { self = Self() }
            return
        }
        if previous.tuneEpoch != next.tuneEpoch || previous.tunedFrequency != next.tunedFrequency ||
            previous.deskGainDevice != next.deskGainDevice || previous.mode != next.mode ||
            previous.wideCaptureRate != next.wideCaptureRate ||
            rows.first?.count != next.wideSpectrum.count {
            self = Self()
        }
        guard rows.isEmpty || previous.frame != next.frame else { return }
        trace.update(next.wideSpectrum, smoothing: smoothing)
        rows.insert(next.wideSpectrum, at: 0)
        if rows.count > 100 { rows.removeLast() }
    }

    mutating func resetSmoothing(_ smoothing: SpectrumSmoothing) {
        trace = ReceiverSpectrumTrace()
        if let latest = rows.first { trace.update(latest, smoothing: smoothing) }
    }
}

struct ProcessCPUSample {
    let uptime: TimeInterval
    let cpuSeconds: TimeInterval

    static func current(at uptime: TimeInterval) -> Self? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let cpuSeconds = Double(usage.ru_utime.tv_sec) + Double(usage.ru_stime.tv_sec)
            + (Double(usage.ru_utime.tv_usec) + Double(usage.ru_stime.tv_usec)) / 1_000_000
        return Self(uptime: uptime, cpuSeconds: cpuSeconds)
    }

    func cores(since previous: Self) -> Double? {
        let elapsed = uptime - previous.uptime
        guard elapsed > 0, cpuSeconds >= previous.cpuSeconds else { return nil }
        return (cpuSeconds - previous.cpuSeconds) / elapsed
    }
}

struct ProcessCPUMeter {
    private var sample: ProcessCPUSample?
    private(set) var cores: Double?

    mutating func update() {
        let uptime = ProcessInfo.processInfo.systemUptime
        if let sample, uptime - sample.uptime < 1 { return }
        let next = ProcessCPUSample.current(at: uptime)
        cores = sample.flatMap { previous in next?.cores(since: previous) }
        sample = next
    }
}
