import Foundation

enum ReceiverAntenna { case a, b, highZ }

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}
private func amplitude(_ stereo: [Float], at frequency: Double, skip: Int = 4_800) -> Double {
    let frames = stereo.count / 2
    guard frames > skip else { return 0 }
    var real = 0.0, imaginary = 0.0
    for n in skip..<frames {
        let phase = 2 * Double.pi * frequency * Double(n) / 48_000
        real += Double(stereo[2*n]) * cos(phase)
        imaginary += Double(stereo[2*n]) * sin(phase)
    }
    return 2 * hypot(real, imaginary) / Double(frames - skip)
}
private func tones(_ count: Int, first: Double = 1_200, second: Double = 700) -> [Float] {
    (0..<count).flatMap { n -> [Float] in
        let t = Double(n) / 48_000
        let value = Float(0.2 * sin(2 * .pi * first * t) + 0.05 * sin(2 * .pi * second * t))
        return [value, value]
    }
}
private func run(_ processor: ListeningAudioFilters, _ input: [Float], block: Int = 960) -> [Float] {
    var output: [Float] = []
    for start in stride(from: 0, to: input.count, by: block) {
        output += processor.process(Array(input[start..<min(input.count, start + block)]))
    }
    check(output.count == input.count && output.allSatisfy(\.isFinite), "Filters must retain frame count and finite output")
    return output
}

@main struct SignalControlsCheck {
    private static func checkSquelch() throws {
        let defaults = ReceiverSquelchSettings()
        check(defaults == ReceiverSquelchSettings(mode: .off, threshold: 12, margin: 6), "Squelch must default to bypass")
        var status = RemoteSignalControls(receiverID: "sdr:test", mode: "Broadcast FM", frequency: 94_900_000,
            settings: ReceiverSignalSettings(), hardwareBandwidths: [], hardwareBandwidthSupported: false,
            sdrplay: false, highZ: false, voice: false, blankerSupported: true)
        let legacy = try JSONEncoder().encode(status)
        let legacyJSON = try JSONSerialization.jsonObject(with: legacy) as! [String: Any]
        let decoded = try JSONDecoder().decode(RemoteSignalControls.self, from: legacy)
        check(legacyJSON["squelch"] == nil && decoded.valid && decoded.squelch == nil, "Legacy controls must omit squelch")
        for mode in ReceiverSquelchSettings.Mode.allCases {
            for (threshold, margin) in [(1, 1), (35, 20)] {
                status.squelch = ReceiverSquelchSettings(mode: mode, threshold: threshold, margin: margin)
                let copy = try JSONDecoder().decode(RemoteSignalControls.self, from: JSONEncoder().encode(status))
                check(copy.valid && copy == status, "Valid squelch values must survive remote transport")
            }
            for (threshold, margin) in [(0, 6), (36, 6), (12, 0), (12, 21)] {
                status.squelch = ReceiverSquelchSettings(mode: mode, threshold: threshold, margin: margin)
                check(!status.valid, "Invalid squelch settings must be rejected in all modes")
            }
        }
        print("PASS: squelch defaults, legacy control compatibility, bounds and transport")
    }

    static func main() throws {
        try checkSquelch()
        let input = tones(48_000)
        let defaults = ListeningAudioFilters()
        check(run(defaults, input) == input, "Disabled filters must be an exact bypass")
        var settings = ListeningFilterSettings()
        settings.manualNotch = true; settings.notchFrequency = 1_200; settings.notchWidth = 80
        let manual = ListeningAudioFilters(); manual.configure(settings, voice: true)
        let notched = run(manual, input)
        check(amplitude(notched, at: 1_200) < 0.002, "Manual notch must reject the selected tone by at least 40 dB")
        check(amplitude(notched, at: 700) > 0.045, "Manual notch must preserve the neighboring wanted tone")

        settings = ListeningFilterSettings(); settings.highPass = 300; settings.lowPass = 3_200
        let passband = ListeningAudioFilters(); passband.configure(settings, voice: true)
        let low = run(passband, tones(48_000, first: 50, second: 1_000))
        check(amplitude(low, at: 50) < 0.008, "Voice high-pass must reject rumble")
        check(amplitude(low, at: 1_000) > 0.045, "Voice passband must preserve speech frequencies")
        let highProcessor = ListeningAudioFilters(); highProcessor.configure(settings, voice: true)
        let high = run(highProcessor, tones(48_000, first: 12_000, second: 1_000))
        check(amplitude(high, at: 12_000) < 0.015, "Voice low-pass must reject high-frequency hiss")

        settings = ListeningFilterSettings(); settings.autoNotch = true; settings.autoNotchDepth = 30
        let auto = ListeningAudioFilters(); auto.configure(settings, voice: true)
        let tracked = run(auto, tones(96_000))
        check(amplitude(Array(tracked.suffix(48_000)), at: 1_200, skip: 0) < 0.015, "Auto notch must acquire and suppress a persistent tone")
        check(amplitude(Array(tracked.suffix(48_000)), at: 700, skip: 0) > 0.04, "Auto notch must retain the other tone")
        auto.configure(ListeningFilterSettings(), voice: true)
        check(run(auto, input) == input, "Turning filters off must restore exact bypass")

        var seed: UInt64 = 42
        let noise = (0..<144_000).flatMap { _ -> [Float] in
            seed = seed &* 6364136223846793005 &+ 1
            let value = Float(Double(seed >> 32) / Double(UInt32.max) - 0.5) * 0.16
            return [value, value]
        }
        settings = ListeningFilterSettings(); settings.noiseReduction = .medium
        let denoiser = ListeningAudioFilters(); denoiser.configure(settings, voice: true)
        let cleaned = run(denoiser, noise, block: 1_474)
        let before = noise.suffix(96_000).reduce(0.0) { $0 + Double($1 * $1) }
        let after = cleaned.suffix(96_000).reduce(0.0) { $0 + Double($1 * $1) }
        check(after < before * 0.5, "SpeexDSP must reduce learned stationary noise by at least 3 dB")
        let musicBypass = ListeningAudioFilters(); musicBypass.configure(settings, voice: false)
        check(run(musicBypass, input) == input, "Voice denoising must not modify broadcast music")

        var blanker = ImpulseNoiseBlanker()
        settings = ListeningFilterSettings(); settings.blanker = true
        blanker.configure(settings, rate: 48_000)
        for _ in 0..<10_000 { _ = blanker.process(i: 0.05, q: 0) }
        let pulse = blanker.process(i: 1, q: 0)
        check(pulse.0 == 0 && pulse.1 == 0, "Blanker must remove an impulse above background")
        for _ in 0..<50 { _ = blanker.process(i: 0.05, q: 0) }
        check(blanker.process(i: 0.05, q: 0).0 == 0.05, "Blanker must release after the configured pulse duration")
        settings.blanker = false; blanker.configure(settings, rate: 48_000)
        check(blanker.process(i: 1, q: -1) == (1, -1), "Disabled blanker must preserve I/Q")

        var filters = ReceiverSignalSettings(); filters.audio = settings; filters.hardware.broadcastNotch = true
        filters.hardware.bandwidth = 200_000
        check(!filters.effective(mode: .broadcastFM, frequency: 99_500_000, antenna: .a, sdrplay: true).hardware.broadcastNotch, "Hardware notch must bypass the wanted FM broadcast")
        check(!filters.effective(mode: .amateurUSB, frequency: 7_100_000, antenna: .highZ, sdrplay: true).hardware.broadcastNotch, "Hardware notch must bypass Hi-Z")
        let hf = filters.effective(mode: .amateurUSB, frequency: 7_100_000, antenna: .a, sdrplay: true)
        check(hf.hardware.broadcastNotch && hf.hardware.bandwidth == 0, "Keep hardware notch outside broadcast bands and bypass IF widths that exclude offset tuning")
        check(filters.effective(mode: .hdRadio, frequency: 99_500_000, antenna: .a, sdrplay: true) == ReceiverSignalSettings(), "Digital modes must retain their decoder profile")
        check(!ReceiverMode.amateurUSB.hardwareBandwidths(sdrplay: true).contains(200_000), "Bandwidth choices must include the offset channel")
        let legacy = Data(#"{"gainByReceiver":{"radio":{"rspAutomaticIF":false,"rspIFReduction":36}},"bandwidthByMode":{"Broadcast FM":180000},"stepByMode":{"Broadcast FM":100000}}"#.utf8)
        let saved = try JSONDecoder().decode(ReceiverDeskSettings.self, from: legacy)
        check(saved.gainByReceiver["radio"]?.rspIFReduction == 36 && saved.signalByReceiver.isEmpty && saved.bandwidthByMode["Broadcast FM"] == 180_000, "Existing saved gains and bandwidths must migrate")
        check(saved.squelchByReceiver.isEmpty, "Existing installations must start with squelch off")
        var desk = saved
        let adaptive = ReceiverSquelchSettings(mode: .adaptive)
        desk.squelchByReceiver["radio"] = [ReceiverMode.broadcastFM.rawValue: adaptive, ReceiverMode.hdRadio.rawValue: adaptive,
            ReceiverMode.amateurUSB.rawValue: ReceiverSquelchSettings(mode: .manual, threshold: 0)]
        let reloaded = try JSONDecoder().decode(ReceiverDeskSettings.self, from: JSONEncoder().encode(desk))
        check(reloaded.squelchByReceiver["radio"] == [ReceiverMode.broadcastFM.rawValue: adaptive],
            "Persistence must discard unsupported modes and invalid levels while keeping valid squelch")
        let legacyGain = try JSONDecoder().decode(ReceiverGainSettings.self, from: Data(#"{"rspAutomaticIF":false,"rspIFReduction":48,"rspLNA":3}"#.utf8))
        check(legacyGain.valid && legacyGain.rspLNA == 3 && legacyGain.rspIFReduction == 48, "Shared gain model must preserve existing saved values")
        var invalidGain = legacyGain; invalidGain.rspIFReduction = 60
        check(!invalidGain.valid, "Reject out-of-range IF reduction")
        invalidGain = legacyGain; invalidGain.rspLNA = 9
        check(!invalidGain.valid, "Reject out-of-range LNA states")
        let boundedGain = RemoteReceiverGain(settings: legacyGain, maximumLNA: 8, rtlTunerGains: [0, 125, 297], error: nil, overload: false)
        check(boundedGain.valid, "Valid receiver gain metadata")
        var invalidMetadata = boundedGain; invalidMetadata.maximumLNA = -1
        check(!invalidMetadata.valid, "Reject invalid remote picker bounds")
        invalidMetadata = boundedGain; invalidMetadata.rtlTunerGains = [0, 0]
        check(!invalidMetadata.valid, "Reject duplicate tuner steps")
        filters.audio.notchFrequency = .nan
        check(!filters.valid, "Reject non-finite remote settings")
        filters.audio.notchFrequency = 1_200
        let roundtrip = try JSONDecoder().decode(ReceiverSignalSettings.self, from: JSONEncoder().encode(filters))
        check(roundtrip == filters, "Filter settings must survive persistence and remote transport")
        print(String(format: "PASS: Signal Controls DSP, tone rejection, passband, impulse blanking, migration and mode guards. SpeexDSP stationary-noise reduction: %.1f dB", 10 * log10(before / after)))
    }
}
