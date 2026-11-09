import Foundation

// Acquisition owns the driver, while ReceiverRadio owns demodulation and presentation state.
protocol IQReceiverBackend: Sendable {
    func discover() throws -> [RadioDevice]
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection
}

protocol IQReceiverConnection: Sendable {
    func configure(frequency: UInt32, sampleRate: UInt32) throws
    // The driver keeps ownership of the buffer. Return false to finish the stream.
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws
    func cancel()
    func close()
}
