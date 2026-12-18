import Foundation
import IOKit

final class SDRplayReceiver: IQReceiverBackend, @unchecked Sendable {
    static let firstDeviceID: UInt32 = 1 << 31
    private var ids: [String: UInt32] = [:]
    private var nextID = firstDeviceID
    private let lock = NSLock()

    static var usbReceiverPresent: Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        while true {
            let device = IOIteratorNext(iterator)
            guard device != 0 else { return false }
            let vendor = IORegistryEntryCreateCFProperty(device, "idVendor" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
            IOObjectRelease(device)
            if vendor?.intValue == 0x1df7 { return true }
        }
    }

    func discover() throws -> [RadioDevice] {
        var devices = [SkyRSPDevice](repeating: SkyRSPDevice(), count: 16)
        var count: UInt32 = 0
        try Self.check(sky_rsp_discover(&devices, UInt32(devices.count), &count), action: "find receivers")
        lock.lock(); defer { lock.unlock() }
        return devices.prefix(Int(count)).compactMap { device in
            // `available` describes whether the API can select it right now, not
            // whether it is connected. A receiver already streaming in Skywave
            // must remain in discovery; RadioSession tracks its current owner.
            let serial = withUnsafeBytes(of: device.serial) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            let id: UInt32
            if let existing = ids[serial] {
                id = existing
            } else {
                id = nextID
                ids[serial] = id
                nextID += 1
            }
            return RadioDevice(id: id, name: "SDRplay RSP2 / RSP2pro", family: .sdrplay, identity: "sdrplay:\(serial)")
        }
    }

    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        let serial = lock.withLock { ids.first(where: { $0.value == device })?.key }
        guard let serial else {
            throw RadioError.message("Refresh the receiver list before opening the RSP2pro.")
        }
        var handle: OpaquePointer?
        try Self.check(sky_rsp_open(serial, &handle), action: "open the receiver")
        guard let handle else { throw RadioError.message("Couldn’t open the RSP2pro.") }
        return SDRplayConnection(handle: handle, antenna: antenna)
    }

    static func check(_ status: Int32, action: String) throws {
        let message: String
        switch status {
        case 0: return
        case Int32(SKY_RSP_NO_SDK): message = "This Skywave build needs the SDRplay Hardware API SDK to enable RSP2pro support."
        case Int32(SKY_RSP_NO_DRIVER): message = "Install the SDRplay Hardware API 3.15 for macOS, then refresh the receiver list."
        case Int32(SKY_RSP_VERSION): message = "The installed SDRplay API version does not match this Skywave build."
        case Int32(SKY_RSP_UNAVAILABLE): message = "The RSP2pro is unavailable. Check USB and close other SDR apps."
        case Int32(SKY_RSP_TIMEOUT): message = "The RSP2pro stopped delivering samples. Check its USB connection."
        case Int32(SKY_RSP_REMOVED): message = "The RSP2pro disconnected or reported a hardware failure."
        case Int32(SKY_RSP_OVERRUN): message = "The Mac could not keep up with the receiver’s sample stream. Try again."
        case 14: message = "The SDRplay API service is not responding. Check its USB connection and Hardware API service."
        case 24: message = "The SDRplay API service version is incompatible. Check the Hardware API installation."
        default: message = "SDRplay couldn’t \(action) (API error \(status))."
        }
        throw SDRplayFailure(code: status, message: message)
    }
}

private final class SDRplayConnection: IQReceiverConnection, @unchecked Sendable {
    private enum Capture {
        case radio, wideCapture, aircraft, television, sensors, balloon
        case gps(biasT: Bool)
    }
    private let handle: OpaquePointer
    private let antenna: ReceiverAntenna
    private var frequency: UInt32 = 0
    private var sampleRate: UInt32 = 0
    private var capture = Capture.radio

    init(handle: OpaquePointer, antenna: ReceiverAntenna) {
        self.handle = handle
        self.antenna = antenna
    }

    func configure(frequency: UInt32, sampleRate: UInt32) throws {
        guard ReceiverFamily.sdrplay.frequencyRange.contains(frequency) else {
            throw RadioError.message("The requested tuner center is outside the RSP2pro’s tuning range.")
        }
        guard sampleRate >= 2_000_000 || sampleRate == ReceiverMode.hdRadio.radioRate ||
              sampleRate == AISSignalDecoder.sampleRate else {
            throw RadioError.message("This mode requires a sample rate that the RSP2pro adapter doesn’t support yet.")
        }
        guard antenna != .highZ || frequency <= 30_000_000 else {
            throw RadioError.message("Choose Antenna A or B for frequencies above 30 MHz.")
        }
        self.frequency = frequency
        self.sampleRate = sampleRate
        capture = .radio
    }

    func configureWideCapture(frequency: UInt32) throws -> IQSampleFormat {
        try configure(frequency: frequency, sampleRate: RadioSnapshot.rspWideCaptureRate)
        capture = .wideCapture
        return .signed16
    }

    func configureBroadcastTV(frequency: UInt32, sampleRate: UInt32) throws {
        guard sampleRate == 8_000_000, antenna != .highZ else {
            throw RadioError.message("TV capture on the RSP2pro requires 8 MS/s and Antenna A or B.")
        }
        try configure(frequency: frequency, sampleRate: sampleRate)
        capture = .television
    }

    func configureAircraft(frequency: UInt32, sampleRate: UInt32) throws -> IQSampleFormat {
        try configure(frequency: frequency, sampleRate: sampleRate)
        capture = .aircraft
        return .signed16
    }

    var tunerBandwidthSupported: Bool { true }

    func applyHardwareFilters(_ settings: ReceiverHardwareFilters) throws {
        try SDRplayReceiver.check(sky_rsp_set_filters(handle, settings.broadcastNotch && antenna != .highZ ? 1 : 0,
            UInt32(settings.bandwidth), settings.dcCorrection ? 1 : 0, settings.iqCorrection ? 1 : 0), action: "adjust receiver filters")
    }

    var hardwareOverload: Bool? { sky_rsp_overload(handle) != 0 }

    func applyDeskGain(_ settings: ReceiverGainSettings) throws {
        let maximum = ReceiverGainSettings.rspMaximumLNA(at: frequency, antenna: antenna)
        let lna = settings.rspLNA.map { Int32(max(0, min(maximum, $0))) } ?? -1
        let reduction = Int32(max(20, min(59, settings.rspIFReduction)))
        try SDRplayReceiver.check(sky_rsp_set_gain(handle, lna, settings.rspAutomaticIF ? 1 : 0, reduction),
                                  action: "adjust gain")
    }

    func normalizedGain(_ settings: ReceiverGainSettings) -> ReceiverGainSettings {
        var result = settings
        let maximum = ReceiverGainSettings.rspMaximumLNA(at: frequency, antenna: antenna)
        result.rspLNA = settings.rspLNA.map { max(0, min(maximum, $0)) }
        result.rspIFReduction = max(20, min(59, settings.rspIFReduction))
        return result
    }

    func configureWeatherSensors(frequency: UInt32) throws {
        try configure(frequency: frequency, sampleRate: 2_000_000)
        capture = .sensors
    }

    func configureGPS(constellation: GNSSConstellation, biasT: Bool, gain _: Int) throws {
        guard antenna != .highZ else { throw RadioError.message("Choose Antenna A or B for satellite reception.") }
        guard !biasT || antenna == .b else { throw RadioError.message("Bias-T requires Antenna B.") }
        frequency = constellation.centerFrequency
        sampleRate = GPSSignalPocketSDR.sampleRate(for: constellation, sdrplay: true)
        capture = .gps(biasT: biasT)
    }

    func configureBalloon(frequency: UInt32) throws {
        try configure(frequency: frequency, sampleRate: 2_304_000)
        capture = .balloon
    }

    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        // Keep the ADC above 2 MS/s and supply the decoders' exact sample rates.
        let decimation: UInt32
        switch sampleRate {
        case ReceiverMode.hdRadio.radioRate: decimation = 2
        case AISSignalDecoder.sampleRate: decimation = 16
        default: decimation = 1
        }
        let started: Int32
        switch capture {
        case .radio: started = sky_rsp_start(handle, frequency, sampleRate * decimation, antenna.rawValue, decimation)
        case .wideCapture: started = sky_rsp_start_wide_capture(handle, frequency, antenna.rawValue)
        case .aircraft: started = sky_rsp_start_aircraft(handle, frequency, sampleRate, antenna.rawValue)
        case .television: started = sky_rsp_start_tv(handle, frequency, sampleRate, antenna.rawValue)
        case .sensors: started = sky_rsp_start_sensors(handle, frequency, antenna.rawValue)
        case .gps(let biasT): started = sky_rsp_start_gps(handle, frequency, sampleRate, antenna.rawValue, biasT ? 1 : 0)
        case .balloon: started = sky_rsp_start_balloon(handle, frequency, antenna.rawValue)
        }
        if started == Int32(SKY_RSP_CANCELLED) { return }
        try SDRplayReceiver.check(started, action: "start streaming")
        defer { sky_rsp_finish(handle) }
        // Leave enough samples for the narrow 8192-point analysis after resampling.
        let count: Int
        if case .wideCapture = capture { count = 65_536 * 4 } else { count = 65_536 }
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        defer { buffer.deallocate() }
        while true {
            let status = sky_rsp_read(handle, buffer, UInt32(count))
            if status == Int32(SKY_RSP_CANCELLED) { return }
            try SDRplayReceiver.check(status, action: "read samples")
            if !receive(buffer, count) { return }
        }
    }

    func cancel() { sky_rsp_cancel(handle) }
    func close() { sky_rsp_close(handle) }
}

final class USBReceivers: IQReceiverBackend, @unchecked Sendable {
    private let rtl = RTLReceiver()
    private let rsp = SDRplayReceiver()
    private let registry = RadioRegistry.shared
    private let inventoryLock = NSLock()
    private var inventory: [UInt32: RadioDevice] = [:]

    func rtlDeviceIndex(for id: UInt32) throws -> UInt32 {
        try rtl.rtlDeviceIndex(for: id)
    }

    func discover() throws -> [RadioDevice] {
        let devices = try discoverNative()
        for device in devices { _ = try device.register(in: registry) }
        inventoryLock.withLock { for device in devices { inventory[device.id] = device } }
        return devices
    }
    private func discoverNative() throws -> [RadioDevice] {
        let rtlResult = Result { try rtl.discover() }
        let rtlDevices = (try? rtlResult.get()) ?? []
        guard SDRplayReceiver.usbReceiverPresent else { return try rtlResult.get() }
        do {
            let rspDevices = try rsp.discover()
            guard !rtlDevices.isEmpty || !rspDevices.isEmpty else {
                throw RadioError.message("The SDRplay device isn’t available. Close other SDR apps and check the Hardware API service.")
            }
            return rtlDevices + rspDevices
        } catch {
            if rtlDevices.isEmpty { throw error }
            return rtlDevices
        }
    }

    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        try open(device: device, antenna: antenna, parentLease: nil)
    }
    func open(device: UInt32, antenna: ReceiverAntenna, parentLease: UUID?) throws -> any IQReceiverConnection {
        guard let descriptor = inventoryLock.withLock({ inventory[device] }) else {
            throw RadioError.message("Refresh receiver discovery before opening this radio.")
        }
        _ = try descriptor.register(in: registry)
        let lease = try registry.acquire(endpointID: descriptor.connectionEndpoint.id,
            driver: descriptor.family == .sdrplay ? .sdrplay : .rtlSDR, access: .exclusive, parentID: parentLease)
        let backend: any IQReceiverBackend = device >= SDRplayReceiver.firstDeviceID ? rsp : rtl
        do { return RegisteredIQReceiver(base: try backend.open(device: device, antenna: antenna), registry: registry, lease: lease) }
        catch { registry.release(lease); throw error }
    }
}
