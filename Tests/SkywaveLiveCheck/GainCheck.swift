import Foundation

extension PublisherCheck {
    static func checkMeter() throws {
        let gain = LivePublisherGain()
        precondition(gain.decibels == -6 && LivePublisherGain(.nan) == gain)
        precondition(LivePublisherGain(9).decibels == 0 && LivePublisherGain(-50).decibels == -24)
        var peak: Float = 0
        for sample in [Float.nan, .infinity, -.infinity] {
            precondition(gain.apply(sample, peak: &peak) == 0 && peak == 0)
        }
        precondition(abs(gain.apply(-1.5, peak: &peak) + 0.751781) < 0.00001 && peak < 1)
        precondition(gain.apply(3, peak: &peak) == 1 && peak > 1.5)
        precondition(gain.apply(-4, peak: &peak) == -1 && peak > 2)

        // A partial packet must neither light the meter early nor lose a
        // short overload when the next poll arrives at a different gain.
        guard let stereo = LiveStereoEncoder(rate: 48_000) else { throw CheckError.encoder }
        let first = LiveDialBuffer.Chunk(samples: [-1.25, 1], timestampMs: 1000, discardedFrames: 0)
        precondition(stereo.blocks(first, gain: .init(0))?.isEmpty == true && stereo.peaks == .zero)
        let rest = LiveDialBuffer.Chunk(samples: [Float](repeating: 1, count: 1918), timestampMs: 1000, discardedFrames: 0)
        precondition(stereo.blocks(rest)?.count == 1 && stereo.peaks == SIMD2(1.25, 1))
        let now = ContinuousClock.now
        var meter = LivePublisherMeter(left: stereo.peaks.x, right: stereo.peaks.y, at: now)
        precondition(abs(meter.left.dbFS - 1.9382) < 0.0001 && meter.left.clipped)
        precondition(meter.right!.dbFS == 0 && meter.right!.fullScale && !meter.right!.clipped)
        precondition(!meter.stale(at: now + .milliseconds(599)) && meter.stale(at: now + .milliseconds(600)))
        for tick in 1...15 {
            meter = LivePublisherMeter(left: 0.5, right: tick == 5 ? 0.75 : 0,
                                       previous: meter, at: now + .milliseconds(200 * tick))
            precondition(abs(meter.left.dbFS + 6.0206) < 0.0001 && !meter.right!.clipped)
            precondition((meter.left.heldDBFS > 0) == (tick < 10))
            precondition((meter.right!.heldDBFS == 0) == (tick < 10))
            precondition(meter.left.clipped == (tick < 15) && meter.right!.fullScale == (tick < 15))
        }
        precondition(meter.right!.dbFS == -.infinity && meter.right!.heldDBFS == -.infinity)
        let mono = LivePublisherMeter(left: 0, previous: meter, at: now + .seconds(3))
        precondition(mono.right == nil && mono.left.heldDBFS == -.infinity && !mono.left.fullScale)
        let voice = LiveVoiceEncoder()
        let input = sample(1, .rtl, buffer: LiveDialBuffer(generation: 1, rate: 48_000))
        let opposite: [Float] = (0..<19_200).map { $0.isMultiple(of: 2) ? 1.25 : -1.25 }
        let encoded = voice.encode(opposite, for: input, gain: .init(0))
        precondition(!encoded.isEmpty && encoded.allSatisfy { $0 == 255 } && voice.peak == 0)
        print("PASS post-gain peaks, partial packets, silence, exact full scale vs overload, hold, warning expiry and mono cancellation")
    }

    static func checkEncodedGain() throws {
        for rate in [48_000, 44_100] {
            let dial = LiveDialBuffer(generation: 1, rate: rate)
            let input = sample(1, .rtl, rate: rate, buffer: dial)
            guard let stereo = LiveStereoEncoder(rate: rate),
                  let referenceStereo = LiveStereoEncoder(rate: rate) else { throw CheckError.encoder }
            let voice = LiveVoiceEncoder(), referenceVoice = LiveVoiceEncoder()

            // The shared pulse overloads even the mono mix at unity. Separate
            // unequal pulses expose gain applied to just one stereo channel.
            var source = [Float](repeating: 0, count: 2 * rate / 5)
            for i in stride(from: 0, to: rate / 5 - 96, by: 512) {
                for j in i..<(i + 16) {
                    source[2 * j] = 1.5
                    source[2 * j + 1] = 1.5
                    source[2 * (j + 40)] = -1.5
                    source[2 * (j + 80) + 1] = -0.25
                }
            }
            let original = source.map { $0 }
            let unity = LivePublisherGain(0)
            // Keep both codec histories continuous through live adjustments.
            // Compare real packets with independently scaled PCM at unity.
            for (index, db) in [-6.0, 0, -24].enumerated() {
                let gain = index == 0 ? LivePublisherGain() : LivePublisherGain(db)
                let factor = Float(pow(10.0, db / 20))
                let scaled = original.map { $0 * factor }
                let timestamp = Int64(1_700_000_000_000 + index * 200)
                let raw = LiveDialBuffer.Chunk(samples: source, timestampMs: timestamp, discardedFrames: 0)
                let reference = LiveDialBuffer.Chunk(samples: scaled, timestampMs: timestamp, discardedFrames: 0)
                guard let actual = stereo.blocks(raw, gain: gain),
                      let expected = referenceStereo.blocks(reference, gain: unity) else { throw CheckError.encoder }
                precondition(actual.count == 1 && actual.map(\.data) == expected.map(\.data), "Opus gain at \(db) dB")
                precondition(stereo.peaks == SIMD2(repeating: 1.5 * factor))
                let mono = voice.encode(source, for: input, gain: gain)
                precondition(voice.peak == 1.5 * factor)
                precondition(mono.contains { $0 != 255 } && mono == referenceVoice.encode(scaled, for: input, gain: unity),
                             "Mono gain at \(db) dB")
                precondition(source == original, "Publisher modified shared receiver PCM")
            }
        }
        print("PASS continuous Opus and μ-law gain changes, pre-clamp attenuation, independent channels and unchanged source PCM")
    }
}
