import Foundation

extension RadioDevice {
    var connectionEndpoint: RadioEndpoint {
        .init(id: "sdr-usb:\(physicalIdentity)", kind: .usbIQ, label: name, identityKey: physicalIdentity, capabilities: [.control, .receiveAudio, .iq])
    }
    @discardableResult func register(in registry: RadioRegistry) throws -> UUID {
        try registry.identify(endpoint: connectionEndpoint, driver: family == .sdrplay ? .sdrplay : .rtlSDR,
            identity: physicalIdentity, name: name, evidence: provisionalIdentity ? .connectionIdentity : .reportedHardware)
    }
}

/// Owns the common physical-radio lease until the native connection closes.
/// Cancel only requests cancellation; it never releases a still-running driver.
final class RegisteredIQReceiver: IQReceiverConnection, @unchecked Sendable {
    private let base: any IQReceiverConnection
    private let registry: RadioRegistry
    private let lease: UUID
    private let lock = NSLock()
    private var closed = false
    init(base: any IQReceiverConnection, registry: RadioRegistry, lease: UUID) { self.base = base; self.registry = registry; self.lease = lease }
    deinit { close() }
    var gainUpdatesDuringRead: Bool { base.gainUpdatesDuringRead }
    var rtlTunerGains: [Int] { base.rtlTunerGains }
    var tunerBandwidthSupported: Bool { base.tunerBandwidthSupported }
    func applyHardwareFilters(_ settings: ReceiverHardwareFilters) throws { try base.applyHardwareFilters(settings) }
    var hardwareOverload: Bool? { base.hardwareOverload }
    func configure(frequency: UInt32, sampleRate: UInt32) throws { try base.configure(frequency: frequency, sampleRate: sampleRate) }
    func configureWideCapture(frequency: UInt32) throws -> IQSampleFormat { try base.configureWideCapture(frequency: frequency) }
    func configureAircraft(frequency: UInt32, sampleRate: UInt32) throws -> IQSampleFormat { try base.configureAircraft(frequency: frequency, sampleRate: sampleRate) }
    func configureBroadcastTV(frequency: UInt32, sampleRate: UInt32) throws { try base.configureBroadcastTV(frequency: frequency, sampleRate: sampleRate) }
    func configureWeatherSensors(frequency: UInt32) throws { try base.configureWeatherSensors(frequency: frequency) }
    func configureGPS(constellation: GNSSConstellation, biasT: Bool, gain: Int) throws { try base.configureGPS(constellation: constellation, biasT: biasT, gain: gain) }
    func configureBalloon(frequency: UInt32) throws { try base.configureBalloon(frequency: frequency) }
    func applyDeskGain(_ settings: ReceiverGainSettings) throws { try base.applyDeskGain(settings) }
    func normalizedGain(_ settings: ReceiverGainSettings) -> ReceiverGainSettings { base.normalizedGain(settings) }
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws { try base.read(receive) }
    func cancel() { base.cancel() }
    func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true; base.close(); registry.release(lease)
    }
}
