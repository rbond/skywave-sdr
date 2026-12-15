import Foundation
@testable import SkywaveSDR

@MainActor func checkWaterfallDetection(_ session: RadioSession) throws {
    var detector = WaterfallDetector()
    var snapshot = RadioSnapshot(running: true, spectrum: [-80], tunedFrequency: 9_580_000,
                                 mode: .shortwaveAM, tunerOffset: 128_000)
    var time = Date(timeIntervalSince1970: 1000)
    var rows = [[Float]]()
    let quiet = [Float](repeating: -82, count: 8192)
    var level = WaterfallDetector.Sensitivity.normal
    func feed(_ bins: [Float]) {
        time.addTimeInterval(0.06)
        rows.insert(bins, at: 0)
        if rows.count > 100 { rows.removeLast() }
        detector.receive(snapshot, rows: rows, sensitivity: level, now: time)
    }
    feed(quiet)
    var invalid = quiet
    invalid[5] = .nan
    invalid[10] = .infinity
    feed(invalid)
    precondition(detector.active.isEmpty && detector.floor == -82)
    var weak = quiet
    weak[3584] = -73
    feed(weak)
    feed(weak)
    precondition(detector.active.isEmpty)
    level = .high
    feed(weak)
    precondition(detector.active.isEmpty)
    feed(weak)
    precondition(detector.active.count == 1)
    level = .normal
    var band = quiet
    for i in 3568..<3600 { band[i] = -52 }
    band[3584] = -39
    band[3900] = -48
    feed(band)
    let frozen = detector
    precondition(frozen.active.count == 2)
    let main = detector.active.first!
    precondition(main.frequency == 9_580_000 && main.margin == 43)
    let capture = detector.measurement(for: main)
    precondition(capture.width == 8000 && capture.waterfallBinHz == 250 && capture.rows.first?.count == 64)
    let zoomed = WaterfallViewport(frequency: snapshot.tunedFrequency, offset: snapshot.tunerOffset,
        rate: snapshot.inputRate, mode: snapshot.mode, bins: quiet.count, zoom: 32)!
    let marks = WaterfallMark.layout(detector, viewport: zoomed, size: CGSize(width: 800, height: 200))
    precondition(marks.count == 1 && marks[0].rect.contains(CGPoint(x: 400, y: 1)))
    band[3900] = -82
    for _ in 0..<5 { feed(band) }
    precondition(detector.active.count == 1 && detector.active[0].id == main.id)
    let burst = detector.history.first!
    precondition(burst.kind == "Short burst" && burst.saved?.rows.first?.max() == -48)
    precondition(frozen.active.count == 2 && frozen.history.isEmpty)
    let current = session.radio.settings()
    let desk = SignalIDDesk()
    desk.inspectDetection(session, signal: burst, measurements: detector.measurement(for: burst), live: false)
    let target = desk.observation!
    precondition(target.frozen && !target.live && target.frequency == burst.observedHz && target.capturedAt == burst.last)
    precondition(desk.measurements.rows == burst.saved!.rows && desk.clip == nil)
    precondition(session.radio.settings().frequency == current.frequency && session.radio.settings().running == current.running)
    let saved = SignalDiscovery(target: target, measurements: desk.measurements, filter: nil, suggestions: [])
    let roundTrip = try JSONDecoder().decode(SignalDiscovery.self, from: JSONEncoder().encode(saved))
    precondition(roundTrip.measurements.waterfallBinHz == 250)
    let media = SignalDiscoveryMedia(target: target, measurements: desk.measurements, clip: nil)
    precondition(media.rows == burst.saved!.rows && media.clip == nil)
    snapshot.tuneEpoch += 1
    snapshot.tunedFrequency += 10_000
    rows = []
    feed(quiet)
    precondition(detector.active.isEmpty && detector.visible.isEmpty && detector.history.count == 2)
    precondition(detector.history[0].frequency == main.frequency && detector.history[0].saved?.width == 8000)
    feed(band)
    snapshot.replaying = true
    feed(band)
    precondition(detector.visible.isEmpty && detector.floor == nil)
    snapshot.replaying = false
    feed(band)
    detector.expire(at: time.addingTimeInterval(2))
    precondition(detector.active.isEmpty)
    detector.clearHistory()
    precondition(detector.history.isEmpty)
    snapshot = RadioSnapshot(running: true, spectrum: [-82], tunedFrequency: 99_500_000)
    let fmNoise = [Float](repeating: -82, count: 256)
    var fm = fmNoise
    for i in 118..<138 { fm[i] = -45 }
    for _ in 0..<55 {
        feed(fm)
        for _ in 0..<3 { feed(fmNoise) }
    }
    precondition(detector.history.count == 50 && detector.visible.count == 25)
    for _ in 0..<18 { feed(fm) }
    precondition(detector.active.first?.kind == "Possible broadcast FM")
    let fmView = WaterfallViewport(frequency: snapshot.tunedFrequency, offset: 0, rate: snapshot.inputRate,
                                   mode: snapshot.mode, bins: 256, zoom: 1)!
    let fmMarks = WaterfallMark.layout(detector, viewport: fmView, size: CGSize(width: 800, height: 200))
    let label = fmMarks.first!.label!
    let point = CGPoint(x: label.minX + 2, y: label.midY)
    precondition(!fmMarks[0].rect.contains(point))
    precondition(WaterfallMark.hit(point, in: fmMarks)?.id == detector.active.first?.id)
    precondition(WaterfallMark.hit(CGPoint(x: 25, y: 2), in: fmMarks) == nil)

    // Pass a known carrier plus deterministic noise through the real receiver FFT.
    var seed: UInt64 = 42
    func sample(_ wave: Double) -> UInt8 {
        seed = seed &* 6364136223846793005 &+ 1
        return UInt8((127.5 + wave + Double(seed >> 60) - 7.5).rounded())
    }
    for frame in 0..<12 {
        var iq = [UInt8]()
        for i in 0..<1024 {
            let phase = Double(i) * 2 * Double.pi * 100 / 1024
            let amplitude: Double = frame >= 10 ? 50 : 0
            iq.append(sample(amplitude * cos(phase)))
            iq.append(sample(amplitude * sin(phase)))
        }
        feed(ReceiverRadio.spectrum(iq))
        if frame == 9 { precondition(detector.active.isEmpty) }
    }
    precondition(abs(detector.active.first!.frequency - 99_700_000) <= 8000)
    var wide = quiet
    for i in 3200..<4100 { wide[i] = -54 }
    let start = Date()
    for _ in 0..<200 { feed(wide) }
    let cost = Date().timeIntervalSince(start) * 5
    precondition(detector.measurement(for: detector.active.first!).rows.allSatisfy { $0.count <= 512 })
    print(String(format: "Waterfall checks passed • levels, grouping, bursts, history, retuning, replay, expiry, zoom, Signal ID, export • %.3f ms/8192-bin row", cost))
}
