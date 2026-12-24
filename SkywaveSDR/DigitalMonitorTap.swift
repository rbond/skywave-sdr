import Foundation

/// A read-only USB subchannel of the existing Band Discovery stream. A new
/// visit creates new demodulators and new UTC clocks, even on the same band.
struct DigitalMonitorChannel: Sendable, Hashable {
    let mode: FTDigitalMode
    let dial: UInt32
    let offset: Int

    static let modes: [FTDigitalMode] = [.ft8, .ft4, .wspr]

    static func dials(in ranges: [ActivityMonitorRange]) -> [String] {
        modes.compactMap { mode in
            let dials = mode.presets.filter { preset in
                ranges.contains { range in
                    range.mode.radioRate == TrainingAudio.inputRate && range.lower <= preset.frequency &&
                        preset.frequency < range.upper
                }
            }.map { SignalReference.hz(Double($0.frequency)) }
            return dials.isEmpty ? nil : mode.rawValue + " · " + dials.joined(separator: ", ")
        }
    }

    static func channels(lower: UInt32, upper: UInt32, center: UInt32) -> [Self] {
        guard lower < upper else { return [] }
        let step = Double(FMDemodulator.mixerStepHz)
        let edge = Int(TrainingAudio.inputRate) / 2
        return modes.compactMap { mode -> Self? in
            guard let preset = mode.presets.first(where: { (lower..<upper).contains($0.frequency) }) else { return nil }
            // FMDemodulator uses a 125 Hz mixer grid. Pass the *actual* USB
            // dial to wsprd so rounding cannot shift the measured RF frequency.
            let offset = Int(((Double(preset.frequency) - Double(center)) / step).rounded() * step)
            guard offset > -edge, offset + 3_200 < edge,
                  let dial = UInt32(exactly: Int(center) + offset), dial > 0 else { return nil }
            return Self(mode: mode, dial: dial, offset: offset)
        }
    }
}

final class DigitalMonitorTap: @unchecked Sendable {
    /// Only the worker queue touches its demodulators and audio clocks.
    private final class Stream {
        var decoder: FMDemodulator
        let capture: WSPRCapture
        let channel: DigitalMonitorChannel

        init(_ channel: DigitalMonitorChannel, submit: @escaping @Sendable (DigitalMonitorChannel, WSPRRecording) -> Void) {
            self.channel = channel
            let period = channel.mode.defaultPeriod
            decoder = FMDemodulator(mode: .amateurUSB, frequency: channel.dial, channelOffsetHz: channel.offset)
            capture = WSPRCapture(slotSeconds: period,
                captureSeconds: channel.mode == .wspr ? Double(WSPRRecording.captureSeconds) : period,
                clockTolerance: 0.25) { recording in submit(channel, recording) }
        }

        func reset() {
            capture.reset()
            decoder = FMDemodulator(mode: .amateurUSB, frequency: channel.dial, channelOffsetHz: channel.offset)
        }
    }

    private let streams: [Stream]
    private let queue = DispatchQueue(label: "Skywave.DigitalMonitor", qos: .utility)
    private let lock = NSLock()
    private var stopped = false
    private var generation = 0
    private var pending = 0
    private var workerGeneration = 0

    init(channels: [DigitalMonitorChannel], submit: @escaping @Sendable (DigitalMonitorChannel, WSPRRecording) -> Void) {
        streams = channels.map { Stream($0, submit: submit) }
    }

    func stop() { lock.withLock { stopped = true } }

    /// Never make the SDR wait on a decoder. A dropped block invalidates the
    /// incomplete recording even if the gap would be inside clock tolerance.
    func append(_ bytes: [UInt8], endingAt date: Date) {
        let token: Int? = lock.withLock {
            guard !stopped else { return nil }
            guard pending < 8, !bytes.isEmpty, bytes.count.isMultiple(of: 2) else {
                generation &+= 1
                return nil
            }
            pending += 1
            return generation
        }
        guard let token else { return }
        queue.async { [self] in
            defer { lock.withLock { pending -= 1 } }
            guard lock.withLock({ !stopped && token == generation }) else { return }
            for stream in streams {
                if token != workerGeneration { stream.reset() }
                let stereo = stream.decoder.process(bytes, count: bytes.count)
                stream.capture.append(stereo, endingAt: date)
            }
            workerGeneration = token
        }
    }
}
