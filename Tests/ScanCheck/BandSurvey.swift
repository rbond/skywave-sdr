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
        checkMonitorDCSpikes(broadcast: fm)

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

    @MainActor private static func checkMonitorDCSpikes(broadcast: BackgroundBandSlice) {
        // Fix this tuning directly so the fixture also covers plans that cannot move
        // their center away from the monitored band. The GMRS dial is 128 kHz lower.
        let center: UInt32 = 462_637_500, group: UInt32 = 462_638_000, other: UInt32 = 462_575_000
        let range = SpectrumRange("462.540", "462.735")!
        let station = PinnedStation(frequency: center - ReceiverMode.gmrsFM.tunerOffset, mode: .gmrsFM, name: "GMRS")
        let slice = BackgroundBandSlice(station: station, range: range, requested: range,
                                        patrol: nil, dwell: 8, hunting: false)
        var origin = Date(timeIntervalSinceReferenceDate: 50_000)
        let floor = [Float](repeating: -85, count: 8192)
        let dc = floor.count / 2
        var spike = floor
        spike[dc] = -60
        var hann = spike
        hann[dc - 1] = -66
        hann[dc + 1] = -66
        var monitor = BackgroundBandDetector(slice: slice, threshold: 10)
        var sample = RadioSnapshot(running: true, spectrum: [Float](repeating: -85, count: 256),
                                   tunedFrequency: station.frequency, tuneEpoch: 1, mode: station.mode,
                                   tunerOffset: station.mode.tunerOffset)
        func receive(_ ticks: ClosedRange<Int>, _ levels: [Float]) -> [UInt32: DiscoveryReading]? {
            var check: [UInt32: DiscoveryReading]?
            for tick in ticks {
                sample.frame = tick + 1
                if sample.mode == .broadcastFM { sample.spectrum = levels }
                else { sample.activitySpectrum = levels }
                check = monitor.receive(sample, at: origin.addingTimeInterval(Double(tick) / 10),
                                        rules: DiscoveryRules(), learned: [:])
                if check == nil { precondition(monitor.dcSuppressed.isEmpty && monitor.captureSignals.isEmpty) }
            }
            return check
        }
        for bins in [spike, hann] {
            monitor = BackgroundBandDetector(slice: slice, threshold: 10)
            precondition(receive(0...9, bins) == nil)
            let first = receive(10...10, bins)
            precondition(first != nil && monitor.valid && first?.values.contains(where: \.visible) == false)
            precondition(monitor.dcSuppressed.contains(center) && monitor.dcSuppressed.contains(group))
            precondition(monitor.captureSignals.isEmpty)
            // Don't mask a quiet check once the line has disappeared.
            precondition(receive(11...19, bins) == nil)
            precondition(receive(20...20, floor)?.isEmpty == true && monitor.dcSuppressed.isEmpty)
        }
        var pair = hann
        pair[dc - Int(center - other) / 250] = -50
        monitor = BackgroundBandDetector(slice: slice, threshold: 10)
        precondition(receive(0...0, pair) == nil)
        for second in 1...7 {
            let check = receive((second * 10 - 9)...(second * 10), pair)
            precondition(check?[other]?.visible == true && check?.values.filter(\.visible).count == 1)
            precondition(monitor.dcSuppressed.contains(center) && Set(monitor.captureSignals.keys) == [other])
        }
        precondition(monitor.captureSignals[other]!.duration >= 5)
        // Duplicate deliveries, an overloaded frame, a gap and a retune cannot
        // replay the last suppression or count an invalid frame as a quiet check.
        precondition(receive(70...70, pair) == nil && !monitor.valid)
        sample.rfOverload = true
        precondition(receive(71...71, pair) == nil && !monitor.valid)
        sample.rfOverload = false
        precondition(receive(72...72, hann) == nil && monitor.valid)
        precondition(receive(73...82, hann) != nil && monitor.dcSuppressed.contains(center))
        precondition(receive(110...110, hann) == nil && monitor.valid)
        precondition(receive(111...120, hann) != nil && monitor.dcSuppressed.contains(center))
        sample.tuneEpoch += 1
        origin.addTimeInterval(12.1) // Fresh epoch, frame numbers restart but the clock keeps advancing.
        precondition(receive(0...0, floor) == nil && monitor.valid)
        precondition(receive(1...10, floor)?.isEmpty == true && monitor.dcSuppressed.isEmpty)
        print("PASS: GMRS removes persistent DC before captures, preserves simultaneous signals and resets at interruptions")

        var broad = hann
        for i in (dc - 9)...(dc + 9) where abs(i - dc) > 1 { broad[i] = -65 }
        var nearby = floor
        nearby[dc + 2] = -60
        for (levels, peak) in [(broad, dc), (nearby, dc + 2)] {
            monitor = BackgroundBandDetector(slice: slice, threshold: 10)
            let check = receive(0...10, levels)
            precondition(monitor.dcSuppressed.isEmpty && check?[group]?.visible == true)
            precondition(monitor.captureSignals[group]?.peak == peak)
        }
        monitor = BackgroundBandDetector(slice: slice, threshold: 10, filterDCSpikes: false)
        precondition(receive(0...10, hann)?[group]?.visible == true && monitor.dcSuppressed.isEmpty)
        precondition(monitor.captureSignals[group]?.peak == dc)

        // One 8 kHz display bucket isn't evidence for a narrow center artifact.
        monitor = BackgroundBandDetector(slice: broadcast, threshold: 10)
        var pooled = [Float](repeating: -85, count: 256)
        pooled[128] = -60
        sample = RadioSnapshot(running: true, spectrum: pooled, tunedFrequency: broadcast.station.frequency)
        precondition(receive(0...10, pooled)?[88_900_000]?.visible == true && monitor.dcSuppressed.isEmpty)
        print("PASS: broad and shifted center signals, opt-out and coarse WFM retain normal band detection")
    }
}
