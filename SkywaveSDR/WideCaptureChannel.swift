import Accelerate
import Foundation

/// One conversion history per tuning. The display samples the original RF
/// buffer inside the driver callback. Existing decoders and observers still
/// see unsigned 8-bit I/Q at the exact clock required by their mode.
final class WideCaptureChannel {
    let rate: UInt32
    let sampleFormat: IQSampleFormat
    private let converter: OpaquePointer
    private let fft: FFTSetup
    private let logSize: vDSP_Length
    private let group: Int
    private let window: [Float]
    private var real: [Float]
    private var imaginary: [Float]
    private var powers: [Float]

    init(connection: any IQReceiverConnection, frequency: UInt32, mode: ReceiverMode) throws {
        sampleFormat = try connection.configureWideCapture(frequency: frequency)
        let signed = sampleFormat == .signed16
        rate = signed ? RadioSnapshot.rspWideCaptureRate : RadioSnapshot.rtlWideCaptureRate
        let broadcast = mode == .broadcastFM || mode == .hdRadio
        logSize = broadcast ? 12 : (signed ? 14 : 13)
        group = broadcast ? 4 : 1
        guard let setup = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2)) else {
            throw RadioError.message("Couldn’t prepare the wide spectrum.")
        }
        guard let handle = sky_wide_capture_create(rate, mode.radioRate) else {
            vDSP_destroy_fftsetup(setup)
            throw RadioError.message("Couldn’t prepare the wide channel filter.")
        }
        converter = handle
        fft = setup
        // Match ReceiverRadio.spectrum's Hann window and relative dBFS.
        // Fold both ADC scaling and the 1/N FFT factor into the cached window.
        let n = 1 << logSize
        let scale = 1 / (Float(n) * (signed ? 32_768 : 128))
        window = (0..<n).map { i in
            Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1))) * scale
        }
        real = [Float](repeating: 0, count: n)
        imaginary = [Float](repeating: 0, count: n)
        powers = [Float](repeating: 0, count: n)
    }

    deinit {
        vDSP_destroy_fftsetup(fft)
        sky_wide_capture_destroy(converter)
    }

    func decodeInput(_ raw: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        let stride = sampleFormat == .signed16 ? 4 : 2
        guard !raw.isEmpty, raw.count.isMultiple(of: stride) else { return [] }
        let count = raw.count / stride
        let capacity = sampleFormat == .signed16 ? count / 4 + 1 : count
        return [UInt8](unsafeUninitializedCapacity: capacity * 2) { buffer, written in
            if sampleFormat == .signed16 {
                written = raw.withMemoryRebound(to: Int16.self) {
                    2 * sky_wide_capture_process(converter, $0.baseAddress, count, buffer.baseAddress, capacity)
                }
            } else {
                written = 2 * sky_wide_capture_process_u8(converter, raw.baseAddress, count, buffer.baseAddress, capacity)
            }
        }
    }

    func spectrum(_ raw: UnsafeBufferPointer<UInt8>) -> [Float] {
        let n = window.count
        let stride = sampleFormat == .signed16 ? 4 : 2
        guard raw.count >= n * stride, raw.count.isMultiple(of: stride) else { return [] }
        switch sampleFormat {
        case .signed16:
            let bytes = UnsafeRawBufferPointer(raw)
            for i in 0..<n {
                real[i] = Float(bytes.loadUnaligned(fromByteOffset: i * 4, as: Int16.self)) * window[i]
                imaginary[i] = Float(bytes.loadUnaligned(fromByteOffset: i * 4 + 2, as: Int16.self)) * window[i]
            }
        case .unsigned8:
            for i in 0..<n {
                real[i] = (Float(raw[2 * i]) - 127.5) * window[i]
                imaginary[i] = (Float(raw[2 * i + 1]) - 127.5) * window[i]
            }
        }
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zip(fft, &split, 1, logSize, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &powers, 1, vDSP_Length(n))
            }
        }
        // Shift DC to the middle. Wide broadcast channels use four-bin
        // peaks. For narrow signals keep every bin, including when zoomed.
        return (0..<(n / group)).map { bin in
            let i = (bin * group + n / 2) % n
            var peak = powers[i]
            for j in 1..<group { peak = max(peak, powers[i + j]) }
            return 10 * log10f(max(1e-12, peak))
        }
    }
}
