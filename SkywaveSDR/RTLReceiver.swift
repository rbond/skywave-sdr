import Darwin
import Foundation

struct RTLDeviceInventory {
    private var ids: [String: UInt32] = [:]
    private var ambiguous: Set<String> = []
    private let sessionIdentity = UUID().uuidString

    mutating func resolve(_ enumerated: [RadioDevice]) -> [(device: RadioDevice, index: UInt32)] {
        let grouped = Dictionary(grouping: enumerated, by: \.identity)
        ambiguous.formUnion(grouped.filter { $0.value.count > 1 || $0.value.contains(where: \.provisionalIdentity) }.keys)
        var occurrences: [String: Int] = [:]
        return enumerated.map { entry in
            let occurrence = occurrences[entry.identity, default: 0]
            occurrences[entry.identity] = occurrence + 1
            // A USB index can change when another dongle is removed. Use its
            // serial identity where available, keeping identical entries distinct.
            let key = "\(entry.identity)\0\(occurrence)"
            let id = ids[key] ?? UInt32(ids.count)
            ids[key] = id
            let provisional = ambiguous.contains(entry.identity)
            return (RadioDevice(id: id, name: entry.name, identity: entry.identity,
                physicalIdentity: provisional ? "rtl-connection:\(sessionIdentity):\(id)" : entry.identity,
                provisionalIdentity: provisional), entry.id)
        }
    }
}

final class RTLReceiver: IQReceiverBackend, @unchecked Sendable {
    static let gpsBiasTProductName = "Blog V4"
    private var library: UnsafeMutableRawPointer?
    private let lock = NSLock()
    private let inventoryLock = NSLock()
    private var inventory = RTLDeviceInventory()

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
        try inventoryLock.withLock { try inventory.resolve(enumerate()).map(\.device) }
    }

    func rtlDeviceIndex(for id: UInt32) throws -> UInt32 {
        try inventoryLock.withLock {
            guard let entry = try inventory.resolve(enumerate()).first(where: { $0.device.id == id }) else {
                throw RadioError.message("The selected RTL-SDR is no longer connected. Refresh the receiver list.")
            }
            return entry.index
        }
    }

    private func enumerate() throws -> [RadioDevice] {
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
        let usbStrings = try? symbol("rtlsdr_get_usb_strings", RTLConnection.USBStrings.self)
        let tunerGain = try? symbol("rtlsdr_set_tuner_gain", RTLConnection.SetGain.self)
        let tunerGains = try? symbol("rtlsdr_get_tuner_gains", RTLConnection.GetGains.self)
        let bandwidth = try? symbol("rtlsdr_set_tuner_bandwidth", RTLConnection.SetUnsigned.self)
        let biasT = try? symbol("rtlsdr_set_bias_tee", RTLConnection.SetGain.self)
        let tunerType = try? symbol("rtlsdr_get_tuner_type", RTLConnection.DeviceOperation.self)
        var handle: OpaquePointer?
        let index = try rtlDeviceIndex(for: device)
        guard open(&handle, index) == 0, let handle else {
            throw RadioError.message("Cannot open RTL-SDR. Quit other SDR apps, reconnect the USB receiver, then retry.")
        }
        return RTLConnection(handle: handle, close: close, rate: rate, tune: tune, gain: gain,
                             reset: reset, read: read, cancel: cancel, usbStrings: usbStrings,
                             tunerGain: tunerGain, tunerGains: tunerGains, bandwidth: bandwidth, biasT: biasT, tunerType: tunerType?(handle) ?? 0)
    }

    deinit { if let library { dlclose(library) } }
}

private final class RTLConnection: IQReceiverConnection, @unchecked Sendable {
    typealias DeviceOperation = @convention(c) (OpaquePointer) -> Int32
    typealias SetUnsigned = @convention(c) (OpaquePointer, UInt32) -> Int32
    typealias SetGain = @convention(c) (OpaquePointer, Int32) -> Int32
    typealias GetGains = @convention(c) (OpaquePointer, UnsafeMutablePointer<Int32>?) -> Int32
    typealias USBStrings = @convention(c) (OpaquePointer, UnsafeMutablePointer<CChar>?,
                                           UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<CChar>?) -> Int32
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
    private let usbStrings: USBStrings?
    private let setTunerGain: SetGain?
    private let getTunerGains: GetGains?
    lazy var rtlTunerGains: [Int] = {
        guard setTunerGain != nil, let getTunerGains else { return [] }
        let count = getTunerGains(handle, nil)
        guard (1...256).contains(count) else { return [] }
        var gains = [Int32](repeating: 0, count: Int(count))
        guard getTunerGains(handle, &gains) == count else { return [] }
        return Array(Set(gains.map(Int.init))).sorted()
    }()
    let tunerBandwidthSupported: Bool
    private let setBandwidth: SetUnsigned?
    private let setBiasT: SetGain?
    private let biasLock = NSLock()
    private var gpsBiasTEnabled = false
    // The librtlsdr callback runs inside libusb event handling.
    var gainUpdatesDuringRead: Bool { false }

    init(handle: OpaquePointer, close: DeviceOperation, rate: SetUnsigned, tune: SetUnsigned,
         gain: SetGain, reset: DeviceOperation, read: Read, cancel: DeviceOperation,
         usbStrings: USBStrings?, tunerGain: SetGain?, tunerGains: GetGains?,
         bandwidth: SetUnsigned?, biasT: SetGain?, tunerType: Int32) {
        self.handle = handle
        closeDevice = close
        setRate = rate
        self.tune = tune
        setGain = gain
        self.reset = reset
        readAsync = read
        cancelAsync = cancel
        self.usbStrings = usbStrings
        setTunerGain = tunerGain
        getTunerGains = tunerGains
        tunerBandwidthSupported = bandwidth != nil && [1, 5, 6].contains(tunerType)
        setBandwidth = bandwidth
        setBiasT = biasT
    }

    func configureGPS(constellation: GNSSConstellation, biasT: Bool, gain: Int) throws {
        guard constellation != .glonass else {
            throw RadioError.message("Live GLONASS reception requires a wideband SDRplay receiver.")
        }
        if biasT {
            var product = [CChar](repeating: 0, count: 256)
            guard usbStrings?(handle, nil, &product, nil) == 0,
                  product.starts(with: RTLReceiver.gpsBiasTProductName.utf8CString), setBiasT != nil else {
                throw RadioError.message("GPS antenna power requires a supported RTL-SDR Blog V4.")
            }
        }
        let sampleRate = GPSSignalPocketSDR.sampleRate(for: constellation, sdrplay: false)
        try configure(frequency: constellation.centerFrequency, sampleRate: sampleRate)
        guard setGain(handle, 1) == 0, setTunerGain?(handle, Int32(gain * 10)) == 0 else {
            throw RadioError.message("Couldn’t set the RTL-SDR’s GPS gain.")
        }
        if !biasT || constellation != .gps {
            guard setBandwidth?(handle, constellation == .gps ? 2_000_000 : sampleRate) == 0 else {
                throw RadioError.message("Couldn’t set the RTL-SDR’s GPS bandwidth.")
            }
        }
        guard biasT else { return }
        gpsBiasTEnabled = true
        guard setBiasT?(handle, 1) == 0 else {
            throw RadioError.message("Couldn’t turn on the RTL-SDR’s antenna power.")
        }
    }

    func configureWideCapture(frequency: UInt32) throws -> IQSampleFormat {
        try configure(frequency: frequency, sampleRate: RadioSnapshot.rtlWideCaptureRate)
        return .unsigned8
    }

    func configure(frequency: UInt32, sampleRate: UInt32) throws {
        guard setRate(handle, sampleRate) == 0, setGain(handle, 0) == 0,
              tune(handle, frequency) == 0, reset(handle) == 0 else {
            throw RadioError.message("RTL-SDR configuration failed.")
        }
    }

    func applyDeskGain(_ settings: ReceiverGainSettings) throws {
        guard let requested = settings.rtlManualGain else {
            guard setGain(handle, 0) == 0 else { throw RadioError.message("Couldn’t enable RTL-SDR automatic tuner gain.") }
            return
        }
        guard let setTunerGain, rtlTunerGains.contains(requested) else {
            throw RadioError.message("This RTL-SDR does not support the requested gain step.")
        }
        guard setGain(handle, 1) == 0, setTunerGain(handle, Int32(requested)) == 0 else {
            _ = setGain(handle, 0)
            throw RadioError.message("Couldn’t set the RTL-SDR gain. Automatic gain was requested.")
        }
    }

    func applyHardwareFilters(_ settings: ReceiverHardwareFilters) throws {
        guard tunerBandwidthSupported else {
            if settings.bandwidth != 0 { throw RadioError.message("This RTL-SDR tuner does not offer adjustable bandwidth.") }
            return
        }
        guard setBandwidth?(handle, UInt32(settings.bandwidth)) == 0 else {
            throw RadioError.message("Couldn’t set the RTL-SDR tuner bandwidth. Select Automatic or a wider bandwidth.")
        }
    }

    func normalizedGain(_ settings: ReceiverGainSettings) -> ReceiverGainSettings {
        var result = settings
        if let requested = settings.rtlManualGain,
           let step = rtlTunerGains.min(by: { abs($0 - requested) < abs($1 - requested) }) {
            result.rtlManualGain = step
        }
        return result
    }

    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        let stream = Stream { [self] pointer, count in
            if !receive(pointer, count) { _ = cancelAsync(handle) }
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

    func cancel() {
        _ = cancelAsync(handle)
        disableGPSBiasT()
    }

    func close() {
        disableGPSBiasT()
        _ = closeDevice(handle)
    }

    private func disableGPSBiasT() {
        biasLock.withLock {
            if gpsBiasTEnabled, setBiasT?(handle, 0) == 0 { gpsBiasTEnabled = false }
        }
    }
}
