import Foundation

// Scan times in milliseconds, from the mode tables in
// https://www.classicsstv.com/downloads/daytonpaper.pdf
struct SSTVMode: Sendable, Hashable {
    enum Encoding { case robot36, robot72, martin, scottie, pd }
    let name: String
    let vis: Int
    let encoding: Encoding
    let width: Int
    let height: Int
    let scan: Double

    static let supported = [
        SSTVMode(name: "Robot 36", vis: 8, encoding: .robot36, width: 320, height: 240, scan: 88),
        SSTVMode(name: "Robot 72", vis: 12, encoding: .robot72, width: 320, height: 240, scan: 138),
        SSTVMode(name: "Martin M1", vis: 44, encoding: .martin, width: 320, height: 256, scan: 146.432),
        SSTVMode(name: "Martin M2", vis: 40, encoding: .martin, width: 320, height: 256, scan: 73.216),
        SSTVMode(name: "Scottie S1", vis: 60, encoding: .scottie, width: 320, height: 256, scan: 138.240),
        SSTVMode(name: "Scottie S2", vis: 56, encoding: .scottie, width: 320, height: 256, scan: 88.064),
        SSTVMode(name: "Scottie DX", vis: 76, encoding: .scottie, width: 320, height: 256, scan: 345.6),
        SSTVMode(name: "PD50", vis: 93, encoding: .pd, width: 320, height: 256, scan: 91.52),
        SSTVMode(name: "PD90", vis: 99, encoding: .pd, width: 320, height: 256, scan: 170.24),
        SSTVMode(name: "PD120", vis: 95, encoding: .pd, width: 640, height: 496, scan: 121.6),
        SSTVMode(name: "PD160", vis: 98, encoding: .pd, width: 512, height: 400, scan: 195.584),
        SSTVMode(name: "PD180", vis: 96, encoding: .pd, width: 640, height: 496, scan: 183.04),
        SSTVMode(name: "PD240", vis: 97, encoding: .pd, width: 640, height: 496, scan: 244.48),
        SSTVMode(name: "PD290", vis: 94, encoding: .pd, width: 800, height: 616, scan: 228.8)
    ]

    // Robot 36 and PD share chroma across pairs of rows.
    var period: Double {
        switch encoding {
        case .robot36, .robot72: 300
        case .martin: 4.862 + 4 * 0.572 + 3 * scan
        case .scottie: 9 + 3 * 1.5 + 3 * scan
        case .pd: 22.08 + 4 * scan
        }
    }

    // Scottie's regular sync is between blue and red.
    var syncEnd: Double {
        switch encoding {
        case .robot36, .robot72: 9
        case .martin: 4.862
        case .scottie: 3 + 2 * scan + 9
        case .pd: 20
        }
    }

    // Robot 36 transmits a sync per line, but draws two lines per color pair.
    var syncPeriod: Double { encoding == .robot36 ? period / 2 : period }
    var syncWidth: Double { encoding == .scottie ? 9 : syncEnd }
    var rowsPerScan: Int { encoding == .robot36 || encoding == .pd ? 2 : 1 }
}

struct SSTVFrame: Sendable {
    let mode: SSTVMode
    private(set) var rows = 0
    private(set) var rgba: [UInt8]
    var partial = false
    var complete: Bool { rows == mode.height && !partial }

    // Keep the vertical positions of subsequent lines across a timed fade.
    // Unreceived pixels stay transparent.
    mutating func skip(scans: Int) {
        rows = min(mode.height, rows + scans * mode.rowsPerScan)
    }

    init(mode: SSTVMode) {
        self.mode = mode
        rgba = Array(repeating: 0, count: mode.width * mode.height * 4)
    }

    mutating func draw(channel: (Double, Double) -> [Double]) {
        let scan = mode.scan
        switch mode.encoding {
        case .martin, .scottie:
            let martin = mode.encoding == .martin
            let first = martin ? 5.434 : 1.5
            let second = first + scan + (martin ? 0.572 : 1.5)
            let third = second + scan + (martin ? 0.572 : 10.5)
            write(channel(third, scan), channel(first, scan), channel(second, scan), rgb: true)
        case .robot36:
            let cr = channel(106, 44), cb = channel(256, 44)
            write(channel(12, scan), cr, cb)
            write(channel(162, scan), cr, cb)
        case .robot72:
            write(channel(12, scan), channel(156, 69), channel(231, 69))
        case .pd:
            let cr = channel(22.08 + scan, scan), cb = channel(22.08 + 2 * scan, scan)
            write(channel(22.08, scan), cr, cb)
            write(channel(22.08 + 3 * scan, scan), cr, cb)
        }
    }

    private mutating func write(_ a: [Double], _ b: [Double], _ c: [Double], rgb: Bool = false) {
        for x in 0..<mode.width {
            let i = (rows * mode.width + x) * 4
            // Robot and PD use studio-range BT.601 Y, Cr, Cb.
            let y = 1.164 * (a[x] - 16), cr = b[x] - 128, cb = c[x] - 128
            rgba[i] = UInt8(clamping: Int((rgb ? a[x] : y + 1.596 * cr).rounded()))
            rgba[i + 1] = UInt8(clamping: Int((rgb ? b[x] : y - 0.813 * cr - 0.392 * cb).rounded()))
            rgba[i + 2] = UInt8(clamping: Int((rgb ? c[x] : y + 2.017 * cb).rounded()))
            rgba[i + 3] = 255
        }
        rows += 1
    }
}

/// One transmission per instance. Retain only the current picture and enough
/// audio for the next header or scan. All input is mono, on the decode worker.
final class SSTVDecoder {
    private(set) var frame: SSTVFrame?
    private(set) var problem: String?
    private(set) var recovering = false
    private var ended = false
    var finished: Bool { ended || frame.map { $0.rows >= $0.mode.height } == true }
    private let manualMode: SSTVMode?
    private var demodulator: SSTVDemodulator?
    private var tones: [Double] = [] // eight frequency estimates per millisecond
    private var offset = 0.0
    private var start = 0.0
    private var headerCursor = 0
    private var pulseCursor = 0
    private var discarded = 0

    init(manualMode: SSTVMode? = nil) {
        self.manualMode = manualMode
    }

    // A packet gap invalidates the sample clock but not the picture or its
    // mode. Never interpolate across the gap or reuse phase from before it.
    func discontinuity() {
        demodulator = nil
        tones.removeAll(keepingCapacity: true)
        start = 0
        beginSearch()
    }

    private func beginSearch() {
        // The first scan can itself be lost. Do not rediscover the header
        // that began this picture and mistake it for the next transmission.
        headerCursor = max(0, Int(start))
        pulseCursor = max(0, Int(start) - 24)
        discarded = 0
        recovering = frame != nil
        frame?.partial = true
    }

    func feed(_ samples: [Float], sampleRate: Double) {
        guard problem == nil, !finished else { return }
        if demodulator == nil, (8_000...192_000).contains(sampleRate) {
            demodulator = SSTVDemodulator(rate: sampleRate)
        }
        guard let demodulator, demodulator.rate == sampleRate else {
            problem = "The audio format changed or is unsupported."
            return
        }
        demodulator.append(samples, to: &tones)
        while !finished {
            if frame == nil || recovering { findHeader() }
            guard problem == nil, !ended else { return }
            if (frame == nil || recovering) && !findScans() {
                trimSearch()
                return
            }
            // Keep 3 ms of look-ahead and 5 ms of history for the sync search.
            guard !finished, let mode = frame?.mode,
                  Double(tones.count) >= start + mode.period * 8 + 24 else { return }
            let predicted = Int((start + mode.syncEnd * 8).rounded())
            if let edge = syncEdge(near: predicted) {
                start = Double(edge) - mode.syncEnd * 8
            } else {
                beginSearch()
                continue
            }
            frame?.draw { position, duration in
                let first = start + position * 8
                let step = duration * 8 / Double(mode.width)
                return (0..<mode.width).map { x in
                    let left = Int((first + Double(x) * step).rounded())
                    let right = Int((first + Double(x + 1) * step).rounded())
                    let hz = mean(left, max(right, left + 1)) - offset
                    return min(255, max(0, (hz - 1500) * 255 / 800))
                }
            }
            start += mode.period * 8
            let consumed = Int(start) - 40
            tones.removeFirst(consumed)
            start -= Double(consumed)
        }
    }

    private func mean(_ from: Int, _ to: Int) -> Double {
        let lower = max(0, from), upper = min(tones.count, to)
        guard lower < upper else { return 0 }
        return tones[lower..<upper].reduce(0, +) / Double(upper - lower)
    }

    private func findHeader() {
        // Look for the falling edge of the second 1900 Hz leader. Measure
        // tuning error there, then read the middle of each 30 ms VIS bit.
        let leader = 200 * 8, bit = 30 * 8
        let limit = tones.count - 10 * bit - 25 * 8
        let first = max(leader, headerCursor)
        guard limit >= first else { return }
        headerCursor = limit + 1
        for i in first...limit where tones[i - 1] > 1550 && tones[i] <= 1550 {
            let shift = mean(i - leader, i - 16) - 1900
            func symbol(_ index: Int) -> Double {
                let p = i + index * bit
                return mean(p + 48, p + bit - 48) - shift
            }
            guard abs(shift) < 110, abs(symbol(0) - 1200) < 55,
                  abs(symbol(9) - 1200) < 55 else { continue }
            var code = 0
            for n in 0..<8 {
                let hz = symbol(n + 1)
                if abs(hz - 1100) < 65 { code |= 1 << n }
                else if abs(hz - 1300) >= 65 { code = -1; break }
            }
            guard code >= 0, code.nonzeroBitCount.isMultiple(of: 2) else { continue }
            let vis = code & 127
            // A new header is a picture boundary. Never append a second
            // transmission to a partial picture, even if the modes match.
            if recovering { ended = true; return }
            if let manualMode, manualMode.vis != vis { continue }
            guard let mode = SSTVMode.supported.first(where: { $0.vis == vis }) else {
                problem = "Unsupported SSTV mode (VIS \(vis))."
                return
            }
            offset = shift
            // Some encoders count the final 1200 Hz VIS stop bit as the
            // first horizontal sync. Others append the full sync pulse.
            let stop = i + 10 * bit
            let firstSync = mode.syncWidth
            let edge = syncEdge(near: stop + Int((firstSync * 8).rounded())) ?? syncEdge(near: stop)
            let porch = edge.map(Double.init) ?? Double(stop) + firstSync * 8
            start = mode.encoding == .scottie ? porch : porch - firstSync * 8
            frame = SSTVFrame(mode: mode)
            return
        }
    }

    // Keep enough history for three Scottie DX pulses and the green/blue
    // channels before the first one. Each candidate edge is examined once.
    private func trimSearch() {
        if recovering, discarded + tones.count >= 12 * 8000 {
            ended = true
            return
        }
        let extra = tones.count - 3 * 8000
        guard extra > 0 else { return }
        tones.removeFirst(extra)
        headerCursor -= extra
        pulseCursor -= extra
        if recovering { discarded += extra }
    }

    // Without VIS, require a train of three pulses with the right width and
    // cadence. Two suffice if the operator or an earlier lock gives the mode.
    private func findScans() -> Bool {
        let first = max(30, pulseCursor)
        let limit = tones.count - 24
        guard limit >= first else { return false }
        pulseCursor = limit + 1
        let known = frame?.mode ?? manualMode
        let candidates = known.map { [$0] } ?? SSTVMode.supported
        for i in first...limit where tones[i - 1] < 1350 && tones[i] >= 1350 {
            let shift = mean(i - 27, i - 7) - 1200
            guard abs(shift) < 110, abs(mean(i - 29, i - 18) - 1200 - shift) < 55,
                  mean(i + 2, i + 9) > 1400 + shift else { continue }
            offset = shift
            guard let last = syncEdge(near: i) else { continue }
            for mode in candidates {
                let period = mode.syncPeriod * 8
                guard matchesWidth(last, mode),
                      let previous = syncEdge(near: last - Int(period.rounded())),
                      matchesWidth(previous, mode) else { continue }
                var edge = previous
                if known == nil {
                    guard let earlier = syncEdge(near: last - Int((2 * period).rounded())),
                          matchesWidth(earlier, mode) else { continue }
                    edge = earlier
                }
                // Reject silence or isolated pulses with no intervening video.
                let middle = previous + Int(period / 2)
                guard (1400...2400).contains(mean(middle - 16, middle + 16) - offset) else { continue }
                if mode.encoding == .robot36 {
                    // 1500 Hz marks Cr, 2300 Hz marks Cb, 100 ms into a line.
                    // If the first line is Cb, align the pair to the next Cr.
                    let separator = mean(edge + 92 * 8, edge + 94 * 8) - offset
                    if abs(separator - 2300) < 150 {
                        edge = known == nil ? previous : last
                    } else if abs(separator - 1500) >= 150 { continue }
                } else if mode.encoding == .robot72 {
                    // A pair of Robot 36 lines also lasts 300 ms. Robot 72
                    // has a separator where Robot 36 has its second sync.
                    guard abs(mean(previous + 142 * 8, previous + 144 * 8) - offset - 1500) < 150 else { continue }
                } else if mode.encoding == .scottie {
                    // Scottie DX is within 0.3 ms of seven Robot 36 lines.
                    // Require the interval between pulses to be free of that cadence.
                    if period > 8000, syncEdge(near: previous + 150 * 8) != nil,
                       syncEdge(near: previous + 300 * 8) != nil { continue }
                    // Scottie sync follows green and blue. Skip a clipped row.
                    if Double(edge) < mode.syncEnd * 8 { edge = known == nil ? previous : last }
                }
                let position = Double(edge) - mode.syncEnd * 8
                if recovering {
                    let elapsed = Double(discarded) + position - start
                    frame?.skip(scans: max(0, Int((elapsed / (mode.period * 8)).rounded())))
                } else {
                    frame = SSTVFrame(mode: mode)
                    frame?.partial = true
                }
                start = position
                recovering = false
                return true
            }
        }
        return false
    }

    private func matchesWidth(_ edge: Int, _ mode: SSTVMode) -> Bool {
        let left = edge - Int((mode.syncWidth * 8).rounded())
        guard left >= -12, abs(mean(left + 6, edge - 6) - (1200 + offset)) < 65 else { return false }
        return left < 16 || abs(mean(left - 16, left - 5) - 1200 - offset) > 150
    }

    // Re-anchor each scan to the 1200 Hz → porch transition to avoid
    // accumulating transmitter/receiver clock error down the picture.
    private func syncEdge(near predicted: Int) -> Int? {
        let lower = max(30, predicted - 24), upper = min(tones.count - 9, predicted + 24)
        guard lower <= upper else { return nil }
        for i in lower...upper {
            guard tones[i - 1] < 1350 + offset, tones[i] >= 1350 + offset,
                  abs(mean(i - 30, i - 4) - offset - 1200) < 85,
                  mean(i + 2, i + 9) > 1400 + offset else { continue }
            return i
        }
        return nil
    }
}

/// Estimate instantaneous frequency from the phase difference of successive
/// Hann-windowed complex samples. Keep fractional hop timing across buffers,
/// including at 44.1 kHz where successive hops have different sample counts.
private final class SSTVDemodulator {
    let rate: Double
    private let kernel: [SIMD2<Float>]
    private var audio: [Float] = []
    private var position = 0.0
    private var previous = SIMD2<Float>.zero
    private var lastIndex = 0

    init(rate: Double) {
        self.rate = rate
        let length = Int(rate * 0.00175)
        kernel = (0...length).map { i in
            let angle = -2 * Double.pi * 1700 * Double(i) / rate
            let weight = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(length))
            return SIMD2(Float(cos(angle) * weight), Float(sin(angle) * weight))
        }
    }

    func append(_ samples: [Float], to tones: inout [Double]) {
        audio.append(contentsOf: samples)
        while Int(position) + kernel.count <= audio.count {
            let index = Int(position)
            var value = SIMD2<Float>.zero
            for k in kernel.indices { value += kernel[k] * audio[index + k] }
            let cross = previous.x * value.y - previous.y * value.x
            let dot = previous.x * value.x + previous.y * value.y
            let angle = atan2(Double(cross), Double(dot))
            let hz = angle * rate / (2 * .pi * Double(max(1, index - lastIndex)))
            tones.append(hz.isFinite && hz > 0 && hz < 3500 ? hz : 0)
            previous = value
            lastIndex = index
            position += rate / 8000
        }
        let consumed = Int(position)
        audio.removeFirst(consumed)
        position -= Double(consumed)
        lastIndex -= consumed
    }
}
