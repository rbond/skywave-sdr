import Combine
import Foundation

/// The graph owns high-rate display state independently of the window's controls/results.
/// Keep this in @State (not @StateObject) in the parent; only graph subviews observe it.
@MainActor final class FTActivityGraphModel: ObservableObject {
    @Published private(set) var trace = ReceiverSpectrumTrace()
    @Published private(set) var history: [FTAudioSpectrumFrame] = []
    @Published private(set) var cpuCores: Double?
    var input: FTAudioSpectrum? {
        didSet { if oldValue !== input { lastRefresh = nil; lastDelayLog = nil } }
    }
    var paused = false {
        didSet { if paused { reset(); lastRefresh = nil } }
    }
    private var cpuMeter = ProcessCPUMeter()
    private var lastRefresh: ContinuousClock.Instant?
    private var lastDelayLog: ContinuousClock.Instant?

    func update(smoothing: SpectrumSmoothing) {
        cpuMeter.update()
        if cpuCores != cpuMeter.cores { cpuCores = cpuMeter.cores }
        let now = ContinuousClock.now, frames = input?.drain() ?? []
        guard !paused else { return }
        if input != nil, let previous = lastRefresh, previous.duration(to: now) > .seconds(1),
           lastDelayLog.map({ $0.duration(to: now) >= .seconds(30) }) ?? true {
            let gap = previous.duration(to: now).components
            let seconds = Double(gap.seconds) + Double(gap.attoseconds) / 1e18
            SkywaveLog.event(.decoder, "Digital Modes display refresh gap: \(String(format: "%.2f", seconds)) s; \(frames.count) audio spectrum frames queued.", level: .warning)
            lastDelayLog = now
        }
        lastRefresh = input == nil ? nil : now
        guard !frames.isEmpty else { return }
        var nextTrace = trace, nextHistory = history
        for frame in frames {
            if let previous = nextHistory.last, frame.end <= previous.end {
                nextTrace = ReceiverSpectrumTrace(); nextHistory.removeAll(keepingCapacity: true)
            }
            nextTrace.update(frame.levels, smoothing: smoothing)
            nextHistory.append(frame)
        }
        if nextHistory.count > FTAudioSpectrumFrame.historyDepth {
            nextHistory.removeFirst(nextHistory.count - FTAudioSpectrumFrame.historyDepth)
        }
        trace = nextTrace; history = nextHistory
    }

    func resmooth(_ smoothing: SpectrumSmoothing) {
        var next = ReceiverSpectrumTrace()
        if let last = history.last { next.update(last.levels, smoothing: smoothing) }
        trace = next
    }

    func reset() {
        trace = ReceiverSpectrumTrace(); history.removeAll(keepingCapacity: true)
    }
}
