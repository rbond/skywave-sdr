import Darwin
import Foundation

final class RTLReceiver: IQReceiverBackend, @unchecked Sendable {
    private var library: UnsafeMutableRawPointer?
    private let lock = NSLock()

    private func symbol<T>(_ name: String, _ type: T.Type) throws -> T {
        lock.lock(); defer { lock.unlock() }
        if library == nil,
           let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("librtlsdr.0.dylib") {
            library = dlopen(url.path, RTLD_NOW | RTLD_LOCAL)
        }
        guard let library else {
            throw RadioError.message("Skywave’s bundled USB driver couldn’t load. Check that you’re running the complete app on a supported Mac.")
        }
        guard let pointer = dlsym(library, name) else {
            throw RadioError.message("Skywave’s bundled USB driver is missing a required function.")
        }
        return unsafeBitCast(pointer, to: type)
    }

    func discover() throws -> [RadioDevice] {
        let count = try symbol("rtlsdr_get_device_count", (@convention(c) () -> UInt32).self)
        let name = try symbol("rtlsdr_get_device_name", (@convention(c) (UInt32) -> UnsafePointer<CChar>?).self)
        let strings = try? symbol("rtlsdr_get_device_usb_strings", (@convention(c) (UInt32, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<CChar>?) -> Int32).self)
        return (0..<count()).map { index in
            let fallback = name(index).map { String(cString: $0) } ?? "RTL-SDR"
            var product = [CChar](repeating: 0, count: 256)
            var serial = product
            let hasStrings = strings?(index, nil, &product, &serial) == 0
            let label = hasStrings && product[0] != 0 ? String(cString: product) : fallback
            let identity = hasStrings && serial[0] != 0 ? "rtl:\(label):\(String(cString: serial))" : nil
            return RadioDevice(id: index, name: label, identity: identity)
        }
    }

    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        let open = try symbol("rtlsdr_open", (@convention(c) (UnsafeMutablePointer<OpaquePointer?>, UInt32) -> Int32).self)
        let close = try symbol("rtlsdr_close", RTLConnection.DeviceOperation.self)
        let rate = try symbol("rtlsdr_set_sample_rate", RTLConnection.SetUnsigned.self)
        let tune = try symbol("rtlsdr_set_center_freq", RTLConnection.SetUnsigned.self)
        let gain = try symbol("rtlsdr_set_tuner_gain_mode", RTLConnection.SetGain.self)
        let reset = try symbol("rtlsdr_reset_buffer", RTLConnection.DeviceOperation.self)
        let read = try symbol("rtlsdr_read_async", RTLConnection.Read.self)
        let cancel = try symbol("rtlsdr_cancel_async", RTLConnection.DeviceOperation.self)
        var handle: OpaquePointer?
        guard open(&handle, device) == 0, let handle else {
            throw RadioError.message("Cannot open RTL-SDR. Quit other SDR apps, reconnect the USB receiver, then retry.")
        }
        return RTLConnection(handle: handle, close: close, rate: rate, tune: tune, gain: gain,
                             reset: reset, read: read, cancel: cancel)
    }

    deinit { if let library { dlclose(library) } }
}

private final class RTLConnection: IQReceiverConnection, @unchecked Sendable {
    typealias DeviceOperation = @convention(c) (OpaquePointer) -> Int32
    typealias SetUnsigned = @convention(c) (OpaquePointer, UInt32) -> Int32
    typealias SetGain = @convention(c) (OpaquePointer, Int32) -> Int32
    typealias Callback = @convention(c) (UnsafeMutablePointer<UInt8>?, UInt32, UnsafeMutableRawPointer?) -> Void
    typealias Read = @convention(c) (OpaquePointer, Callback?, UnsafeMutableRawPointer?, UInt32, UInt32) -> Int32

    private final class Stream {
        let receive: (UnsafeMutablePointer<UInt8>, Int) -> Void
        init(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Void) { self.receive = receive }
    }

    private let handle: OpaquePointer
    private let closeDevice: DeviceOperation
    private let setRate: SetUnsigned
    private let tune: SetUnsigned
    private let setGain: SetGain
    private let reset: DeviceOperation
    private let readAsync: Read
    private let cancelAsync: DeviceOperation

    init(handle: OpaquePointer, close: DeviceOperation, rate: SetUnsigned, tune: SetUnsigned,
         gain: SetGain, reset: DeviceOperation, read: Read, cancel: DeviceOperation) {
        self.handle = handle
        closeDevice = close
        setRate = rate
        self.tune = tune
        setGain = gain
        self.reset = reset
        readAsync = read
        cancelAsync = cancel
    }

    func configure(frequency: UInt32, sampleRate: UInt32) throws {
        guard setRate(handle, sampleRate) == 0, setGain(handle, 0) == 0,
              tune(handle, frequency) == 0, reset(handle) == 0 else {
            throw RadioError.message("RTL-SDR configuration failed.")
        }
    }

    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        let stream = Stream { [self] pointer, count in
            if !receive(pointer, count) { cancel() }
        }
        let result = withExtendedLifetime(stream) {
            readAsync(handle, { pointer, length, context in
                guard let pointer, let context else { return }
                Unmanaged<Stream>.fromOpaque(context).takeUnretainedValue().receive(pointer, Int(length))
            }, Unmanaged.passUnretained(stream).toOpaque(), 16, 131072)
        }
        guard result == 0 else {
            throw RadioError.message("RTL-SDR stream ended (\(result)). Check the receiver connection.")
        }
    }

    func cancel() { _ = cancelAsync(handle) }
    func close() { _ = closeDevice(handle) }
}
