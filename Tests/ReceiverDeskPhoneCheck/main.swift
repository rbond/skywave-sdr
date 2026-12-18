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
    var starts = 0
    var stops = 0
    var scanMuted = false
    var frame = 0
    var audioEpoch: Int?
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { starts += 1; deviceID = device; self.frequency = frequency; running = true }
    func stop() { stops += 1; running = false }
    func tune(_ frequency: UInt32) { tune(frequency, mode: nil) }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) { epoch += 1; self.frequency = frequency; if let mode { self.mode = mode } }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); return epoch }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func setMode(_ mode: ReceiverMode) { self.mode = mode }
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) { scanMuted = value }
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

@MainActor private func dial(_ view: NSView) -> String? {
    guard !view.isHidden else { return nil }
    if let field = view as? NSTextField, field.isEditable, field.isEnabled, Double(field.stringValue) != nil {
        return field.stringValue
    }
    for child in view.subviews {
        if let value = dial(child) { return value }
    }
    return nil
}

@MainActor private func waitFor(_ label: String, _ ready: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(4)
    repeat {
        try? await Task.sleep(for: .milliseconds(50))
        if ready() { return }
    } while ContinuousClock.now < deadline
    preconditionFailure(label)
}

// Start tracking on the selected SDRplay, not on a spare. The picker must make
// the RTL editable without reassigning the 1090 MHz receiver to the Desk.
@MainActor private func checkAircraftDesk(previousPlayback: Bool, closeDuringTracking: Bool) async {
    let rtl = RadioDevice(id: 0, name: "RTL-SDR Blog V4", identity: "desk-rtl")
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro", family: .sdrplay, identity: "desk-rsp")
    let suite = "AircraftDesk-\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    prefs.set(true, forKey: "HasOpenedReceiverSetup")
    prefs.set("studio", forKey: "ReceiverDeskLayout")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
    var radios = [BannerRadio]()
    func makeRadio() -> BannerRadio {
        let radio = BannerRadio()
        radio.devices = [rtl, rsp]
        radios.append(radio)
        return radio
    }
    let session = RadioSession(radio: makeRadio(), preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
        transmissionFolder: root.appendingPathComponent("clips"), backgroundRadio: makeRadio(),
        independentRadioFactory: { _ in makeRadio() })
    session.updateReceiverSelection([rtl, rsp])
    session.selectReceiver(rsp.id)
    var selection = ReceiverDeskSelection(receiverID: rsp.id)
    let kenwood = KenwoodDeskModel(discover: { [] }, audioDevices: { [] }, permission: { false }, monitorAudio: false)
    let fleet = DiscoveryFleet(root: root.appendingPathComponent("discovery"), preferences: prefs,
                               journal: SignalJournalStore(folder: root.appendingPathComponent("journal")))
    let alerts = SpaceWeatherAlerts()
    @MainActor func desk() -> some View {
        ReceiverView(session: session, spaceWeatherAlerts: alerts, kenwood: kenwood, usesKenwood: false,
                     receiverSelector: AnyView(Text("Receiver test")), inspectedReceiverID: selection.device(in: session)?.id,
                     fleet: fleet)
            .defaultAppStorage(prefs)
    }
    let host = NSHostingView(rootView: desk())
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 940), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    if previousPlayback { session.listen(146_520_000, mode: .amateurFM) }
    await waitFor("No initial SDRplay controls") { dial(host) == (previousPlayback ? "146.520" : "94.900") }
    session.startAircraftTracking(receiverID: rsp.id, antenna: .b)
    await waitFor("ADS-B did not start on the SDRplay") {
        session.assignedReceiver(for: .aircraft) == rsp && session.snapshot(for: .aircraft).receiving &&
            session.snapshot(for: .aircraft).mode == .adsb && dial(host) == nil
    }
    let aircraft = radios.first { $0.deviceID == rsp.id && $0.running && $0.mode == .adsb }!
    let before = (aircraft.starts, aircraft.stops, aircraft.epoch)
    @MainActor func verifyAircraft() {
        precondition(session.assignedReceiver(for: .aircraft) == rsp && session.phoneReceiverIssue(rsp) != nil)
        precondition(session.snapshot(forReceiver: rsp.id)?.mode == .adsb && !session.deskOwnsPlayback(rsp))
        precondition(aircraft.running && aircraft.scanMuted && aircraft.frequency == 1_090_000_000 &&
                     (aircraft.starts, aircraft.stops, aircraft.epoch) == before, "Desk disturbed aircraft monitoring")
    }
    precondition(selection.select(rtl.id, in: session))
    host.rootView = desk()
    precondition(session.selectedDevice == rtl.id && session.listeningReceiver == rtl && !session.listeningBusy,
                 "Free RTL-SDR was left in inspection mode while the SDRplay tracked aircraft")
    await waitFor("Idle RTL-SDR has no editable Studio dial") { dial(host) == "94.900" }
    session.listen(101_100_000, mode: .broadcastFM)
    await waitFor("Studio RTL-SDR did not start") { dial(host) == "101.100" }
    let playback = session.radio as! BannerRadio
    precondition(playback !== aircraft && playback.deviceID == rtl.id && playback.running && !playback.scanMuted)
    verifyAircraft()

    precondition(selection.select(rsp.id, in: session))
    host.rootView = desk()
    await waitFor("Busy SDRplay should be read only") { dial(host) == nil }
    precondition(playback.running && playback.frequency == 101_100_000)
    verifyAircraft()
    prefs.set("classic", forKey: "ReceiverDeskLayout")
    precondition(selection.select(rtl.id, in: session))
    host.rootView = desk()
    await waitFor("Classic lost the RTL-SDR controls") { dial(host) == "101.100" }
    session.listen(99_500_000, mode: .broadcastFM)
    await waitFor("Retuning the RTL-SDR failed") { dial(host) == "99.500" }
    precondition(playback.frequency == 99_500_000 && playback.starts == 1 && playback.stops == 0)
    verifyAircraft()

    if closeDuringTracking {
        window.contentView = nil; window.close()
        await waitFor("Closing the Desk did not end RTL-SDR playback") { !playback.running }
        verifyAircraft()
    }
    session.stopAircraftTracking()
    await waitFor("Aircraft monitoring did not stop") { session.assignedReceiver(for: .aircraft) == nil }
    let restore = previousPlayback && !closeDuringTracking
    precondition(session.deskOwnsPlayback(rsp) == restore, "Unexpected SDRplay Desk ownership after tracking")
    if restore {
        precondition(session.snapshot(forReceiver: rsp.id)?.tunedFrequency == 146_520_000 &&
                     session.snapshot(forReceiver: rsp.id)?.mode == .amateurFM &&
                     session.snapshot(forReceiver: rsp.id)?.receiving == true)
    } else {
        precondition(!radios.contains { $0.deviceID == rsp.id && $0.running }, "Unrequested SDRplay playback")
    }
    if !closeDuringTracking {
        precondition(session.selectedDevice == rtl.id && playback.running && playback.frequency == 99_500_000 &&
                     playback.starts == 1 && playback.stops == 0, "Stopping aircraft monitoring changed RTL-SDR playback")
        window.contentView = nil; window.close()
        await waitFor("Desk playback leaked after close") { radios.allSatisfy { !$0.running } }
    }
    print("PASS SDRplay ADS-B + editable RTL-SDR in Studio and Classic, prior playback \(previousPlayback), early close \(closeDuringTracking)")
}

// The reservation exists before the first asynchronous ADS-B tune. Neither
// a fresh engine nor a phone's existing engine may be confused with the owner.
@MainActor private func checkAircraftStartup(sharingPhone: Bool) async {
    let rtl = RadioDevice(id: 0, name: "RTL-SDR", identity: "startup-rtl")
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay", family: .sdrplay, identity: "startup-rsp")
    let suite = "AircraftStartup-\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
    let aircraft = BannerRadio()
    aircraft.devices = [rtl, rsp]
    let session = RadioSession(radio: aircraft, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
        transmissionFolder: root.appendingPathComponent("clips"), backgroundRadio: BannerRadio(),
        independentRadioFactory: { _ in
            let receiver = BannerRadio()
            receiver.devices = [rtl, rsp]
            return receiver
        })
    session.updateReceiverSelection(aircraft.devices)
    session.selectReceiver(rsp.id)
    session.receiverDeskOpened()
    let owner = UUID()
    if sharingPhone {
        let route = try! session.acquirePhoneReceiver(rtl, owner: owner)
        route.radio.tune(101_100_000, mode: .broadcastFM)
        route.radio.start(device: rtl.id, frequency: 101_100_000)
    }
    session.startAircraftTracking(receiverID: rsp.id)
    precondition(!aircraft.running && session.listeningBusy)
    session.selectReceiver(rtl.id)
    precondition(session.selectedDevice == rtl.id && !session.listeningBusy)
    let desk = session.radio as! BannerRadio
    precondition(desk !== aircraft && session.phoneSharesDesk == sharingPhone)
    if !sharingPhone { session.listen(101_100_000) }
    await waitFor("Startup switched the wrong tuner") {
        aircraft.running && aircraft.mode == .adsb && session.assignedReceiver(for: .aircraft) == rsp
    }
    precondition(desk.running && desk.frequency == 101_100_000 && desk.starts == 1 && desk.stops == 0)
    precondition(!session.selectDeskReceiver(rsp.id) && session.selectedDevice == rtl.id)
    session.receiverDeskClosed()
    precondition(desk.running == sharingPhone && aircraft.running)
    session.stopAircraftTracking()
    await waitFor("ADS-B did not release its engine") { !session.scanning }
    precondition(!aircraft.running && desk.running == sharingPhone)
    if sharingPhone {
        session.releasePhoneReceiver(owner: owner)
        await waitFor("Phone receiver leaked") { !desk.running && session.phoneReceiverSessions.isEmpty }
    }
    print("PASS switched before first ADS-B sample, phone stream \(sharingPhone)")
}

@_cdecl("receiver_desk_phone_check_main")
func receiverDeskPhoneCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            if CommandLine.arguments.contains("--aircraft-desk") {
                await checkAircraftDesk(previousPlayback: false, closeDuringTracking: false)
                await checkAircraftDesk(previousPlayback: true, closeDuringTracking: false)
                await checkAircraftDesk(previousPlayback: true, closeDuringTracking: true)
                await checkAircraftStartup(sharingPhone: false)
                await checkAircraftStartup(sharingPhone: true)
                finished = true
                return
            }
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
