import Foundation

// Acquisition owns the driver, while ReceiverRadio owns demodulation and presentation state.
protocol IQReceiverBackend: Sendable {
    func discover() throws -> [RadioDevice]
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection
    func open(device: UInt32, antenna: ReceiverAntenna, parentLease: UUID?) throws -> any IQReceiverConnection
    func rtlDeviceIndex(for id: UInt32) throws -> UInt32
}

extension IQReceiverBackend {
    func open(device: UInt32, antenna: ReceiverAntenna, parentLease: UUID?) throws -> any IQReceiverConnection {
        try open(device: device, antenna: antenna)
    }
    func rtlDeviceIndex(for id: UInt32) throws -> UInt32 {
        throw RadioError.message("This receiver does not provide an RTL-SDR device index.")
    }
}

enum IQSampleFormat {
    case unsigned8, signed16
}

enum IQSampleClipping {
    static func detected(in bytes: UnsafeRawBufferPointer, format: IQSampleFormat) -> Bool {
        let count = min(bytes.count / (format == .signed16 ? 2 : 1), 8192)
        guard count > 0 else { return false }
        var clipped = 0
        for index in 0..<count {
            switch format {
            case .unsigned8: if bytes[index] == 0 || bytes[index] == 255 { clipped += 1 }
            case .signed16:
                let sample = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                if sample == .min || sample == .max { clipped += 1 }
            }
        }
        return clipped * 100 >= count
    }
}

struct IQPipeTelemetry: Equatable, Sendable {
    let hardwareOverload: Bool?
    let iqClipping: Bool
    let gainError: String?
    var gain: ReceiverGainSettings? = nil
}

protocol IQReceiverConnection: Sendable {
    func configure(frequency: UInt32, sampleRate: UInt32) throws
    func configureWideCapture(frequency: UInt32) throws -> IQSampleFormat
    func configureAircraft(frequency: UInt32, sampleRate: UInt32) throws -> IQSampleFormat
    func applyDeskGain(_ settings: ReceiverGainSettings) throws
    func normalizedGain(_ settings: ReceiverGainSettings) -> ReceiverGainSettings
    var gainUpdatesDuringRead: Bool { get }
    var rtlTunerGains: [Int] { get }
    var hardwareOverload: Bool? { get }
    var tunerBandwidthSupported: Bool { get }
    func applyHardwareFilters(_ settings: ReceiverHardwareFilters) throws
    func configureBroadcastTV(frequency: UInt32, sampleRate: UInt32) throws
    func configureWeatherSensors(frequency: UInt32) throws
    func configureGPS(constellation: GNSSConstellation, biasT: Bool, gain: Int) throws
    func configureBalloon(frequency: UInt32) throws
    // The driver keeps ownership of the buffer. Return false to finish the stream.
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws
    func cancel()
    func close()
}

extension IQReceiverConnection {
    func configureWideCapture(frequency: UInt32) throws -> IQSampleFormat {
        throw RadioError.message("Wide Capture is unavailable on this receiver.")
    }

    func applyDeskGain(_ settings: ReceiverGainSettings) throws {}
    func normalizedGain(_ settings: ReceiverGainSettings) -> ReceiverGainSettings { settings }
    var gainUpdatesDuringRead: Bool { true }
    var rtlTunerGains: [Int] { [] }
    var hardwareOverload: Bool? { nil }
    var tunerBandwidthSupported: Bool { false }
    func applyHardwareFilters(_ settings: ReceiverHardwareFilters) throws {}

    func configureAircraft(frequency: UInt32, sampleRate: UInt32) throws -> IQSampleFormat {
        try configure(frequency: frequency, sampleRate: sampleRate)
        return .unsigned8
    }

    func configureBroadcastTV(frequency: UInt32, sampleRate: UInt32) throws {
        throw RadioError.message("This receiver does not support wideband TV capture.")
    }

    func configureWeatherSensors(frequency: UInt32) throws {
        throw RadioError.message("This receiver does not provide the Backyard Sensors sample format.")
    }

    func configureGPS(constellation: GNSSConstellation, biasT: Bool, gain: Int) throws {
        throw RadioError.message("This receiver does not provide the GNSS Lab sample format.")
    }

    func configureBalloon(frequency: UInt32) throws {
        throw RadioError.message("This receiver does not provide the weather balloon sample format.")
    }
}

final class IQPipeFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: (any IQReceiverConnection)?
    private var cancelled = false
    private var failure: String?
    private var requestedGain: ReceiverGainSettings?
    private var latestTelemetry: IQPipeTelemetry?
    private let sampleFormat: IQSampleFormat
    private let monitorSamples: Bool
    private let previewRate: UInt32?
    private var latestSignal: ReceiverSignalPreview?
    var signal: ReceiverSignalPreview? { lock.withLock { latestSignal } }
    var error: String? { lock.withLock { failure } }
    var telemetry: IQPipeTelemetry? { lock.withLock { latestTelemetry } }

    init(gain: ReceiverGainSettings? = nil, sampleFormat: IQSampleFormat = .unsigned8, monitorSamples: Bool = false, previewRate: UInt32? = nil) {
        requestedGain = gain; self.sampleFormat = sampleFormat; self.monitorSamples = monitorSamples
        self.previewRate = previewRate
    }

    func setGain(_ gain: ReceiverGainSettings) { lock.withLock { requestedGain = gain } }

    func stream(radio: ReceiverRadio, device: UInt32, antenna: ReceiverAntenna, to writer: FileHandle,
                transform: ((UnsafeMutablePointer<UInt8>, Int) -> Data)? = nil,
                onFirstSamples: (@Sendable () -> Void)? = nil,
                configure: (any IQReceiverConnection) throws -> Void) {
        defer { try? writer.close() }
        do {
            let connection = try radio.openIQ(device: device, antenna: antenna)
            defer {
                lock.withLock { self.connection = nil }
                connection.close()
            }
            try configure(connection)
            try lock.withLock {
                guard !cancelled else { throw CancellationError() }
                self.connection = connection
            }
            var appliedGain: ReceiverGainSettings?
            var gainError: String?
            var confirmedGain: ReceiverGainSettings?
            func applyGain() {
                guard let gain = lock.withLock({ requestedGain }), gain != appliedGain else { return }
                appliedGain = gain
                do {
                    let effective = connection.normalizedGain(gain)
                    try connection.applyDeskGain(effective); gainError = nil; confirmedGain = effective
                } catch { gainError = error.localizedDescription; confirmedGain = nil }
            }
            if !connection.gainUpdatesDuringRead { applyGain() }
            var nextTelemetry = ContinuousClock.now
            var announcedSamples = false
            var previewFrame = 0
            try connection.read { [self] buffer, count in
                do {
                    if connection.gainUpdatesDuringRead { applyGain() }
                    let updateTelemetry = (monitorSamples || previewRate != nil) && count > 0 && ContinuousClock.now >= nextTelemetry
                    // Inspect the native bytes before a transform can change their format in place.
                    let telemetry = updateTelemetry ? IQPipeTelemetry(hardwareOverload: connection.hardwareOverload,
                        iqClipping: IQSampleClipping.detected(in: UnsafeRawBufferPointer(start: buffer, count: count), format: sampleFormat),
                        gainError: gainError, gain: confirmedGain) : nil
                    var preview: ReceiverSignalPreview?
                    if updateTelemetry, let previewRate, count >= (sampleFormat == .signed16 ? 4096 : 2048) {
                        let bins = sampleFormat == .signed16
                            ? ReceiverRadio.spectrum(signed16: UnsafeRawBufferPointer(start: buffer, count: count), fftSize: 1024, binCount: 512)
                            : ReceiverRadio.spectrum(Array(UnsafeBufferPointer(start: buffer, count: 2048)), fftSize: 1024, binCount: 512)
                        previewFrame += 1
                        preview = ReceiverSignalPreview(bins: bins, frame: previewFrame, sampleRate: previewRate)
                    }
                    let samples = transform?(buffer, count) ?? Data(bytesNoCopy: buffer, count: count, deallocator: .none)
                    try writer.write(contentsOf: samples)
                    if let telemetry, !samples.isEmpty {
                        lock.withLock { latestTelemetry = telemetry; if let preview { latestSignal = preview } }
                        nextTelemetry = .now.advanced(by: .milliseconds(200))
                    }
                    if !samples.isEmpty, !announcedSamples {
                        announcedSamples = true
                        onFirstSamples?()
                    }
                    return true
                } catch {
                    return false
                }
            }
        } catch {
            lock.withLock {
                if !cancelled { failure = error.localizedDescription }
            }
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            connection?.cancel()
        }
    }
}
