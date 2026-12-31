import AVFoundation

@main @MainActor
struct PlaybackEqualizerCheck {
    static func main() throws {
        checkSettings()
        checkResponse()
        checkTransitions()
        print("PASS: EQ settings, tone response, stereo isolation, bypass and smoothing")
        if CommandLine.arguments.contains("--engine") {
            try checkPlayback()
            print("PASS: offline live playback, EQ changes during replay and filter reset on retune")
        }
    }

    static func checkSettings() {
        let eq = PlaybackEqualizer()
        let other = PlaybackEqualizer()
        precondition(!eq.settings.enabled && eq.settings.preset == .flat)
        let presets: [(PlaybackEqualizerPreset, [Int])] = [
            (.flat, [0, 0, 0, 0, 0]), (.speech, [-6, -3, 2, 4, -2]),
            (.music, [3, 0, -1, 1, 3]), (.softHighs, [0, 1, 0, -3, -6])
        ]
        for (preset, gains) in presets {
            eq.setEnabled(false)
            eq.apply(preset)
            precondition(eq.settings.enabled && eq.settings.preset == preset && eq.settings.gains == gains)
            precondition(eq.settings.trim(sampleRate: 48_000) == gains.max()!)
        }
        eq.setEnabled(false)
        eq.setGain(7, at: 2)
        precondition(eq.settings.enabled && eq.settings.preset == nil)
        eq.setEnabled(false)
        precondition(eq.settings.gains == [0, 1, 7, -3, -6] && eq.settings.trim(sampleRate: 48_000) == 0)
        eq.setEnabled(true)
        precondition(eq.settings.trim(sampleRate: 48_000) == 7)
        eq.setGain(-99, at: 2)
        eq.setGain(99, at: 4)
        precondition(eq.settings.gains == [0, 1, -12, -3, 12])
        precondition(eq.settings.trim(sampleRate: 12_000) == 1 && eq.settings.trim(sampleRate: 44_100) == 12)
        precondition(!other.settings.enabled && other.settings.preset == .flat, "Receivers shared settings")
    }

    static func tone(_ hz: Double, rate: Double) -> [Float] {
        let step = 2 * Double.pi * hz / rate
        return (0..<Int(rate / 5)).map { Float(0.1 * sin(Double($0) * step)) }
    }

    // Each measurement spans whole cycles of the 0.1 amplitude test tone.
    static func gain(_ samples: ArraySlice<Float>) -> Double {
        let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)
        return 10 * log10(power / 0.005)
    }

    static func process(_ filter: PlaybackEqualizerFilter, _ input: [Float], onRight: Bool = false) -> [Float] {
        var sound = input
        var quiet = [Float](repeating: 0, count: input.count)
        sound.withUnsafeMutableBufferPointer { a in
            quiet.withUnsafeMutableBufferPointer { b in
                // Odd-sized callbacks catch accidental resets at buffer boundaries.
                for start in stride(from: 0, to: input.count, by: 127) {
                    let left = a.baseAddress! + start, right = b.baseAddress! + start
                    filter.process(left: onRight ? right : left, right: onRight ? left : right,
                                   frames: min(127, input.count - start))
                }
            }
        }
        precondition(quiet.allSatisfy { $0 == 0 }, "Audible signal leaked into the silent channel")
        return sound
    }

    static func checkResponse() {
        let eq = PlaybackEqualizer()
        eq.apply(.speech)
        // Reference gains in dB from the five Web Audio biquads (Q=1, S=1) with 4 dB trim.
        // At 12 kHz the 8 kHz shelf lies above Nyquist and is omitted.
        let cases: [(Double, Double, Double)] = [
            (48_000, 40, -9.875), (48_000, 100, -7.242), (48_000, 350, -6.686),
            (48_000, 1_000, -1.677), (48_000, 1_700, -0.818), (48_000, 2_500, 0.292),
            (44_100, 8_000, -4.630), (44_100, 15_000, -5.926), (12_000, 4_000, -3.014)
        ]
        for (i, test) in cases.enumerated() {
            let (rate, hz, expected) = test
            let filter = PlaybackEqualizerFilter(sampleRate: rate, controls: eq.controls)
            let output = process(filter, tone(hz, rate: rate), onRight: i % 2 == 1)
            let measured = gain(output.suffix(output.count / 2))
            precondition(abs(measured - expected) < 0.08, "\(hz) Hz at \(rate): expected \(expected), got \(measured) dB")
        }
        eq.apply(.flat)
        eq.setGain(12, at: 4)
        let narrow = PlaybackEqualizerFilter(sampleRate: 12_000, controls: eq.controls)
        let input = tone(1_000, rate: 12_000)
        precondition(process(narrow, input) == input, "Unavailable shelf changed narrowband playback")
    }

    static func checkTransitions() {
        let eq = PlaybackEqualizer()
        let input = tone(1_000, rate: 48_000)
        let filter = PlaybackEqualizerFilter(sampleRate: 48_000, controls: eq.controls)
        precondition(process(filter, input) == input, "Default bypass changed the samples")
        eq.setGain(12, at: 4) // At 1 kHz the high shelf contributes almost only its automatic trim.
        let enabled = process(filter, input)
        precondition(gain(enabled.prefix(48)) > -2 && gain(enabled[672..<768]) < -2, "Expected a gradual transition")
        precondition(abs(gain(enabled.suffix(2_400)) + 12) < 0.1)
        eq.setEnabled(false)
        let bypass = process(filter, input)
        precondition(gain(bypass.prefix(48)) < -8 && abs(gain(bypass.suffix(2_400))) < 0.1)
    }

    // Pull the actual source node offline, without opening a speaker or a radio.
    static func checkPlayback() throws {
        let eq = PlaybackEqualizer()
        eq.setGain(-12, at: 2)
        precondition(eq.settings.trim(sampleRate: 48_000) == 0)
        let engine = AVAudioEngine()
        let player = RadioAudio(replaySeconds: 1, prebufferSeconds: 0, equalizer: eq.controls, engine: engine)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 480)
        try player.start()
        defer { player.stop() }
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
        func render() throws -> [Float] {
            var samples: [Float] = []
            for _ in 0..<20 {
                let status = try engine.renderOffline(480, to: buffer)
                precondition(status == .success)
                let channels = buffer.floatChannelData!
                samples += UnsafeBufferPointer(start: channels[0], count: 480)
                precondition(UnsafeBufferPointer(start: channels[1], count: 480).allSatisfy { $0 == 0 })
            }
            return samples
        }

        let input = tone(1_000, rate: 48_000).flatMap { [$0, Float.zero] }
        player.write(input, volume: 1)
        let live = try render()
        precondition(abs(gain(live.suffix(4_800)) + 12) < 0.08)
        player.startReplay()
        let repeated = try render()
        precondition(repeated == live, "Playback history or filter state changed the replay")
        eq.setEnabled(false)
        player.startReplay()
        let replay = try render()
        precondition(abs(gain(replay.suffix(2_400))) < 0.08, "Replay baked in the earlier EQ")
        eq.setEnabled(true)
        player.write(input, volume: 1)
        _ = try render()
        player.flush()
        let silence = try render()
        precondition(silence.allSatisfy { $0 == 0 }, "Filter history crossed a retune")
    }
}
