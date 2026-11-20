import AppKit
import SwiftUI
import Combine
@testable import SkywaveSDR

private final class ActivityRadio: ScanRadio, @unchecked Sendable {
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

private final class PacketTransport: SerialPacketTransport, @unchecked Sendable {
    let lock = NSLock()
    var pending: [[UInt8]] = []
    var closed = false
    func emit(_ bytes: [UInt8]) { lock.withLock { pending.append(bytes) } }
    func read() throws -> [UInt8]? {
        Thread.sleep(forTimeInterval: 0.01)
        return lock.withLock { pending.isEmpty ? nil : pending.removeFirst() }
    }
    func write(_ bytes: [UInt8]) throws { preconditionFailure("Status display transmitted to the radio") }
    func close() { lock.withLock { closed = true } }
}

@_cdecl("kenwood_desk_activity_check_main")
func kenwoodDeskActivityCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            let rtl = RadioDevice(id: 0, name: "RTL-SDR QA", family: .rtlSDR)
            let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay QA", family: .sdrplay)
            let port = SerialPacketPort(id: "kenwood-activity-qa", name: "TH-D74 QA", path: "/dev/qa-only", isKenwood: true)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DeskActivity-\(UUID())")
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let radio = ActivityRadio(), spare = ActivityRadio()
            radio.devices = [rtl, rsp]; spare.devices = radio.devices
            let session = RadioSession(radio: radio, preferences: UserDefaults(suiteName: "DeskActivity-\(UUID())")!,
                                       pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
                                       transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: spare)
            session.updateReceiverSelection(radio.devices); session.selectReceiver(rsp.id)
            let gnss = await session.releaseForExternalReceiver("GNSS Lab", receiverID: rsp.id, frequency: 1_575_420_000)
            let acars = await session.releaseForExternalReceiver("ACARS Inbox", receiverID: rtl.id, frequency: 131_550_000)
            precondition(gnss && acars)
            session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [1_575_420_000], detail: "GNSS receiving"), for: "GNSS Lab")
            session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [131_550_000], detail: "ACARS receiving"), for: "ACARS Inbox")
            let reservations = session.externalReceiverReservations
            @MainActor func unchangedSDRs() -> Bool {
                session.externalReceiverReservations.count == reservations.count &&
                zip(session.externalReceiverReservations, reservations).allSatisfy { current, old in
                    current.id == old.id && current.name == old.name && current.device == old.device && current.frequency == old.frequency &&
                    current.usesListeningReceiver == old.usesListeningReceiver && current.activity == old.activity
                }
            }
            let desk = KenwoodDeskModel(discover: { [port] }, audioDevices: { [] },
                connect: { _, _ in preconditionFailure("Desk opened another USB connection") },
                permission: { preconditionFailure("Desk requested audio permission during APRS") })
            UserDefaults.standard.set(port.id, forKey: "KenwoodDeskPort")
            UserDefaults.standard.set(true, forKey: "HasOpenedReceiverSetup")
            @MainActor func activity() -> KenwoodDeskActivity? {
                KenwoodDeskActivity.current(portID: port.id, digital: session.kenwoodDigitalActivities,
                                            aprs: session.usbAPRSActivity, uses: KenwoodUseMonitor.shared.uses)
            }
            @MainActor func wait(_ condition: () -> Bool) async {
                for _ in 0..<200 { if condition() { return }; try? await Task.sleep(for: .milliseconds(10)) }
                preconditionFailure("Timed out waiting for packet status")
            }
            @MainActor func render(_ name: String) async {
                let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: desk,
                                        usesKenwood: true, receiverSelector: AnyView(Text("Kenwood TH-D74")))
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 940), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host
                try? await Task.sleep(for: .milliseconds(350))
                host.layoutSubtreeIfNeeded()
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/kenwood-desk-activity-check/\(name).png"))
                precondition(!desk.busy && !desk.listening && unchangedSDRs())
                precondition(radio.epoch == 0 && spare.epoch == 0 && activity()?.phase == "Connected")
                precondition(UserDefaults.standard.string(forKey: "KenwoodDeskPort") == port.id, "Desk metadata discovery replaced the owning session's receiver selection")
                window.contentView = nil; window.close()
            }
            // The same selected desk first mirrors Aviation WX, then packet reception.
            let aviation = KenwoodDigitalActivity(id: UUID(), owner: .aviationWeather, mode: "KRYY ATIS", portID: port.id,
                                                  receiving: true, stopping: false, frequency: 128_125_000,
                                                  status: "Aviation audio receiving", modulation: .am)
            session.updateKenwoodDigitalActivity(aviation)
            precondition(activity()?.audioActivity == aviation && activity()?.phase == "Receiving")
            session.removeKenwoodDigitalActivity(aviation.id)
            for source in [APRSInputSource.kenwood, .kiss] {
                let transport = PacketTransport()
                let input = APRSSerialInput(discover: { [port] }, connect: { _, _, writable in
                    precondition(!writable); return transport
                })
                let observation = input.$activity.sink { session.updateUSBAPRSActivity($0) }
                input.refreshPorts()
                input.start(portID: port.id, source: source, baud: 9_600) { _ in }
                await wait { input.isConnected }
                precondition(activity()?.phase == "Connected" && activity()?.connected == true && activity()?.packetActivity?.packetCount == 0)
                precondition(activity()?.audioActivity == nil && activity()?.windowID == "aprs-map" && activity()?.openLabel == "Open APRS Map")
                let beacon = try! APRSOutboundPacket.beacon(from: "N0TEST", path: "", latitude: 33.9526, longitude: -84.5499, symbol: "-", comment: "QA")
                transport.emit(source == .kiss ? KISSFrame.data(beacon.ax25) : Array("N0TEST>APRS:!3357.16N/08432.99W>QA\r\n".utf8))
                await wait { input.packetCount == 1 }
                precondition(activity()?.packetActivity?.packetCount == 1 && activity()?.packetActivity?.lastReadFrequency == nil)
                await render("\(source.rawValue)-unknown-frequency")
                let readback = APRSRadioFrequency(hertz: 144_390_000, bandLabel: "Band B", readAt: Date(timeIntervalSince1970: 1_700_000_000))
                input.rememberFrequency(readback, for: port.id)
                precondition(activity()?.packetActivity?.lastReadFrequency == readback && activity()?.audioActivity == nil)
                await render("\(source.rawValue)-last-read-frequency")
                let reconnecting = APRSSerialActivity(receiverName: port.name, source: source, isConnected: false,
                    status: "USB connection lost; reconnecting", packetCount: 1, kenwoodPortID: port.id)
                let display = KenwoodDeskActivity.current(portID: port.id, digital: [], aprs: reconnecting, uses: [])!
                precondition(display.phase == "Connecting" && !display.connected && display.packetActivity?.packetCount == 1)
                await input.stopAndWait()
                await wait { activity() == nil }
                precondition(transport.lock.withLock { transport.closed } && unchangedSDRs())
                observation.cancel()
            }
            let generic = APRSSerialActivity(receiverName: "Generic TNC", source: .kiss, isConnected: true, status: "Connected", packetCount: 2)
            precondition(KenwoodDeskActivity.current(portID: port.id, digital: [], aprs: generic, uses: []) == nil)
            var otherRadio = generic; otherRadio.kenwoodPortID = "another-kenwood"
            precondition(KenwoodDeskActivity.current(portID: port.id, digital: [], aprs: otherRadio, uses: []) == nil)
            let useID = UUID()
            KenwoodUseMonitor.shared.begin(id: useID, portID: port.id, owner: .gnss)
            KenwoodUseMonitor.shared.update(useID, phase: .connected)
            precondition(activity()?.title == "GNSS Lab" && activity()?.windowID == "gps-lab" && activity()?.connected == true)
            KenwoodUseMonitor.shared.update(useID, phase: .stopping)
            precondition(activity()?.phase == "Stopping" && activity()?.connected == false)
            KenwoodUseMonitor.shared.end(useID)
            precondition(activity() == nil && !desk.busy && unchangedSDRs())
            session.restoreAfterExternalReceiver("GNSS Lab"); session.restoreAfterExternalReceiver("ACARS Inbox")
            print("PASS: Kenwood Aviation-to-APRS/KISS desk activity, live packet counts, quiet/reconnecting/stop states, historical/unknown frequency, GNSS ownership, unrelated TNC isolation and four complete desk renders; SDR GNSS/ACARS untouched")
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
