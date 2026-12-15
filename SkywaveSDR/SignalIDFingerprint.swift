import Accelerate
import AVFoundation
import ImageIO

// Cosine similarity is invariant to overall gain. Missing evidence has no score.
private func cosine(_ a: [Float], _ b: [Float]) -> Double {
    guard !a.isEmpty, a.count == b.count else { return 0 }
    let denominator = sqrt(vDSP.dot(a, a) * vDSP.dot(b, b))
    guard denominator > 0 else { return 0 }
    return min(1, max(0, Double(vDSP.dot(a, b) / denominator)))
}

struct SignalAudioPrint: Codable, Sendable {
    private let spectrum: [Float]
    private let peaks: [UInt8]

    // Fixed 100 ms windows and 20 Hz bands allow comparisons across sample rates.
    // Keep the shape of the spectrum plus the sequence of dominant tones.
    private static func build(rate: Int, frames: Int, read: (inout [Float]) throws -> Bool) rethrows -> Self? {
        guard (8000...192000).contains(rate) else { return nil }
        let count = rate / 10
        let logSize = vDSP_Length(ceil(log2(Double(count))))
        let size = 1 << logSize
        guard let setup = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: count, isHalfWindow: false)
        let zero = [Float](repeating: 0, count: size)
        var real = zero, imag = zero, powers = zero
        var input = [Float](repeating: 0, count: count)
        var spectrum = [Float](repeating: 0, count: 200)
        var peaks = [UInt8]()
        let bins = (1..<size / 2).prefix { $0 * rate < 3990 * size }
        let bands = bins.map { Int((Double($0 * rate) / Double(size * 20)).rounded()) }
        for _ in 0..<min(450, frames / count) {
            guard !Task.isCancelled, try read(&input) else { break }
            real = zero
            imag = zero
            vDSP_vmul(input, 1, window, 1, &real, 1, vDSP_Length(count))
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    vDSP_fft_zip(setup, &split, 1, logSize, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &powers, 1, vDSP_Length(size))
                }
            }
            var energy = [Float](repeating: 0, count: spectrum.count)
            for (bin, band) in zip(bins, bands) where band >= 2 {
                energy[band] = max(energy[band], powers[bin])
            }
            let peak = energy.indices.max { energy[$0] < energy[$1] }!
            let highest = energy[peak]
            guard highest > Float(count * count) * 1e-9 else { peaks.append(255); continue }
            let floor = max(energy.sorted()[100] * 2, highest * 0.0001)
            guard highest > floor else { peaks.append(255); continue }
            peaks.append(UInt8(peak))
            for k in energy.indices where energy[k] > floor {
                spectrum[k] += sqrtf(sqrtf((energy[k] - floor) / highest))
            }
        }
        guard peaks.filter({ $0 != 255 }).count >= 4 else { return nil }
        return Self(spectrum: spectrum, peaks: peaks)
    }

    static func reference(_ url: URL) throws -> Self? {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = Int(format.sampleRate)
        let channels = Int(format.channelCount)
        guard (8000...192000).contains(rate), (1...8).contains(channels), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10))
        else { return nil }
        return try build(rate: rate, frames: Int(file.length)) { input in
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            guard buffer.frameLength == buffer.frameCapacity, let samples = buffer.floatChannelData else { return false }
            for i in input.indices {
                var sum: Float = 0
                for c in 0..<channels { sum += samples[c][i] }
                input[i] = sum.isFinite ? max(-1, min(1, sum / Float(channels))) : 0
            }
            return true
        }
    }

    // Only the app's own TransmissionArchive.wav previews take this path.
    static func preview(_ data: Data) -> Self? {
        guard data.count >= 44, data.starts(with: "RIFF".utf8), data[36..<40].elementsEqual("data".utf8) else { return nil }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Self? in
            let rate = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 24, as: UInt32.self)))
            var position = 44
            return build(rate: rate, frames: (data.count - 44) / 4) { input in
                for i in input.indices {
                    let l = bytes.loadUnaligned(fromByteOffset: position, as: Int16.self)
                    let r = bytes.loadUnaligned(fromByteOffset: position + 2, as: Int16.self)
                    input[i] = (Float(l) + Float(r)) / 65536
                    position += 4
                }
                return true
            }
        }
    }

    func similarity(_ other: Self) -> Double {
        let shape = cosine(spectrum, other.spectrum)
        guard shape > 0.45 else { return shape * 0.65 }
        let short = peaks.count <= other.peaks.count ? peaks : other.peaks
        let long = peaks.count <= other.peaks.count ? other.peaks : peaks
        guard short.count >= 4 else { return 0 }
        // Slide the shorter excerpt across the reference. Silence cannot match silence.
        var best = 0.0
        for offset in 0...(long.count - short.count) {
            var hits = 0, compared = 0
            for i in short.indices {
                let a = short[i], b = long[i + offset]
                if a == 255 && b == 255 { continue }
                compared += 1
                if abs(Int(a) - Int(b)) <= 1 { hits += 1 }
            }
            best = max(best, Double(hits) / Double(max(1, compared)))
        }
        return shape * 0.65 + best * 0.35
    }
}

struct SignalWaterfallPrint: Codable, Sendable {
    private let columns, texture, time: [Float]

    // Decode a bounded thumbnail. Absolute color and time direction differ between SDRs.
    static func reference(_ url: URL) -> Self? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 384, kCGImageSourceCreateThumbnailWithTransform: true]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width >= 8, image.height >= 6 else { return nil }
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        let rows = (0..<h).map { y in
            (0..<w).map { x -> Float in
                let p = (y * w + x) * 4
                return Float(Int(pixels[p]) * 3 + Int(pixels[p+1]) * 5 + Int(pixels[p+2]) * 2) / 10
            }
        }
        return Self(rows: rows)
    }

    init?(rows: [[Float]]) {
        guard rows.count >= 6, let w = rows.first?.count, w >= 8,
              rows.allSatisfy({ $0.count == w && $0.allSatisfy(\.isFinite) }) else { return nil }
        let sorted = rows.flatMap { $0 }.sorted()
        let background = sorted[sorted.count / 2]
        let contrast = max(sorted.last! - background, background - sorted.first!)
        guard contrast > 2 else { return nil }
        let sign: Float = sorted.last! - background >= background - sorted.first! ? 1 : -1
        let threshold = max(contrast * 0.16, (sorted[sorted.count * 3 / 4] - sorted[sorted.count / 4]) * 0.65)
        // Crop before pooling. A narrow trace can disappear into one column if a
        // 12 kHz audio spectrum is reduced to a thumbnail first.
        var energy = [Float](repeating: 0, count: w)
        for row in rows {
            for x in row.indices {
                let excess = max(0, (row[x] - background) * sign - threshold)
                energy[x] += excess * excess
            }
        }
        let total = energy.reduce(0, +)
        guard total > 0, total.isFinite else { return nil }
        var low = 0, high = w - 1
        var tail = total * 0.01
        while low < high, energy[low] < tail { tail -= energy[low]; low += 1 }
        tail = total * 0.01
        while high > low, energy[high] < tail { tail -= energy[high]; high -= 1 }
        let start = max(0, low - 2), end = min(w, high + 3)
        let width = end - start
        var grid = [Float](repeating: 0, count: 64 * 48)
        for (y, row) in rows.enumerated() {
            for (x, value) in row[start..<end].enumerated() {
                let strength = (value - background) * sign - threshold
                guard strength > 0 else { continue }
                let left = x * 64 / width, top = y * 48 / rows.count
                for j in top..<max(top + 1, (y + 1) * 48 / rows.count) {
                    for i in left..<max(left + 1, (x + 1) * 64 / width) {
                        grid[j*64+i] = max(grid[j*64+i], strength / contrast)
                    }
                }
            }
        }
        var horizontal = [Float](repeating: 0, count: 64)
        var vertical = [Float](repeating: 0, count: 48)
        for i in grid.indices {
            horizontal[i % 64] += grid[i]
            vertical[i / 64] += grid[i]
        }
        // A sweep visits most columns over time but occupies few cells in any row.
        guard let peak = horizontal.max(), peak > 0.6,
              grid.filter({ $0 > 0.05 }).count < grid.count * 9 / 10 else { return nil }
        // Remove empty margins, retaining relative widths and separations of traces.
        let lo = horizontal.firstIndex { $0 > peak * 0.16 }!
        let hi = horizontal.lastIndex { $0 > peak * 0.16 }!
        var profile = [Float](repeating: 0, count: 32)
        var blocks = [Float](repeating: 0, count: 16 * 12)
        for x in 0..<32 {
            let i = lo + Int((Double(hi - lo) * Double(x) / 31).rounded())
            profile[x] = horizontal[i]
            for y in 0..<48 { blocks[(y / 4) * 16 + x / 2] += grid[y * 64 + i] }
        }
        columns = profile
        texture = blocks
        time = vertical
    }

    func similarity(_ other: Self) -> Double {
        guard other.texture.count == 16 * 12 else { return 0 }
        var reverse = [Float]()
        for y in (0..<12).reversed() { reverse.append(contentsOf: other.texture[(16*y)..<(16*y+16)]) }
        let pattern = max(cosine(texture, other.texture), cosine(texture, reverse))
        let timing = max(cosine(time, other.time), cosine(time, other.time.reversed()))
        return 0.3 * cosine(columns, other.columns) + 0.55 * pattern + 0.15 * timing
    }
}
