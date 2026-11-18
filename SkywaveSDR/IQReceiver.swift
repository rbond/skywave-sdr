import Foundation

// Acquisition owns the driver, while ReceiverRadio owns demodulation and presentation state.
protocol IQReceiverBackend: Sendable {
    func discover() throws -> [RadioDevice]
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection
    func rtlDeviceIndex(for id: UInt32) throws -> UInt32
}

extension IQReceiverBackend {
    func rtlDeviceIndex(for id: UInt32) throws -> UInt32 {
        throw RadioError.message("This receiver does not provide an RTL-SDR device index.")
    }
}

enum IQSampleFormat {
    case unsigned8, signed16
}

protocol IQReceiverConnection: Sendable {
    func configure(frequency: UInt32, sampleRate: UInt32) throws
    func configureAircraft(frequency: UInt32, sampleRate: UInt32) throws -> IQSampleFormat
    func applyDeskGain(_ settings: ReceiverGainSettings) throws
    var gainUpdatesDuringRead: Bool { get }
    var rtlTunerGains: [Int] { get }
    var hardwareOverload: Bool? { get }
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
    func applyDeskGain(_ settings: ReceiverGainSettings) throws {}
    var gainUpdatesDuringRead: Bool { true }
    var rtlTunerGains: [Int] { [] }
    var hardwareOverload: Bool? { nil }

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
    var error: String? { lock.withLock { failure } }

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
            var announcedSamples = false
            try connection.read { buffer, count in
                do {
                    let samples = transform?(buffer, count) ?? Data(bytesNoCopy: buffer, count: count, deallocator: .none)
                    try writer.write(contentsOf: samples)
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
