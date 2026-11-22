import AppKit
import SwiftUI
@testable import SkywaveSDR

// Link against the Debug app's object-file list with entry point
// _receiver_desk_phone_check_main. No physical radios or visible windows are used.
private final class BannerRadio: ScanRadio, @unchecked Sendable {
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


@_cdecl("receiver_desk_phone_check_main")
func receiverDeskPhoneCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            try! FileManager.default.createDirectory(atPath: ".build/phone-banner-layout", withIntermediateDirectories: true)
            let rtl = RadioDevice(id: 0, name: "RTL-SDR Blog V4", identity: "banner-rtl")
            let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro", family: .sdrplay, identity: "banner-rsp")
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneBanner-\(UUID())")
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let radio = BannerRadio(); radio.devices = [rtl,rsp]
            let suite = "PhoneBanner-\(UUID())"
            let preferences = UserDefaults(suiteName: suite)!
            defer { preferences.removePersistentDomain(forName: suite) }
            let session = RadioSession(radio: radio, preferences: preferences, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"), transmissionFolder: folder.appendingPathComponent("clips"), independentRadioFactory: { _ in
                let result = BannerRadio(); result.devices = [rtl,rsp]; return result
            })
            session.updateReceiverSelection([rtl,rsp]); session.selectReceiver(rsp.id)
            session.listen(146_520_000, mode: .amateurFM)
            let phone = UUID()
            let route = try! session.acquirePhoneReceiver(rtl, owner: phone)
            route.radio.tune(101_100_000, mode: .broadcastFM); route.radio.start(device: rtl.id, frequency: 101_100_000)
            session.phoneReceiverAudiences = ["sdr:banner-rtl": [.init(id: phone, name: "Bob’s iPhone", streaming: true, bytesPerSecond: 128_000)]]
            session.updateUSBAPRSActivity(.init(receiverName: "TH-D74", source: .kiss, isConnected: true, status: "Receiving APRS packets over USB.", packetCount: 7))
            let desk = KenwoodDeskModel(discover: { [] }, audioDevices: { [] })
            let previousSetup = UserDefaults.standard.object(forKey: "HasOpenedReceiverSetup")
            defer {
                if let previousSetup { UserDefaults.standard.set(previousSetup, forKey: "HasOpenedReceiverSetup") }
                else { UserDefaults.standard.removeObject(forKey: "HasOpenedReceiverSetup") }
            }
            UserDefaults.standard.set(true, forKey: "HasOpenedReceiverSetup")
            let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: desk, usesKenwood: false, receiverSelector: AnyView(Text("Receiver test")))
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x:0,y:0,width:1320,height:940), styleMask: [.titled], backing: .buffered, defer:false)
            window.isReleasedWhenClosed = false; window.contentView = host
            try? await Task.sleep(for: .milliseconds(500))
            host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/phone-banner-layout/desk.png"))
            precondition(session.selectedDevice == rsp.id && session.phoneReceiverActivities.count == 1 && session.usbAPRSActivity?.packetCount == 7)
            @MainActor func fields(_ view: NSView) -> [String] {
                (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap(fields)
            }
            let before = fields(host)
            precondition(before.contains("146.520"), "Desk frequency did not follow Mac receiver")
            precondition(session.deskReceiverActivity?.device == rsp && session.deskReceiverActivity?.frequency == 146_520_000)
            host.rootView = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: desk,
                usesKenwood: false, receiverSelector: AnyView(Text("Viewing RTL-SDR")), inspectedReceiverID: rtl.id)
            try? await Task.sleep(for: .milliseconds(200))
            precondition(session.selectedDevice == rsp.id && radio.running && radio.frequency == 146_520_000)
            precondition(session.deskReceiverActivity?.device == rsp && session.deskReceiverActivity?.receiving == true)
            precondition(session.phoneReceiverActivities.count == 1 && session.usbAPRSActivity?.packetCount == 7)
            host.layoutSubtreeIfNeeded()
            let inspectingBitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: inspectingBitmap)
            try! inspectingBitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/phone-banner-layout/inspecting-phone.png"))
            host.rootView = view
            radio.stop()
            session.selectReceiver(rtl.id)
            try? await Task.sleep(for: .milliseconds(500))
            let adopted = fields(host)
            precondition(adopted.contains("101.100") && !adopted.contains("146.520"), "Phone engine adoption left stale tuning text")
            host.layoutSubtreeIfNeeded()
            let adoptedBitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: adoptedBitmap)
            try! adoptedBitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/phone-banner-layout/adopted.png"))
            route.radio.tune(99_500_000, mode: .broadcastFM)
            try? await Task.sleep(for: .milliseconds(200))
            precondition(fields(host).contains("99.500"), "Live shared tuning did not update the desk field")
            session.muted = true
            precondition(session.deskReceiverActivity?.muted == true)
            session.muted = false; session.volume = 0
            precondition(session.deskReceiverActivity?.muted == true)
            route.radio.stop()
            precondition(session.deskReceiverActivity == nil, "Stopped Mac audio left an activity row")
            window.contentView = nil; window.close()
            print("PASS: production Receiver Desk preserves Mac SDRplay + phone RTL + APRS rows when viewing RTL, follows shared tuning, and clears stopped Mac playback")
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
