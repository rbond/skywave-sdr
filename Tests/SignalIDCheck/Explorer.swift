import Foundation
@testable import SkywaveSDR

@MainActor func checkExplorer(_ session: RadioSession, folder: URL, preferences: UserDefaults) async throws {
    let now = try Date.ISO8601FormatStyle().parse("2026-12-15T05:00:00Z")
    let window = SpectrumRange("5.920", "5.95")!
    let hardware = ReceiverFamily.rtlSDR.frequencyRange
    precondition(window.centeredDial(mode: .shortwaveAM, hardware: hardware)?.frequency == 5_935_000)
    precondition(SpectrumRange("5.95", "5.92") == nil && SpectrumRange("nan","0") == nil)
    precondition(SpectrumRange("5", "8")!.centeredDial(mode: .shortwaveAM, hardware: hardware) == nil)
    precondition(SpectrumRange("144", "145")!.centeredDial(mode: .shortwaveAM, hardware: hardware) == nil)
    let full = SpectrumRange("5.154", "7.202")!
    precondition(full.centeredDial(mode: .shortwaveAM, hardware: hardware)?.frequency == 6_050_000)
    // Explorer can start a stopped SDR. The first waterfall arrives asynchronously.
    var startup = RadioSnapshot(mode: .shortwaveAM)
    let stopped = window.issue(startup)
    precondition(stopped != nil)
    startup.running = true
    precondition(window.issue(startup)?.contains("Waiting") == true)
    startup.tunedFrequency = 5_935_000
    startup.spectrum = [Float](repeating: -80, count: 8192)
    precondition(window.issue(startup) == nil)
    startup.running = false
    precondition(window.issue(startup) == stopped)
    var snap = RadioSnapshot(running: true, spectrum: [-80], tunedFrequency: 6_050_000,
                             mode: .shortwaveAM, tunerOffset: 128_000)
    var bins = [Float](repeating: -80, count: 8192)
    for i in stride(from: 32, to: 2500, by: 50) { bins[i] = -25 }
    bins[3124] = -53 // 5935 kHz
    bins[3136] = -66 // weak shoulder
    bins[3152] = -55 // another strong station
    snap.activitySpectrum = bins
    precondition(window.issue(snap) == nil && full.issue(snap) == nil)
    var detector = WaterfallDetector()
    func feed(_ seconds: Double) {
        detector.receive(snap, rows: [bins], sensitivity: .normal, range: window, now: now.addingTimeInterval(seconds))
    }
    feed(0)
    feed(0.5)
    precondition(detector.active.count == 3 && detector.active.allSatisfy { window.hz.contains($0.observedHz) })
    let grouped = SignalHunt.grouped(detector.active, watches: [])
    precondition(grouped.count == 2 && grouped.first?.observedHz == 5_935_000)
    precondition(SignalHunt.grouped(detector.active, watches: [HuntWatch(frequency: 5_938_000, name: "Keep")]).count == 3)
    let hunt = SignalHunt(preferences: preferences, store: HuntReportStore(url: folder.appendingPathComponent("explorer.json")))
    await hunt.prepare(using: HuntIndex())
    hunt.range = window
    hunt.enabled = true
    hunt.minimumSeconds = 1
    hunt.update(detector, session: session, now: now)
    precondition(hunt.signals.isEmpty)
    feed(1.1)
    hunt.update(detector, session: session, now: now.addingTimeInterval(1.1))
    precondition(hunt.signals.count == 2 && hunt.hints.count == 2)
    snap.tunedFrequency = 8_000_000
    feed(2)
    precondition(detector.active.isEmpty && detector.floor == nil && window.issue(snap) != nil)

    // Explicit windows can cross service boundaries without changing ReceiverMode.
    snap.mode = .weather
    snap.tunedFrequency = 162_500_000
    snap.tunerOffset = 0
    bins = Array(repeating: -80, count: 8192)
    bins[4896] = -44
    let outside = SpectrumRange("162.65", "162.75")!
    detector.receive(snap, rows: [bins], sensitivity: .normal)
    precondition(detector.active.isEmpty)
    detector.receive(snap, rows: [bins], sensitivity: .normal, range: outside)
    precondition(detector.active.count == 1)
    // One broad area has a higher noise floor and a small spike.
    snap.mode = .shortwaveAM
    snap.tunedFrequency = 6_050_000
    snap.tunerOffset = 128_000
    for i in 4608..<4864 { bins[i] = -72 }
    bins[4700] = -65
    detector.receive(snap, rows: [bins], sensitivity: .normal)
    detector.receive(snap, rows: [bins], sensitivity: .normal)
    precondition(!detector.active.contains { $0.peak == 4700 })
    for _ in 0..<2 { detector.receive(snap, rows: [bins], sensitivity: .normal, suppressNoise: false) }
    precondition(detector.active.contains { $0.peak == 4700 })

    let listener = SpectrumLocation(latitude: 40, longitude: -90)
    let day = ShortwaveSchedule.utc.startOfDay(for: now)
    func broadcast(_ id: Int, _ site: String, _ lat: Double, _ lon: Double, _ power: Int) -> ShortwaveBroadcast {
        ShortwaveBroadcast(id: id, frequency: 5_935_000, startMinute: 0, endMinute: 1440, firstDay: day,
            lastDay: day, weekdays: "1234567", broadcaster: site, site: site, languages: [], target: "",
            zones: [], modulation: "D", powerKW: power, transmitter: SpectrumLocation(latitude: lat, longitude: lon))
    }
    let guide = ShortwaveSchedule(season: "B26", downloaded: now, broadcasts: [
        broadcast(1, "Far", 30, 91, 100), broadcast(2, "Near", 36, -87, 100), broadcast(3, "Low power", 36, -87, 1)])
    let index = HuntIndex(schedule: guide)
    let hint = index.hint(grouped[0], hunting: true, at: now, listener: listener)
    precondition(hint.stations.first?.site == "Near" && hint.stations.count == 3)
    precondition(hint.pathDetails.first!.contains("100 kW") && hint.pathDetails.first!.contains("dark"))
    precondition(ShortwaveSchedule.coordinate("086W54", latitude: false) == -86.9)
    precondition(ShortwaveSchedule.coordinate("090W99", latitude: false) == nil)
    let directory = SpectrumDirectory()
    precondition(directory.match(.railroad, hz: 160_950_000)?.1 == "AAR 056")
    precondition(directory.match(.marine, hz: 156_800_000)?.1.contains("16") == true)
    precondition(directory.match(.amateur, hz: 7_074_250)?.1.contains("FT8") == true)
    precondition(directory.match(.general, hz: 7_074_250) == nil)
    var run = OvernightSession(start: now, deadline: now.addingTimeInterval(90), device: 1,
        receiver: "Demo", dial: 6_050_000, mode: .shortwaveAM, keepAwake: false)
    run.monitoredRange = window
    for n in 1...40 {
        run.sample(until: now.addingTimeInterval(Double(n)), health: .active, noise: -80,
                   detections: [grouped[0]], hints: [grouped[0].id: hint])
    }
    let copy = try JSONDecoder().decode(OvernightSession.self, from: JSONEncoder().encode(run))
    precondition(copy.ranked.first?.confidence == "High" && copy.ranked.first?.candidates?.count == 3)
    precondition(index.alternatives(for: 5_935_000, during: copy, listener: listener).first!.contains("Near"))
    precondition(copy.monitoredRange == window && copy.summary.contains("100 kW"))
    print("PASS: Explorer range limits, peak isolation, minimum duration, local noise, grouping, watches, profile hints, HFCC path ranking and report round trip")
}
