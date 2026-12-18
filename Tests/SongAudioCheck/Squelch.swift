@testable import SkywaveSDR

/// 2.048 MHz capture, 8192 FFT bins, 250 Hz per bin. The dial is 128 kHz
/// below the capture center in most modes, but some tune directly at DC.
private func station(_ mode: ReceiverMode, floor: [Float], center: Int) -> [Float] {
    var bins = floor
    switch mode {
    case .broadcastFM:
        for bin in (center - 100)...(center + 100) { bins[bin] = -40 }
    case .aviationAM:
        bins[center - 4] = -40
        bins[center + 4] = -40
    case .amateurUSB, .aviationHF:
        bins[center + 4] = -40
    case .amateurLSB:
        bins[center - 4] = -40
    default:
        if mode.isAM {
            bins[center - 1] = -46
            bins[center] = -40
            bins[center + 1] = -46
        } else {
            bins[center + 4] = -40
        }
    }
    return bins
}

func checkSquelchSpectra() throws {
    try checkSpectrumChunks()
    let modes = ReceiverMode.allCases.filter { ![.adsb, .ais, .hdRadio].contains($0) }
    let samples = [Float](repeating: 0.5, count: 480 * 2) // 10 ms of stereo PCM
    let floor = [Float](repeating: -85, count: 8192)
    for mode in modes {
        let width = mode.defaultDeskBandwidth(at: 153_000_000) ?? 0
        try check(width > 0, "Missing listening bandwidth for \(mode.rawValue)")
        let center = floor.count / 2 - Int(mode.tunerOffset) / 250
        let signal = station(mode, floor: floor, center: center)
        for setting in [ReceiverSquelchSettings.Mode.manual, .adaptive] {
            let label = "\(mode.rawValue) \(setting.rawValue)"
            let settings = ReceiverSquelchSettings(mode: setting, threshold: 12, margin: 6)
            var gate = ListeningSquelch()
            func feed(_ bins: [Float]) -> [Float] {
                gate.process(samples, bins: bins, mode: mode, bandwidth: width, settings: settings)
            }

            for level in -115 ... -85 {
                let output = feed([Float](repeating: Float(level), count: floor.count))
                try check(!gate.open && output.allSatisfy { $0 == 0 }, "\(label) opened on rising flat noise")
            }
            for _ in 0..<20 {
                _ = feed(floor)
                try check(!gate.open, "\(label) opened on static noise")
            }
            if mode.tunerOffset == 0 || mode.sideband != nil {
                var interference = floor
                if let sideband = mode.sideband {
                    interference[center + (sideband == .upper ? -4 : 4)] = -20
                } else {
                    interference[center - 1] = -26
                    interference[center] = -20
                    interference[center + 1] = -26
                }
                for _ in 0..<20 {
                    _ = feed(interference)
                    try check(!gate.open, "\(label) admitted DC or the opposite sideband")
                }
            }

            // At 9 dB above the floor, the station clears a 6 dB adaptive
            // margin but falls below the 12 dB manual threshold.
            let weak = signal.map { min($0, -76) }
            _ = feed(weak)
            try check(gate.open == (setting == .adaptive), "\(label) applied the wrong sensitivity")

            for block in 0..<100 {
                let output = feed(signal)
                if block >= 10 {
                    try check(gate.open && output == samples, "\(label) lost a sustained signal")
                }
            }
            for _ in 0..<24 {
                let output = feed(floor)
                try check(gate.open && output == samples, "\(label) cut off a short speech gap")
            }
            let fade = feed(floor)
            try check(!gate.open && fade.count == samples.count && fade[0] > fade[fade.count - 1],
                      "\(label) must fade down at 250 ms")
            for _ in 0..<7 { _ = feed(floor) }
            let muted = feed(floor)
            try check(!gate.open && muted.allSatisfy { abs($0) < 0.000_001 }, "\(label) failed to mute")
            let bypass = gate.process(samples, bins: [], mode: mode, bandwidth: width,
                                      settings: ReceiverSquelchSettings(mode: .off))
            try check(gate.open && bypass == samples, "\(label) must immediately bypass with squelch off")
        }
    }
    try checkAdaptiveRecovery(samples)
    print("PASS: manual and adaptive squelch in \(modes.count) analog modes, noise rejection, hang, fade and bypass")
}

private func checkSpectrumChunks() throws {
    var seed: UInt32 = 91
    let bytes: [UInt8] = (0..<16_384).map { _ in
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return UInt8(seed >> 24)
    }
    let fft = ListeningSpectrum()
    for start in stride(from: 0, to: 14_336, by: 2_048) {
        try check(fft.spectrum(Array(bytes[start..<(start + 2_048)])).isEmpty, "Published a partial FFT")
    }
    let bins = fft.spectrum(Array(bytes.suffix(2_048)))
    let reference = ReceiverRadio.spectrum(bytes, fftSize: 8192, binCount: 8192)
    try check(bins.count == 8192 && bins == fft.spectrum(bytes), "Split reads changed gate measurements")
    try check(zip(bins, reference).allSatisfy { abs($0 - $1) < 0.02 }, "Gate changed display spectrum levels")
}

/// A drop in broadband noise should not open the gate instantly. A weak
/// station should become audible once the adaptive estimate settles.
private func checkAdaptiveRecovery(_ samples: [Float]) throws {
    var gate = ListeningSquelch()
    let settings = ReceiverSquelchSettings(mode: .adaptive, threshold: 12, margin: 6)
    func feed(_ bins: [Float]) {
        _ = gate.process(samples, bins: bins, mode: .shortwaveAM, bandwidth: 8_000, settings: settings)
    }
    let loud = [Float](repeating: -60, count: 8192)
    var quiet = [Float](repeating: -100, count: 8192)
    quiet[3584] = -90
    feed(loud)
    feed(quiet)
    try check(!gate.open, "Adaptive squelch forgot the previous noise floor immediately")
    for _ in 0..<150 { feed(quiet) }
    try check(gate.open, "Adaptive squelch failed to recover a weak station after a noise floor drop")
}
