import Foundation
@testable import SkywaveSDR

@MainActor func checkWaterfallDetection(_ session: RadioSession) throws {
    checkDeskExplore()
    checkExploreBroadcastFM()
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

private func checkDeskExplore() {
    precondition(ExploreAudio.am.decoder(at: 9_500_000) == .shortwaveAM)
    precondition(ExploreAudio.am.decoder(at: 1_000_000) == .broadcastAM)
    for choice in ExploreAudio.allCases {
        precondition(ExploreAudio(choice.decoder(at: 144_000_000)) == choice)
    }
    let outside = WaterfallViewport(frequency: 9_500_000, offset: 128_000, rate: 2_048_000,
        mode: .broadcastAM, bins: 8192, zoom: 1, exploreRange: 500_000...1_700_000_000)
    precondition(outside?.visible == 8_604_000...10_652_000)
    let clipped = WaterfallViewport(frequency: 29_850_000, offset: 128_000, rate: 2_048_000,
        mode: .amateurUSB, bins: 8192, zoom: 1, exploreRange: 1_000...30_000_000)
    precondition(clipped?.visible.upperBound == 30_000_000)

    var time = Date()
    let floor = [Float](repeating: -82, count: 8192)
    var state = RadioSnapshot(running: true, spectrum: [-70], activitySpectrum: floor,
        tunedFrequency: 9_500_000, mode: .shortwaveAM, tunerOffset: 128_000)
    var analyzer = ExploreAnalyzer()
    func analyze(_ expected: ExploreAudio?, _ offsets: [Int], carrier: Bool = false) {
        state.tuneEpoch += 1
        state.activitySpectrum = floor
        for j in offsets { state.activitySpectrum[3584+j] = -60 }
        if carrier { state.activitySpectrum[3584] = -38 }
        for index in 1...16 {
            state.frame += 1
            time.addTimeInterval(0.07)
            analyzer.update(state, now: time)
            if index < 16 { precondition(analyzer.advice.audio == nil) }
        }
        precondition(analyzer.advice.audio == expected, analyzer.advice.reason)
    }
    analyze(nil, [])
    analyze(nil, [], carrier: true)
    analyze(nil, Array(70...140))
    analyze(.am, Array(-10...10), carrier: true)
    analyze(.usb, Array(3...11))
    analyze(.lsb, Array(-11 ... -3))
    analyze(.narrowFM, Array(-19...19))
    analyze(.wideFM, Array(-240...240))
    time.addTimeInterval(2)
    analyzer.update(state, now: time)
    precondition(analyzer.advice.audio == nil)
    state.replaying = true
    analyze(nil, Array(-19...19))
    state.replaying = false
    state.rfOverload = true
    analyze(nil, Array(3...11))
    state.rfOverload = false
    state.mode = .broadcastFM
    state.tunerOffset = 0
    state.activitySpectrum = []
    state.exploreSpectrum = floor
    for j in 4085...4107 { state.exploreSpectrum[j] = -62 }
    state.exploreSpectrum[4096] = -40
    for _ in 1...16 {
        state.frame += 1
        analyzer.update(state, now: time)
    }
    precondition(analyzer.advice.audio == .am, "WFM can suggest AM without switching the decoder")
    state.tunedFrequency += 1000
    analyzer.update(state, now: time)
    precondition(analyzer.advice.audio == nil)
    print("PASS: Explore mode, five spectral suggestions, radio limits, retunes, weak peaks, stale feeds, overload and replay")
}

private func checkExploreBroadcastFM() {
    let dial: UInt32 = 105_300_000
    let pin = PinnedStation(frequency: dial, mode: .broadcastFM, name: "Local FM")
    let other = PinnedStation(frequency: dial, mode: .amateurAM, name: "AM")
    let floor = [Float](repeating: -82, count: 8192)
    var state = RadioSnapshot(running: true, spectrum: [-70], activitySpectrum: floor,
        tunedFrequency: dial, mode: .amateurAM, tunerOffset: 128_000, deskGainDevice: 1)
    var analyzer = ExploreAnalyzer()
    var time = Date()
    func feed(_ frames: Int = 16) {
        for _ in 0..<frames {
            time.addTimeInterval(0.07)
            state.frame += 1
            analyzer.update(state, now: time)
        }
    }
    func lockFM(stereo: Bool) {
        state.mode = .broadcastFM
        state.tunerOffset = 0
        state.stereoLocked = stereo
        state.rds.receiving = !stereo
        feed(1)
        precondition(analyzer.advice.audio == .wideFM)
        state.mode = .amateurAM
        state.tunerOffset = 128_000
        state.stereoLocked = false
        state.rds.receiving = false
        state.spectrum = []
        analyzer.update(state, now: time)
        precondition(analyzer.suggestion(pins: [pin]).audio == nil)
        state.spectrum = [-70]
    }

    feed()
    precondition(analyzer.advice.audio == nil, "FM band alone cannot identify a station")
    for i in 510...940 {
        state.activitySpectrum[3584-i] = -55
        state.activitySpectrum[3584+i] = -55
    }
    feed()
    precondition(analyzer.advice.audio == nil, "Quiet channel between two stations")
    for i in -90...90 where i % 5 != 0 { state.activitySpectrum[3584+i] = -76 }
    feed()
    precondition(analyzer.advice.audio == .wideFM, "Centered, moderate FM signal at the AM tuner offset")
    precondition(analyzer.suggestion(pins: [other]) == analyzer.advice, "Live evidence wins")
    state.activitySpectrum = floor
    for i in -19...19 { state.activitySpectrum[3584+i] = -55 }
    feed()
    precondition(analyzer.suggestion(pins: [pin]).audio == .narrowFM, "A narrow signal stays narrow in the FM band")
    for i in -45...45 { state.activitySpectrum[3584+i] = -66 }
    feed()
    precondition(analyzer.advice.audio == nil)
    let fallback = analyzer.suggestion(pins: [pin])
    precondition(fallback.audio == .wideFM && fallback.fromPin && fallback.reason.contains(pin.name))
    precondition(analyzer.suggestion(pins: [pin, other]).audio == nil)
    lockFM(stereo: true)
    feed()
    precondition(analyzer.advice.audio == .wideFM, "Pilot evidence survives a decoder change")
    feed(208)
    precondition(analyzer.advice.audio == nil, "Old pilot lock expires even with a live stream")
    lockFM(stereo: false)
    feed()
    precondition(analyzer.advice.audio == .wideFM, "RDS evidence survives a decoder change")
    state.tunedFrequency += 1_000
    feed()
    precondition(analyzer.suggestion(pins: [pin]).audio == nil, "New dial inherits neither a lock nor a pin")
    lockFM(stereo: true)
    state.deskGainDevice = 2
    feed()
    precondition(analyzer.advice.audio == nil, "Another radio cannot inherit the lock")
    state.tunedFrequency = dial
    lockFM(stereo: true)
    state.rfOverload = true
    feed()
    precondition(analyzer.suggestion(pins: [pin]).audio == nil, "Overload suppresses even a saved hint")
    state.rfOverload = false
    feed()
    precondition(analyzer.advice.audio == nil)
    print("PASS: Broadcast FM in Explore, adjacent stations, pin fallback, RDS and stereo continuity, expiry and radio isolation")
}
