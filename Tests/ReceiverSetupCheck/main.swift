import AppKit
import SwiftUI
@testable import SkywaveSDR

private final class SetupRadio: ScanRadio, @unchecked Sendable {
    var devices: [RadioDevice] = []
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    var deviceID: UInt32?
    var epoch = 0
    var frame = 0
    var audioEpoch: Int?
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { deviceID = device; self.frequency = frequency; running = true }
    func stop() { running = false }
    func tune(_ frequency: UInt32) { self.frequency = frequency }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) { self.frequency = frequency; if let mode { self.mode = mode } }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); epoch += 1; return epoch }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func setMode(_ mode: ReceiverMode) { self.mode = mode }
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) { audioEpoch = epoch }
    func clearAudioTap() { audioEpoch = nil }
    func snapshot() -> RadioSnapshot {
        frame += 1
        return RadioSnapshot(devices: devices, status: running ? "Receiving" : "Stopped", running: running,
                             spectrum: running ? [-60, -40, -60] : [], frame: frame,
                             tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, deskGainDevice: deviceID)
    }
}

@_cdecl("receiver_setup_check_main")
func receiverSetupCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            let rtl = RadioDevice(id: 0, name: "RTL-SDR QA", family: .rtlSDR)
            let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay QA", family: .sdrplay)
            let port = SerialPacketPort(id: "setup-ui-kenwood", name: "TH-D74 QA", path: "/dev/qa-only", isKenwood: true)
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("SetupUI-\(UUID())")
            try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            for deskDevice in [rtl, rsp] {
                for gnssFirst in [false, true] {
                    let desk = SetupRadio(), spare = SetupRadio()
                    desk.devices = [rtl, rsp]; spare.devices = desk.devices
                    let prefs = UserDefaults(suiteName: "SetupUI-\(UUID())")!
                    let path = root.appendingPathComponent(UUID().uuidString)
                    let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: path.appendingPathExtension("sqlite"),
                                               transmissionFolder: path.appendingPathExtension("clips"), backgroundRadio: spare)
                    session.updateReceiverSelection(desk.devices); session.selectReceiver(deskDevice.id)
                    let useID = UUID()
                    precondition(KenwoodUseMonitor.shared.begin(id: useID, portID: port.id, owner: .aviationWeather))
                    KenwoodUseMonitor.shared.update(useID, phase: .receiving)
                    @MainActor func startGNSS() async {
                        let reserved = await session.releaseForExternalReceiver("GNSS Lab", receiverID: rsp.id, frequency: 1_575_420_000)
                        precondition(reserved)
                        session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [1_575_420_000], detail: "GNSS receiving", sampleRate: 2_048_000), for: "GNSS Lab")
                        // The SDRplay API can omit a receiver held by a raw-I/Q decoder.
                        desk.devices = [rtl]
                        session.updateReceiverSelection(desk.devices)
                        precondition(session.listeningReceiver == deskDevice, "Discovery changed the listening receiver while GNSS was active")
                        precondition(session.availableReceivers.contains(rsp), "A leased receiver disappeared from the Setup inventory")
                    }
                    if gnssFirst { await startGNSS() }
                    precondition(session.receiverForDigitalReception(.aprs, frequency: APRSDecoder.frequency, mode: .amateurFM, requestedID: rtl.id, antenna: .a) == rtl)
                    if gnssFirst {
                        precondition(session.receiverForDigitalReception(.aprs, frequency: APRSDecoder.frequency, mode: .amateurFM, requestedID: nil, antenna: .a) == rtl)
                        precondition(session.receiverForDigitalReception(.aprs, frequency: APRSDecoder.frequency, mode: .amateurFM, requestedID: rsp.id, antenna: .a) == nil)
                    }
                    precondition(session.startAPRSListening(receiverID: rtl.id, antenna: .a) { _, _ in })
                    if !gnssFirst { await startGNSS() }
                    let aprs = deskDevice == rtl ? desk : spare
                    for _ in 0..<100 where aprs.audioEpoch == nil { try? await Task.sleep(for: .milliseconds(10)) }
                    precondition(aprs.running && aprs.frequency == 144_390_000)
                    prefs.set(ReceiverDeskSource.sdr.rawValue, forKey: "ReceiverSetupSource")
                    prefs.set(port.id, forKey: "ReceiverSetupKenwoodPort")
                    let hardware = KenwoodSetupHardware(serialDiscovery: { [port] }, audioDiscovery: { [] }, bluetoothDiscovery: { [] })
                    let setup = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in preconditionFailure("Inspecting a receiver opened the Kenwood") })
                    let host = NSHostingView(rootView: ReceiverSetupView(session: session, kenwoodHardware: hardware, kenwoodSetup: setup).defaultAppStorage(prefs))
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 790, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host
                    host.frame = window.contentLayoutRect
                    host.layoutSubtreeIfNeeded()
                    if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                    let epoch = aprs.epoch
                    for _ in 0..<10 {
                        // Physical-receiver status reads and Setup's polling must preserve all owners.
                        precondition(session.snapshot(forReceiver: rsp.id) == nil)
                        precondition(session.snapshot(forReceiver: rtl.id)?.tunedFrequency == 144_390_000)
                        precondition(session.snapshot(forReceiver: UInt32.max) == nil)
                        precondition(session.selectedDevice == deskDevice.id && session.externalReceiver(for: "GNSS Lab") == rsp &&
                                     session.assignedReceiver(for: .aprs) == rtl && aprs.running && aprs.frequency == 144_390_000 && aprs.epoch == epoch)
                        precondition(KenwoodUseMonitor.shared.use(for: port.id)?.id == useID && !setup.isBusy)
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    // Switching the visible source through AppStorage must also remain read-only.
                    for source in [ReceiverDeskSource.kenwood, .sdr] {
                        prefs.set(source.rawValue, forKey: "ReceiverSetupSource")
                        try? await Task.sleep(for: .milliseconds(100))
                        host.layoutSubtreeIfNeeded()
                        precondition(session.selectedDevice == deskDevice.id && aprs.running && aprs.epoch == epoch)
                        precondition(session.externalReceiver(for: "GNSS Lab") == rsp)
                        precondition(KenwoodUseMonitor.shared.use(for: port.id)?.id == useID && !setup.isBusy)
                    }
                    window.contentView = nil; window.close()
                    session.stopAPRSListening()
                    for _ in 0..<100 where session.assignedReceiver(for: .aprs) != nil { try? await Task.sleep(for: .milliseconds(10)) }
                    precondition(session.receiverForDigitalReception(.aprs, frequency: APRSDecoder.frequency, mode: .amateurFM, requestedID: nil, antenna: .a) == rtl)
                    precondition(session.startAPRSListening(receiverID: rtl.id, antenna: .a) { _, _ in })
                    for _ in 0..<100 where aprs.audioEpoch == nil { try? await Task.sleep(for: .milliseconds(10)) }
                    precondition(aprs.running && session.externalReceiver(for: "GNSS Lab") == rsp)
                    // Releasing the selected raw-I/Q radio first must not reroute the spare stream.
                    session.restoreAfterExternalReceiver("GNSS Lab")
                    session.updateReceiverSelection(desk.devices)
                    precondition(session.listeningReceiver == deskDevice && session.assignedReceiver(for: .aprs) == rtl)
                    precondition(session.snapshot(forReceiver: rtl.id)?.tunedFrequency == 144_390_000 && aprs.running)
                    precondition(KenwoodUseMonitor.shared.use(for: port.id)?.id == useID)
                    session.stopAPRSListening()
                    for _ in 0..<100 where session.assignedReceiver(for: .aprs) != nil { try? await Task.sleep(for: .milliseconds(10)) }
                    KenwoodUseMonitor.shared.end(useID)
                    session.updateReceiverSelection(desk.devices)
                    precondition(session.availableReceivers == [rtl], "A missing receiver remained in the idle inventory")
                }
            }
            print("PASS: GNSS/APRS in both desk/start orders with Kenwood Aviation WX first, missing busy SDRplay discovery, Auto/explicit APRS allocation, restart and independent cleanup; Setup inspection preserves all owners")
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
