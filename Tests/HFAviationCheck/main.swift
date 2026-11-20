import AppKit
import SwiftUI
@testable import SkywaveSDR

private final class HFRadio: ScanRadio, @unchecked Sendable {
    var devices: [RadioDevice] = []
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    var deviceID: UInt32?
    var epoch = 0
    var frame = 0
    var gain: ReceiverGainSettings?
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
    func setServiceGain(_ gain: ReceiverGainSettings?) { self.gain = gain }
    func snapshot() -> RadioSnapshot {
        frame += 1
        return RadioSnapshot(devices: devices, status: running ? "Receiving" : "Stopped", running: running,
            spectrum: running ? (0..<512).map { -85 + 12 * sin(Float($0) * 0.1) } : [], frame: frame,
            tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, tunerOffset: mode.tunerOffset,
            deskGainDevice: deviceID, receiverGain: gain)
    }
}

@_cdecl("hf_aviation_check_main")
func hfAviationCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            let directory = try! HFAviationDirectory.load()
            precondition(directory.regions.count == 15 && Set(directory.regions.map(\.id)).count == 15)
            precondition(directory.groups.flatMap(\.frequenciesKHz).count == 279)
            precondition(directory.sources.allSatisfy { $0.url.scheme == "https" })
            for region in directory.regions {
                precondition(!directory.channels(region: region.id, service: .voice).isEmpty)
                precondition(directory.channels(region: region.id).allSatisfy { $0.frequency.isMultiple(of: 1_000) })
                let point = HFAviationRegionMap.point(latitude: region.latitude, longitude: region.longitude, size: CGSize(width: 320, height: 330))
                precondition((20...300).contains(point.x) && (28...294).contains(point.y), "A region was cropped out of the world overview")
            }
            let familyB = directory.channels(region: "NAT", service: .voice, network: "NAT B")
            precondition(familyB.map(\.frequency) == [2_899_000, 5_616_000, 8_864_000, 13_291_000])
            precondition(familyB.allSatisfy { $0.group.station == "Gander Radio" && !$0.group.allocation })
            precondition(directory.channels(region: "NAT", service: .volmet).allSatisfy { $0.group.service == .volmet })
            precondition(directory.channels(region: "NAT", query: "  8864  ").count == 2)
            precondition(directory.channels(region: "NAT", query: "  8864  ").allSatisfy { $0.frequency == 8_864_000 })
            precondition(directory.channels(region: "UNKNOWN").isEmpty && directory.channels(region: "NAT", network: "UNKNOWN").isEmpty)
            precondition(directory.channels(region: "SP", service: .volmet).map(\.frequency) == [6_679_000, 8_828_000, 13_282_000])
            precondition(directory.channels(region: "CWP", service: .volmet).allSatisfy { $0.group.sourceID == "hongkong" })
            precondition(ReceiverMode.aviationHF.sideband == .upper && ReceiverMode.aviationHF.defaultDeskBandwidth(at: 8_864_000) == 2_700)
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("HFQA-\(UUID())")
            try! FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temp) }
            var corrupt = try! JSONSerialization.jsonObject(with: Data(contentsOf: Bundle.main.url(forResource: "HFAviationChannels", withExtension: "json")!)) as! [String: Any]
            var groups = corrupt["groups"] as! [[String: Any]]
            groups[0]["frequenciesKHz"] = [UInt32.max]
            corrupt["groups"] = groups
            let bad = temp.appendingPathComponent("bad.json")
            try! JSONSerialization.data(withJSONObject: corrupt).write(to: bad)
            do { _ = try HFAviationDirectory.load(url: bad); preconditionFailure("Corrupt frequency could be tuned") } catch {}
            print("PASS: official-source catalog, 15 regions, 279 listings, exact NAT B/Pacific VOLMET channels, service/network/search filters, USB mode and corrupt-data rejection")

            @MainActor func wait(_ condition: () -> Bool) async {
                for _ in 0..<500 { if condition() { return }; try? await Task.sleep(for: .milliseconds(10)) }
                preconditionFailure("HF ownership did not settle")
            }
            let rtl = RadioDevice(id: 0, name: "RTL-SDR Blog V4 QA"), rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay QA", family: .sdrplay)
            var checked = 0
            for target in [rtl, rsp] {
                let other = target == rtl ? rsp : rtl
                for main in [rtl, rsp] {
                    for hfFirst in [false, true] {
                        let radio = HFRadio(), spare = HFRadio()
                        radio.devices = [rtl, rsp]; spare.devices = radio.devices
                        let prefs = UserDefaults(suiteName: "HFAviationQA-\(UUID())")!
                        let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: temp.appendingPathComponent("\(UUID()).sqlite"),
                            transmissionFolder: temp.appendingPathComponent("clips-\(UUID())"), backgroundRadio: spare)
                        session.updateReceiverSelection(radio.devices); session.selectReceiver(main.id)
                        let gain = ReceiverGainSettings(rtlManualGain: 280, rspLNA: 2, rspAutomaticIF: false, rspIFReduction: 45)
                        session.setHFAviationGain(gain, for: target)
                        @MainActor func startHF() { precondition(session.startHFAviation(frequency: 8_864_000, station: "Gander Radio", receiverID: target.id, antenna: .a)) }
                        @MainActor func startAPRS() { precondition(session.startAPRSListening(receiverID: other.id, antenna: .a) { _, _ in }) }
                        if hfFirst { startHF(); startAPRS() } else { startAPRS(); startHF() }
                        await wait { radio.running && spare.running }
                        precondition(session.assignedReceiver(for: .hfAviation) == target && session.assignedReceiver(for: .aprs) == other)
                        precondition(session.snapshot(for: .hfAviation).mode == .aviationHF && session.snapshot(for: .hfAviation).tunedFrequency == 8_864_000)
                        let hfRadio = target == main ? radio : spare, otherRadio = target == main ? spare : radio
                        precondition(hfRadio.gain == gain)
                        let otherEpoch = otherRadio.epoch, otherGain = otherRadio.gain
                        session.setHFAviationGain(ReceiverGainSettings(rtlManualGain: 100), for: other)
                        precondition(otherRadio.epoch == otherEpoch && otherRadio.gain == otherGain)
                        precondition(!session.startHFAviation(frequency: 136_000_000, station: "Invalid", receiverID: target.id, antenna: .a))
                        precondition(hfRadio.frequency == 8_864_000 && otherRadio.epoch == otherEpoch)
                        await session.stopHFAviationAndWait()
                        precondition(otherRadio.running && otherRadio.epoch == otherEpoch && session.assignedReceiver(for: .aprs) == other)
                        precondition(hfRadio.gain == nil)
                        precondition(session.startHFAviation(frequency: 13_291_000, station: "Gander Radio", receiverID: target.id, antenna: .a))
                        await wait { hfRadio.frequency == 13_291_000 }
                        if hfFirst {
                            session.stopAPRSListening(); await wait { session.assignedReceiver(for: .aprs) == nil }
                            precondition(hfRadio.running && hfRadio.frequency == 13_291_000)
                            await session.stopHFAviationAndWait()
                        } else {
                            await session.stopHFAviationAndWait(); precondition(otherRadio.running)
                            session.stopAPRSListening(); await wait { !session.scanning }
                        }
                        precondition(!session.scanning && radio.frequency == 94_900_000 && spare.frequency == 94_900_000)
                        checked += 1
                    }
                }
            }
            print("PASS: \(checked) HF/APRS receiver and desk assignments, both startup/stop orders, live gains, cross-owner gain isolation, retuning, range rejection and restoration")

            let radio = HFRadio(), spare = HFRadio(); radio.devices = [rtl, rsp]; spare.devices = radio.devices
            let session = RadioSession(radio: radio, preferences: UserDefaults(suiteName: "HFRender-\(UUID())")!, pinDatabaseURL: temp.appendingPathComponent("render.sqlite"), transmissionFolder: temp.appendingPathComponent("render-clips"), backgroundRadio: spare)
            session.updateReceiverSelection(radio.devices)
            UserDefaults.standard.set("NAT", forKey: "HFAviationRegion")
            UserDefaults.standard.set("", forKey: "HFAviationService")
            UserDefaults.standard.set(DigitalReceiverSource.sdr.rawValue, forKey: "HFAviationSource")
            let host = NSHostingView(rootView: HFAviationView(session: session))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 1020), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            if CommandLine.arguments.contains("--interactive") {
                window.title = "HF Aviation QA · Simulated Receivers"
                let bar = NSMenu(), appItem = NSMenuItem(), appMenu = NSMenu()
                appMenu.addItem(withTitle: "Quit HF Aviation QA", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
                appItem.submenu = appMenu; bar.addItem(appItem); NSApp.mainMenu = bar
                NSApp.setActivationPolicy(.regular)
                window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate()
            }
            try? await Task.sleep(for: .seconds(2))
            host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/hf-aviation-sources/window.png"))
            precondition(!radio.running && !spare.running && radio.epoch == 0 && spare.epoch == 0 && !session.scanning)
            if CommandLine.arguments.contains("--interactive") {
                print("READY: interactive HF Aviation QA uses simulated SDRs only")
                return
            }
            window.contentView = nil; window.close()
            print("PASS: complete HF Aviation window rendered; opening and browsing initialization opened no radio")
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
