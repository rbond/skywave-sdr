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
            let acars = await session.releaseForExternalReceiver(AviationDataMode.datalink.name, receiverID: rtl.id, frequency: 136_975_000)
            precondition(gnss && acars)
            session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [1_575_420_000], detail: "GNSS receiving", sampleRate: 2_048_000,
                signal: ReceiverSignalPreview(bins: (0..<512).map { -90 + 15 * sin(Float($0) * 0.07) }, frame: 1, sampleRate: 2_048_000), sharesSignal: true,
                gain: ReceiverGainSettings(rspLNA: 3, rspAutomaticIF: false, rspIFReduction: 45), antenna: .b, biasT: true), for: "GNSS Lab")
            session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [136_975_000], detail: "Aircraft data receiving", sampleRate: 2_000_000,
                signal: ReceiverSignalPreview(bins: (0..<512).map { -80 + 20 * sin(Float($0) * 0.1) }, frame: 1, sampleRate: 2_000_000), sharesSignal: true,
                gain: ReceiverGainSettings(rtlManualGain: 395)), for: AviationDataMode.datalink.name)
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
            @MainActor func render(_ name: String, inspectedReceiverID: UInt32? = nil, expectedPhase: String = "Connected") async {
                let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: desk,
                                        usesKenwood: inspectedReceiverID == nil, receiverSelector: AnyView(Text(inspectedReceiverID == rtl.id ? rtl.name : inspectedReceiverID == rsp.id ? rsp.name : "Kenwood TH-D74")),
                                        inspectedReceiverID: inspectedReceiverID)
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 940), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host
                try? await Task.sleep(for: .milliseconds(350))
                host.layoutSubtreeIfNeeded()
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/kenwood-desk-activity-check/\(name).png"))
                precondition(!desk.busy && !desk.listening && unchangedSDRs())
                precondition(radio.epoch == 0 && spare.epoch == 0 && activity()?.phase == expectedPhase)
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
                    precondition(writable); return transport
                }, verify: { _, inputSource in
                    let band: KenwoodBand = inputSource == .kiss ? .a : .b
                    return KenwoodSettings(model: "TH-D74", firmware: "1.10", mode: inputSource == .kiss ? .kiss : .aprs,
                        band: band, speed: .baud1200, bands: [band: KenwoodBandSettings(frequency: 144_390_000, memoryMode: 0, modulation: 0)],
                        beaconControl: 0, kissOnUSB: inputSource == .kiss)
                })
                let observation = input.$activity.sink { session.updateUSBAPRSActivity($0) }
                input.refreshPorts()
                input.start(portID: port.id, source: source, baud: 9_600) { _ in }
                await wait { input.isConnected }
                precondition(activity()?.phase == "Connected" && activity()?.connected == true && activity()?.packetActivity?.packetCount == 0)
                let verified = input.packetConnection!
                precondition(verified.band == (source == .kiss ? .a : .b) && activity()?.title.contains(verified.band.label) == true)
                let useBefore = KenwoodUseMonitor.shared.use(for: port.id)!.id
                for owner in [KenwoodDigitalOwner.ais, .digitalModes, .wspr, .noaaWeather, .aviationWeather, .hfAviation] {
                    let blocked = KenwoodDigitalInput(model: desk)
                    blocked.start(session: session, owner: owner, mode: "Blocked", frequency: 161_975_000,
                        portID: port.id, audioID: "qa", receiveMode: .fm, output: .detect) { _, _ in preconditionFailure("A busy Kenwood produced another capture") }
                    precondition(!blocked.active && blocked.status.contains("in use"))
                }
                let audioDevice = KenwoodAudioDevice(id: "blocked-audio", name: "QA", sampleRate: 48_000)
                let blockedDesk = KenwoodDeskModel(discover: { [port] }, audioDevices: { [audioDevice] },
                    connect: { _, _ in preconditionFailure("Busy desk opened USB") }, permission: { preconditionFailure("Busy desk requested audio capture") })
                await blockedDesk.start(portID: port.id, audioID: audioDevice.id)
                precondition(!blockedDesk.busy && blockedDesk.status.contains("in use"))
                let blockedBeaconGPS = KenwoodGPSModel()
                let beaconFix = await blockedBeaconGPS.read(portID: port.id, baud: 9_600)
                precondition(beaconFix == nil && blockedBeaconGPS.status.contains("in use"))
                let blockedGPS = GPSSignalReceiver()
                blockedGPS.startKenwood(portID: port.id, discover: { [port] }, connect: { _, _ in preconditionFailure("Busy Kenwood GPS opened USB") })
                precondition(!blockedGPS.busy && blockedGPS.status.contains("in use"))
                let blockedSetup = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in preconditionFailure("Busy settings opened USB") })
                let blockedSettings = await blockedSetup.execute(portID: port.id, baud: 9_600, apply: false)
                precondition(blockedSettings == nil && !blockedSetup.isBusy)
                let otherInput = APRSSerialInput(discover: { [port] }, connect: { _, _, _ in preconditionFailure("Busy APRS opened USB twice") })
                otherInput.refreshPorts(); otherInput.start(portID: port.id, source: .kiss, baud: 9_600) { _ in }
                precondition(!otherInput.isRunning && otherInput.status.contains("in use"))
                precondition(KenwoodUseMonitor.shared.use(for: port.id)?.id == useBefore && unchangedSDRs())

                precondition(activity()?.audioActivity == nil && activity()?.windowID == "kenwood-aprs" && activity()?.openLabel == "Open APRS Map")
                let beacon = try! APRSOutboundPacket.beacon(from: "N0TEST", path: "", latitude: 33.9526, longitude: -84.5499, symbol: "-", comment: "QA")
                transport.emit(source == .kiss ? KISSFrame.data(beacon.ax25) : Array("N0TEST>APRS:!3357.16N/08432.99W>QA\r\n".utf8))
                await wait { input.packetCount == 1 }
                precondition(activity()?.packetActivity?.packetCount == 1 && activity()?.packetActivity?.lastReadFrequency == nil)
                await render("\(source.rawValue)-verified-packet-band")
                var selection = ReceiverDeskSelection()
                for receiver in [rsp, rtl, rsp, rtl] {
                    precondition(selection.select(receiver.id, in: session))
                    precondition(selection.device(in: session) == receiver && session.selectedDevice == rsp.id)
                    precondition(unchangedSDRs() && input.isConnected && input.packetCount == 1)
                }
                precondition(!selection.select(UInt32.max, in: session) && selection.device(in: session) == rtl)
                session.selectReceiver(rtl.id)
                precondition(session.selectedDevice == rsp.id, "Viewing another SDR removed the allocation safety guard")
                await render("\(source.rawValue)-rtl-aircraft-data", inspectedReceiverID: rtl.id)
                await render("\(source.rawValue)-sdrplay-gnss", inspectedReceiverID: rsp.id)

                let readback = APRSRadioFrequency(hertz: 145_000_000, bandLabel: "Other band", readAt: Date(timeIntervalSince1970: 1_700_000_000))
                input.rememberFrequency(readback, for: port.id)
                precondition(activity()?.packetActivity?.lastReadFrequency == readback && activity()?.audioActivity == nil)
                precondition(activity()?.packetActivity?.packetConnection == verified)
                await render("\(source.rawValue)-verified-over-historical-frequency")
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
            KenwoodUseMonitor.shared.setDetail(useID, "Kenwood USB GPS connected · waiting for a current fix.")
            precondition(activity()?.status.contains("waiting for a current fix") == true && activity()?.audioActivity == nil)
            await render("usb-gps-waiting", inspectedReceiverID: rtl.id)
            KenwoodUseMonitor.shared.update(useID, phase: .receiving)
            KenwoodUseMonitor.shared.setDetail(useID, "Kenwood USB GPS position received · 12 NMEA sentences · 8 satellites reported.")
            await render("usb-gps-receiving", inspectedReceiverID: rsp.id, expectedPhase: "Receiving")
            await render("usb-gps-selected-desk", expectedPhase: "Receiving")
            KenwoodUseMonitor.shared.update(useID, phase: .stopping)
            precondition(activity()?.phase == "Stopping" && activity()?.connected == false)
            KenwoodUseMonitor.shared.setDetail(useID, "Stopping Kenwood GPS and restoring its original settings…")
            await render("usb-gps-restoring", inspectedReceiverID: rtl.id, expectedPhase: "Stopping")
            KenwoodUseMonitor.shared.end(useID)
            precondition(activity() == nil && !desk.busy && unchangedSDRs())
            let bluetoothGPSUse = UUID()
            var stoppedGPSFromBanner = false
            precondition(KenwoodUseMonitor.shared.begin(id: bluetoothGPSUse, portID: "kenwood-bluetooth-gps:\(UUID())", owner: .bluetoothGNSS,
                stop: { stoppedGPSFromBanner = true }))
            KenwoodUseMonitor.shared.update(bluetoothGPSUse, phase: .receiving)
            KenwoodUseMonitor.shared.setDetail(bluetoothGPSUse, "Kenwood Bluetooth GPS position received · 20 NMEA sentences.")
            precondition(activity()?.windowID == "gps-lab" && activity()?.status.contains("Bluetooth GPS position received") == true,
                         "Saved USB port hid the Bluetooth GNSS owner")
            precondition(activity()?.isGPS == true && activity()?.usesBluetooth == true)
            await render("bluetooth-gps-from-saved-usb", inspectedReceiverID: rtl.id, expectedPhase: "Receiving")
            await render("bluetooth-gps-selected-desk", expectedPhase: "Receiving")
            KenwoodUseMonitor.shared.stop(bluetoothGPSUse)
            precondition(stoppedGPSFromBanner)
            KenwoodUseMonitor.shared.update(bluetoothGPSUse, phase: .stopping)
            await render("bluetooth-gps-closing", inspectedReceiverID: rsp.id, expectedPhase: "Stopping")
            KenwoodUseMonitor.shared.end(bluetoothGPSUse)
            precondition(activity() == nil && unchangedSDRs())
            let phoneUse = UUID()
            var stoppedFromBanner = false
            KenwoodUseMonitor.shared.begin(id: phoneUse, portID: port.id, owner: .iPhoneRemote,
                stop: { stoppedFromBanner = true })
            KenwoodUseMonitor.shared.setListeningState(phoneUse,
                .init(frequency: 145_520_000, mode: 0, memoryMode: 0, squelch: 1, band: .a))
            KenwoodUseMonitor.shared.update(phoneUse, phase: .receiving)
            session.phoneReceiverAudiences["kenwood:\(port.id)"] = [.init(id: UUID(), name: "QA iPhone", streaming: false)]
            precondition(KenwoodUseMonitor.shared.phoneAudioUses.count == 1)
            await render("phone-kenwood-selected-on-rtl", inspectedReceiverID: rtl.id, expectedPhase: "Receiving")
            await render("phone-kenwood-selected-on-sdrplay", inspectedReceiverID: rsp.id, expectedPhase: "Receiving")
            KenwoodUseMonitor.shared.stop(phoneUse)
            precondition(stoppedFromBanner)
            KenwoodUseMonitor.shared.update(phoneUse, phase: .stopping)
            await render("phone-kenwood-restoring", inspectedReceiverID: rtl.id, expectedPhase: "Stopping")
            KenwoodUseMonitor.shared.end(phoneUse)
            session.phoneReceiverAudiences = [:]
            precondition(KenwoodUseMonitor.shared.phoneAudioUses.isEmpty && unchangedSDRs())
            session.restoreAfterExternalReceiver("GNSS Lab"); session.restoreAfterExternalReceiver(AviationDataMode.datalink.name)
            var idleSelection = ReceiverDeskSelection()
            precondition(idleSelection.select(rtl.id, in: session) && session.selectedDevice == rtl.id)
            precondition(idleSelection.select(rsp.id, in: session) && session.selectedDevice == rsp.id)
            // Native decoder sessions also keep their main/spare assignments during inspection.
            for main in [rtl, rsp] {
                session.selectReceiver(main.id)
                precondition(session.startAPRSListening(receiverID: rtl.id) { _, _ in })
                precondition(session.startFTListening(frequency: 14_074_000, receiverID: rsp.id, antenna: .a) { _, _ in })
                for _ in 0..<200 where radio.audioEpoch == nil || spare.audioEpoch == nil { try? await Task.sleep(for: .milliseconds(10)) }
                let epochs = [radio.epoch, spare.epoch]
                var nativeSelection = ReceiverDeskSelection()
                for target in [rsp, rtl, rsp, rtl] {
                    precondition(nativeSelection.select(target.id, in: session) && nativeSelection.device(in: session) == target)
                    precondition(session.selectedDevice == main.id && [radio.epoch, spare.epoch] == epochs)
                    precondition(session.assignedReceiver(for: .aprs) == rtl && session.assignedReceiver(for: .ftDigital) == rsp)
                    precondition(session.snapshot(forReceiver: target.id)?.tunedFrequency == (target == rtl ? 144_390_000 : 14_074_000))
                }
                session.stopAPRSListening(); session.stopFTListening()
                for _ in 0..<200 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
                precondition(!session.scanning)
            }
            for band in [0, 1] {
                let suite = "ListeningBandRender-\(UUID())"
                let prefs = UserDefaults(suiteName: suite)!
                prefs.set(ReceiverDeskSource.kenwood.rawValue, forKey: "ReceiverDeskSource")
                prefs.set(band, forKey: "KenwoodDeskListeningBand")
                prefs.set(port.id, forKey: "KenwoodDeskPort")
                prefs.set(true, forKey: "HasOpenedReceiverSetup")
                let root = ReceiverDeskHostView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts()).defaultAppStorage(prefs)
                let host = NSHostingView(rootView: root)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 940), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host
                try? await Task.sleep(for: .milliseconds(500)); host.layoutSubtreeIfNeeded()
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/kenwood-desk-activity-check/listening-band-\(band).png"))
                precondition(KenwoodUseMonitor.shared.uses.isEmpty, "Displaying a listening-band picker opened a radio session")
                window.contentView = nil; window.close(); prefs.removePersistentDomain(forName: suite)
            }
            print("PASS: verified A/B packet contexts, historical isolation, ownership, iPhone Kenwood banners while inspecting both SDRs, restoring status/Stop, and production Host listening-band renders; viewing either band opens no radio session")
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
