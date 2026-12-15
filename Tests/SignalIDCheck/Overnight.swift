import Foundation
@testable import SkywaveSDR

@MainActor func checkOvernight(_ folder: URL) throws {
    let start = try Date.ISO8601FormatStyle().parse("2026-12-15T04:00:00Z")
    let end = start.addingTimeInterval(9 * 3600)
    let run = OvernightSession(start: start, deadline: end, device: 1, receiver: "Test SDR", dial: 9_580_000,
                               mode: .shortwaveAM, keepAwake: false)
    var snapshot = RadioSnapshot(devices: [RadioDevice(id: 1, name: "Test SDR")], running: true, spectrum: [-80],
        tunedFrequency: run.dial, mode: run.mode, tunerOffset: 128_000)
    var detector = WaterfallDetector()
    var bins = [Float](repeating: -80, count: 8192)
    bins[3584] = -48
    bins[3690] = -38
    detector.receive(snapshot, rows: [bins], sensitivity: .normal, now: start)
    let a = detector.active.first { $0.observedHz == 9_580_000 }!
    let b = detector.active.first { $0.id != a.id }!
    let station = ShortwaveBroadcast(id: 1, frequency: run.dial, startMinute: 0, endMinute: 1440,
        firstDay: start, lastDay: end, weekdays: "1234567", broadcaster: "Example Radio", site: "",
        languages: [], target: "", zones: [], modulation: "D")
    let hints = [a.id: HuntHint(stations: [station])]
    var simulated = run
    for n in 1...32400 {
        let active = n <= 1800 || (n > 3600 && n <= 3660)
        let state: OvernightHealth = n > 7200 && n <= 7800 ? .disconnected : active ? .active : .quiet
        let noise: Float = n > 6000 && n <= 6300 ? -95 : -77
        simulated.sample(until: start.addingTimeInterval(Double(n)), health: state, noise: noise,
                         detections: active ? (n <= 60 || n > 3600 ? [a, a, b] : [a]) : [], hints: hints)
    }
    precondition(simulated.buckets.count == 108 && simulated.gapCount == 1)
    precondition(simulated.busy == 1860 && simulated.covered == 31800 && simulated.elapsed == 32400)
    precondition(simulated.quietest?.noise == -95 && simulated.busiest?.busy == 300)
    precondition(simulated.ranked.count == 2 && simulated.ranked.first?.duration == 1860)
    precondition(simulated.ranked.last?.appearances == 2 && simulated.ranked.last?.peak == 42)
    precondition(simulated.summary.contains("Example Radio") && simulated.summary.contains("1 recurring unknowns"))
    let destination = folder.appendingPathComponent("nights")
    var space: Int64? = 12_000_000_000
    let monitor = OvernightMonitor(folder: destination, available: { space })
    monitor.limits.clips = 1
    monitor.limits.traces = 2
    precondition(monitor.begin(run) && !monitor.holdingAwake)
    precondition(monitor.allowCapture(clip: true, at: start))
    monitor.reserve(clip: true)
    precondition(!monitor.allowCapture(clip: true, at: start))
    space = 200_000_000
    precondition(!monitor.allowCapture(clip: false, at: start) && monitor.storagePaused)
    space = nil
    monitor.refreshSpace(at: start)
    precondition(monitor.storagePaused && monitor.report?.storagePauses == 1)
    space = 12_000_000_000
    monitor.refreshSpace(at: start)
    precondition(monitor.traceAllowed && !monitor.clipAllowed)
    func tick(_ seconds: Double) {
        monitor.tick(at: start.addingTimeInterval(seconds), snapshot: snapshot, device: 1,
                     busy: false, detector: detector, signals: [a], hints: hints)
    }
    tick(1)
    precondition(monitor.health == .active)
    tick(2)
    precondition(monitor.health == .stalled)
    snapshot.running = false
    tick(3)
    precondition(monitor.health == .stopped)
    snapshot.devices = []
    tick(4)
    precondition(monitor.health == .disconnected)
    snapshot.running = true
    snapshot.tunedFrequency += 1000
    tick(5)
    precondition(monitor.health == .changed)
    snapshot.tunedFrequency = run.dial
    tick(65)
    precondition(monitor.health == .interrupted && monitor.report?.covered == 1)
    detector.receive(snapshot, rows: [bins], sensitivity: .normal, now: start.addingTimeInterval(66))
    tick(66)
    precondition(monitor.health == .active && monitor.report?.covered == 2)
    precondition(monitor.report?.ranked.first?.appearances == 1, "A missing minute is not evidence of a signal fading and returning")
    monitor.saved(run.id, clip: true)
    monitor.end(at: start.addingTimeInterval(66), reason: "Stopped")
    let reloaded = try monitor.archive.latest()
    precondition(reloaded?.completion == "Stopped" && reloaded?.clips == 1 && reloaded?.through == start.addingTimeInterval(66))
    let text = try String(contentsOf: destination.appendingPathComponent(run.id.uuidString + ".txt"), encoding: .utf8)
    precondition(text.contains("Receiver disconnected") && text.contains("No fresh waterfall frames"))
    try monitor.archive.save(simulated)
    let recovered = try monitor.archive.latest()
    precondition(recovered?.completion == "Interrupted · Last checkpoint" && recovered?.elapsed == 32400)
    print("PASS: Nine simulated hours, quiet vs missing RF, gap recovery, peak and noise history, recurrence, space safeguards and reports")
}
