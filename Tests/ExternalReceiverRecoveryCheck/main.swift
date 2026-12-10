import AppKit
import Foundation
@testable import SkywaveSDR

private struct FixtureFailure: Error, CustomStringConvertible {
    let description: String
}

private struct Configuration: Equatable {
    let frequency: UInt32
    let sampleRate: UInt32
}

private struct ReceiverOperations: Equatable {
    var opens = 0
    var configurations: [Configuration] = []
    var cancellations = 0
    var closes = 0
}

/// Models the driver behavior behind the regression: an occupied SDRplay can
/// disappear from enumeration even though its external owner still has it.
private final class RecoveryBackend: IQReceiverBackend, @unchecked Sendable {
    let rtl = RadioDevice(id: 0, name: "Fixture RTL GMRS", identity: "external-recovery-rtl")
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "Fixture SDRplay weather",
                          family: .sdrplay, identity: "external-recovery-rsp")
    private let lock = NSLock()
    private var rspConnected = true
    private var rspOpen = false
    private var operations: [UInt32: ReceiverOperations] = [:]
    private var discoveryCount = 0

    var discoveries: Int { lock.withLock { discoveryCount } }
    func metrics(_ id: UInt32) -> ReceiverOperations { lock.withLock { operations[id] ?? .init() } }

    func discover() throws -> [RadioDevice] {
        lock.withLock {
            discoveryCount += 1
            return rspConnected && !rspOpen ? [rtl, rsp] : [rtl]
        }
    }

    func unplugSDRplay() { lock.withLock { rspConnected = false } }

    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        try lock.withLock {
            guard device == rtl.id || device == rsp.id && rspConnected && !rspOpen else {
                throw FixtureFailure(description: "Fixture receiver is unavailable")
            }
            if device == rsp.id { rspOpen = true }
            operations[device, default: .init()].opens += 1
        }
        return RecoveryConnection(backend: self, device: device)
    }

    func configured(_ device: UInt32, frequency: UInt32, sampleRate: UInt32) {
        lock.withLock {
            operations[device, default: .init()].configurations.append(.init(frequency: frequency, sampleRate: sampleRate))
        }
    }

    func cancelled(_ device: UInt32) {
        lock.withLock { operations[device, default: .init()].cancellations += 1 }
    }

    func closed(_ device: UInt32) {
        lock.withLock {
            operations[device, default: .init()].closes += 1
            if device == rsp.id { rspOpen = false }
        }
    }
}

private final class RecoveryConnection: IQReceiverConnection, @unchecked Sendable {
    private let backend: RecoveryBackend
    private let device: UInt32
    private let lock = NSLock()
    private var cancelled = false
    private var closed = false

    init(backend: RecoveryBackend, device: UInt32) { self.backend = backend; self.device = device }
    deinit { close() }

    func configure(frequency: UInt32, sampleRate: UInt32) throws {
        backend.configured(device, frequency: frequency, sampleRate: sampleRate)
    }

    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        var samples = [UInt8](repeating: 127, count: 8_192)
        while !lock.withLock({ cancelled || closed }) {
            if !samples.withUnsafeMutableBufferPointer({ receive($0.baseAddress!, $0.count) }) { return }
            Thread.sleep(forTimeInterval: 0.004)
        }
    }

    func cancel() {
        let first = lock.withLock { () -> Bool in
            guard !cancelled else { return false }
            cancelled = true
            return true
        }
        if first { backend.cancelled(device) }
    }

    func close() {
        let first = lock.withLock { () -> Bool in
            guard !closed else { return false }
            closed = true
            return true
        }
        if first { backend.closed(device) }
    }
}

@MainActor private final class NoBluetooth: BBLinkTransport {
    var onEvent: ((BBLinkTransportEvent) -> Void)?
    private(set) var operations = 0
    func scan() { operations += 1 }
    func connect(_ id: UUID) { operations += 1 }
    func setForeground(_ foreground: Bool) {}
    func disconnect(completion: @escaping () -> Void) { completion() }
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        operations += 1
        completion(.failure(FixtureFailure(description: "Fixture never uses Bluetooth")))
    }
}

@MainActor private func wait(_ message: String, _ condition: () -> Bool) async throws {
    for _ in 0..<500 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw FixtureFailure(description: message)
}

@MainActor private func checkRecovery() async throws {
    var assertions = 0
    func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        guard value() else { throw FixtureFailure(description: message) }
        assertions += 1
    }
    let folder = URL(fileURLWithPath: ".build/external-receiver-recovery-check/data", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let suite = "ExternalReceiverRecovery.\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let backend = RecoveryBackend()
    let radio = ReceiverRadio(backend: backend, monitorAudio: false)
    let registry = RadioRegistry(preferences: preferences)
    let transport = NoBluetooth()
    let link = BBLinkAPRSSession(transport: transport, preferences: preferences, startTimers: false)
    let bluetooth = MacKenwoodBluetoothAPRS(link: link, preferences: preferences, observesSleep: false)
    let usb = KenwoodRemoteAPRS(inbox: APRSMessageInbox(historyURL: nil, preferences: preferences), preferences: preferences)
    let session = RadioSession(radio: radio, preferences: preferences,
        pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"), transmissionFolder: folder.appendingPathComponent("clips"),
        kenwoodBluetoothAPRS: bluetooth, kenwoodRemoteAPRS: usb, registry: registry,
        aprsIS: MacAPRSISService(preferences: preferences, observesLifecycle: false))
    let router = IPhoneReceiverRouter(session: session, findPorts: { [] }, findAudio: { [] })
    let owner = "Cockpit Weather"
    let gmrsOwner = "GMRS Radio"
    let frequency: UInt32 = 462_562_500
    var weather: (any IQReceiverConnection)?
    defer {
        weather?.cancel(); weather?.close()
        session.restoreAfterExternalReceiver(owner)
        session.stopChannel(owner: gmrsOwner)
        radio.stop()
    }
    func refresh() {
        session.refreshReceiverDiscovery()
    }

    refresh()
    try await wait("Initial discovery did not find both fixture receivers") { radio.snapshot().devices.count == 2 }
    session.updateReceiverSelection(radio.snapshot().devices)
    session.selectReceiver(backend.rtl.id)
    session.listenOnChannel(frequency, mode: .gmrsFM, owner: gmrsOwner, receiverID: backend.rtl.id, antenna: .a)
    try await wait("Companion RTL GMRS stream did not produce samples") { radio.snapshot().receiving }
    try check(session.assignedReceiver(for: .channel(gmrsOwner)) == backend.rtl, "GMRS did not retain its RTL assignment")
    let rtlOperations = backend.metrics(backend.rtl.id)
    try check(rtlOperations.opens == 1 && rtlOperations.closes == 0, "GMRS fixture did not use one live production receiver stream")
    let acquired = await session.releaseForExternalReceiver(owner, receiverID: backend.rsp.id, frequency: 978_000_000)
    try check(acquired, "Cockpit Weather could not reserve the spare SDRplay")
    weather = try radio.openIQ(device: backend.rsp.id, antenna: .a)
    _ = try weather!.configureAircraft(frequency: 978_000_000, sampleRate: 2_083_333)
    session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [978_000_000], detail: "Fixture samples"), for: owner)

    let frameBeforeRefresh = radio.snapshot().frame
    refresh()
    try await wait("Busy SDRplay omission was not reproduced") { radio.snapshot().devices == [backend.rtl] }
    session.updateReceiverSelection(radio.snapshot().devices)
    try check(session.receiverDevices.contains(backend.rsp) && session.availableReceivers.contains(backend.rsp),
              "External reservation did not retain omitted SDRplay in Mac receiver lists")
    try check(router.choices().contains { $0.id == IPhoneReceiverRouter.key(backend.rsp) && !$0.available },
              "Phone receiver choices lost or offered the occupied weather receiver")
    try check(backend.metrics(backend.rtl.id) == rtlOperations, "Read-only discovery changed the live GMRS connection")
    try await wait("GMRS telemetry stopped during discovery") { radio.snapshot().frame > frameBeforeRefresh }
    try check(radio.settings().frequency == frequency && radio.settings().mode == .gmrsFM,
              "Discovery retuned the companion GMRS receiver")

    weather!.cancel()
    let cancellationDiscovery = backend.discoveries
    refresh()
    try await wait("Discovery did not complete after weather cancellation") { backend.discoveries > cancellationDiscovery }
    try check(backend.metrics(backend.rsp.id).closes == 0 && radio.snapshot().devices == [backend.rtl],
              "Cancel incorrectly made the still-open weather receiver selectable")
    weather!.close()
    try check(backend.metrics(backend.rsp.id).closes == 1, "Fixture native Close did not finish before outer restoration")
    let beforeStopDiscoveries = backend.discoveries
    session.restoreAfterExternalReceiver(owner)
    try await wait("Stopping Cockpit Weather did not refresh stale inventory to recover SDRplay") {
        radio.snapshot().devices.contains(backend.rsp)
    }
    session.updateReceiverSelection(radio.snapshot().devices)
    try check(backend.discoveries == beforeStopDiscoveries + 1, "External Stop did not request exactly one fresh discovery")
    try check(session.receiverDevices.contains(backend.rsp) && session.availableReceivers.contains(backend.rsp),
              "SDRplay did not return to Mac receiver lists after Stop")
    try check(router.choices().contains { $0.id == IPhoneReceiverRouter.key(backend.rsp) && $0.available },
              "SDRplay did not return as available in phone receiver choices")
    try check(session.externalReservation(for: owner) == nil && registry.leases.isEmpty,
              "Stopped weather owner left a receiver reservation")
    try check(backend.metrics(backend.rtl.id) == rtlOperations && radio.snapshot().receiving,
              "Weather Stop disturbed the companion RTL GMRS stream")
    try check(session.channelSnapshot(owner: gmrsOwner).tunedFrequency == frequency
              && session.assignedReceiver(for: .channel(gmrsOwner)) == backend.rtl,
              "Weather Stop changed GMRS tuning or assignment")

    let afterStopDiscoveries = backend.discoveries
    session.restoreAfterExternalReceiver(owner)
    session.restoreAfterExternalReceiver("Unknown fixture owner")
    try await Task.sleep(for: .milliseconds(100))
    try check(backend.discoveries == afterStopDiscoveries && backend.metrics(backend.rtl.id) == rtlOperations,
              "Repeated or unknown-owner cleanup performed another discovery or restoration")

    backend.unplugSDRplay()
    refresh()
    try await wait("Genuine idle SDRplay unplug did not update raw discovery") { radio.snapshot().devices == [backend.rtl] }
    session.updateReceiverSelection(radio.snapshot().devices)
    try check(!session.receiverDevices.contains(backend.rsp) && !session.availableReceivers.contains(backend.rsp),
              "Inventory recovery retained a genuinely unplugged idle SDRplay")
    try check(!router.choices().contains { $0.id == IPhoneReceiverRouter.key(backend.rsp) },
              "Phone receiver choices retained unplugged SDRplay")
    try check(radio.snapshot().receiving && backend.metrics(backend.rtl.id) == rtlOperations,
              "Unplug discovery interrupted the companion GMRS stream")
    try check(transport.operations == 0, "Fixture accessed an unrelated Bluetooth transport")

    session.stopChannel(owner: gmrsOwner)
    try await wait("GMRS cleanup did not finish") { !session.scanning && !radio.snapshot().running }
    await radio.waitUntilStopped()
    try check(backend.metrics(backend.rtl.id).closes == 1, "GMRS fixture did not close its synthetic stream")
    print("PASS: \(assertions) production external-receiver recovery checks; busy SDRplay omission, Stop rediscovery, Mac/phone availability, uninterrupted RTL GMRS, idempotent cleanup and genuine unplug removal. Synthetic I/Q only; no hardware/network.")
}

@_cdecl("external_receiver_recovery_check_main")
func externalReceiverRecoveryCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        Task { @MainActor in
            do { try await checkRecovery(); exit(0) }
            catch { print("FAIL: \(error)"); exit(1) }
        }
        RunLoop.main.run()
        return 0
    }
}
