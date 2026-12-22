import Foundation

extension ScanChecks {
    @MainActor static func checkBandSurvey() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("band-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "BandSurvey-\(UUID())"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let radio = FakeRadio()
        let rtl = RadioDevice(id: 0, name: "Band survey RTL", identity: "survey-rtl")
        let session = RadioSession(radio: radio, preferences: prefs,
            pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
            transmissionFolder: folder.appendingPathComponent("clips"))
        var plan = ActivityMonitorPlan()
        plan.name = "Two meters"
        plan.isBandDiscovery = true
        plan.receiverID = rtl.physicalIdentity
        let band = ActivityMonitorRange(lower: 144_000_000, upper: 148_000_000, step: 0, mode: .amateurFM)
        plan.ranges = [band]
        let slices = try BackgroundBandSlice.slices(for: plan, session: session, device: rtl)
        precondition(slices.count == 3 && slices.first?.range.lower == band.lower && slices.last?.range.upper == band.upper)
        for (i, slice) in slices.enumerated() {
            if i > 0 { precondition(slices[i - 1].range.upper + 1 == slice.range.lower) }
            let center = slice.station.frequency + band.mode.tunerOffset
            let half = band.mode.radioRate / 2
            precondition(center - half + 128_000 <= slice.range.lower && center + half - 128_000 >= slice.range.upper)
        }
        plan.ranges[0].step = 1
        let same = try plan.targets(in: session, device: rtl).compactMap(\.slice)
        precondition(same.map(\.range) == slices.map(\.range))
        plan.recordAudio = true
        precondition((try? plan.targets(in: session, device: rtl)) == nil)
        plan.recordAudio = false
        plan.ranges.append(band)
        precondition((try? BackgroundBandSlice.slices(for: plan, session: session, device: rtl)) == nil)
        for mode in [ReceiverMode.ais, .adsb, .hdRadio, .shortwaveAM] {
            plan.ranges = [.init(lower: band.lower, upper: band.upper, step: 0, mode: mode)]
            precondition((try? BackgroundBandSlice.slices(for: plan, session: session, device: rtl)) == nil)
        }
        for (low, high) in [(UInt32(1_000), UInt32.max), (1_000_000, 500_000_000), (2_000_000, 1_000_000),
                            (144_000_000, 144_000_020)] {
            plan.ranges = [.init(lower: low, upper: high, step: 0, mode: .amateurFM)]
            precondition((try? BackgroundBandSlice.slices(for: plan, session: session, device: nil)) == nil)
        }
        plan.ranges = [.init(lower: 1_700_000, upper: 1_740_000, step: 0, mode: .shortwaveAM)]
        let lowBand = try BackgroundBandSlice.slices(for: plan, session: session, device: rtl)
        precondition(lowBand.first?.station.frequency == ReceiverMode.shortwaveRange.lowerBound)
        print("PASS: disjoint guarded 2 m captures, tuner offsets, step-independent planning and band limits")

        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "Band survey RSP",
                              family: .sdrplay, identity: "survey-rsp")
        let top = rsp.family.frequencyRange.upperBound
        let widths: [UInt32] = [1_279_999, 1_280_000, 1_280_001, 162_560_001]
        for mode in [ReceiverMode.amateurFM, .broadcastFM] {
            for width in widths {
                plan.ranges = [.init(lower: top - width, upper: top, step: 0, mode: mode)]
                let captures = try BackgroundBandSlice.slices(for: plan, session: session, device: rsp)
                precondition(captures.count == Int((width + 1_279_999) / 1_280_000))
                var next = top - width
                for capture in captures {
                    let center = capture.station.frequency + mode.tunerOffset
                    precondition(capture.range.lower == next && capture.range.upper > next)
                    precondition(center - 640_000 <= next && center + 640_000 >= capture.range.upper)
                    next = capture.range.upper + 1
                }
                precondition(next == top + 1)
            }
        }
        print("PASS: SDRplay coverage stays within the guarded 1.536 MHz IF at both FFT resolutions")

        let slice = slices[1]
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let first: UInt32 = 146_520_000, second: UInt32 = 146_535_000
        radio.signals = [first, second, 146_670_000]
        _ = radio.scanTune(slice.station.frequency, mode: slice.station.mode)
        var monitor = BackgroundBandDetector(slice: slice, threshold: 12)
        var rules = DiscoveryRules()
        var learned = [UInt32: NoiseFingerprint]()
        func receive(_ frame: RadioSnapshot, _ seconds: Double) -> [UInt32: DiscoveryReading]? {
            monitor.receive(frame, at: start.addingTimeInterval(seconds), rules: rules, learned: learned)
        }
        let initial = radio.snapshot()
        precondition(receive(initial, 0) == nil && monitor.valid)
        precondition(receive(initial, 1) == nil && !monitor.valid)
        let hits = receive(radio.snapshot(), 1)
        precondition(hits?.count == 2 && hits?[first]?.visible == true && hits?[second]?.margin == 45)
        precondition(receive(radio.snapshot(), 1.5) == nil)
        rules.exclusions = [DiscoveryExclusion("146.520", "")!]
        rules.suppressLearned = true
        learned[second] = NoiseFingerprint(levels: [0: 45])
        let filtered = receive(radio.snapshot(), 2)
        precondition(filtered?.count == 1 && filtered?[second]?.visible == false)
        rules.allowed = [second]
        precondition(receive(radio.snapshot(), 3)?[second]?.visible == true)
        radio.signals = []
        precondition(receive(radio.snapshot(), 4)?.isEmpty == true)
        radio.signals = [second]
        radio.signalLevel = -79
        precondition(receive(radio.snapshot(), 5)?.isEmpty == true && receive(radio.snapshot(), 6)?.isEmpty == true)
        monitor = BackgroundBandDetector(slice: slice, threshold: 5)
        precondition(receive(radio.snapshot(), 7) == nil && receive(radio.snapshot(), 8)?[second]?.margin == 6)
        print("PASS: simultaneous in-band peaks, quiet coverage, exclusions, learned noise and custom thresholds")

        for fault in 0..<6 {
            var bad = radio.snapshot()
            switch fault {
            case 0: bad.rfOverload = true
            case 1: bad.replaying = true
            case 2: bad.tunedFrequency += 1
            case 3: bad.tunerOffset = 0
            case 4: bad.activitySpectrum[200] = .nan
            default: bad.inputRate /= 2
            }
            let t = Double(9 + 2 * fault)
            precondition(receive(bad, t) == nil && !monitor.valid)
            precondition(receive(radio.snapshot(), t + 1) == nil && monitor.valid)
        }
        precondition(receive(radio.snapshot(), 21)?[second]?.visible == true)
        _ = radio.scanTune(slice.station.frequency, mode: slice.station.mode)
        precondition(receive(radio.snapshot(), 22) == nil && receive(radio.snapshot(), 26) == nil)
        print("PASS: stale, overloaded, replayed, malformed and interrupted RF frames never count as quiet samples")

        // Both overlapping RF captures see this carrier. Its discovery key
        // belongs only to the slice starting at the boundary.
        radio.signalLevel = -40
        let boundary = slices[2].range.lower
        radio.signals = [boundary]
        for i in 1...2 {
            let visit = slices[i]
            _ = radio.scanTune(visit.station.frequency, mode: visit.station.mode)
            monitor = BackgroundBandDetector(slice: visit, threshold: 12)
            precondition(receive(radio.snapshot(), 30) == nil)
            let reading = receive(radio.snapshot(), 31)
            precondition(i == 1 ? reading?.isEmpty == true : reading?[boundary]?.visible == true)
        }
        print("PASS: overlapping RF captures record a boundary signal exactly once")

        plan.ranges = [.init(lower: 88_000_000, upper: 89_791_999, step: 0, mode: .broadcastFM)]
        let fm = try BackgroundBandSlice.slices(for: plan, session: session, device: rtl)[0]
        monitor = BackgroundBandDetector(slice: fm, threshold: 12)
        var spectrum = [Float](repeating: -85, count: 256)
        for i in 122...134 { spectrum[i] = -40 }
        var broadcast = RadioSnapshot(running: true, spectrum: spectrum, frame: 1, tunedFrequency: fm.station.frequency)
        precondition(receive(broadcast, 32) == nil && monitor.valid)
        broadcast.frame += 1
        precondition(receive(broadcast, 33)?[88_900_000]?.visible == true)
        print("PASS: pooled broadcast FM spectra and a nearly full slice retain both edge guards")

        plan.ranges = [.init(lower: 7_200_000, upper: 7_600_000, step: 0, mode: .shortwaveAM)]
        radio.signals = [7_490_000]
        radio.signalLevel = -77
        for hunting in [false, true] {
            plan.shortwaveHunting = hunting
            let shortwave = try BackgroundBandSlice.slices(for: plan, session: session, device: rtl)[0]
            _ = radio.scanTune(shortwave.station.frequency, mode: shortwave.station.mode)
            monitor = BackgroundBandDetector(slice: shortwave, threshold: 12)
            for i in 0...30 {
                let readings = receive(radio.snapshot(), 40 + Double(i) / 10)
                if i == 10 { precondition(readings?.isEmpty == true) }
                if i == 30 { precondition(readings?.isEmpty == !hunting) }
            }
        }
        print("PASS: shortwave hunting admits a sustained weak carrier only after integration")
    }
}
