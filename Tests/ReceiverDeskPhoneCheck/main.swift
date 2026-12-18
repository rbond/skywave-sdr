import AppKit
import SwiftUI
import Vision
@testable import SkywaveSDR

// Link against the Debug app's object-file list with entry point
// _receiver_desk_phone_check_main. No physical radios or visible windows are used.
private final class BannerRadio: ScanRadio, @unchecked Sendable {
    var devices: [RadioDevice] = []
    var discoverDevices: (() -> [RadioDevice])?
    var delayDiscovery = false
    private(set) var pendingDiscovery: [RadioDevice]?
    private var discoveryWaiter: CheckedContinuation<Void, Never>?
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    var deviceID: UInt32?
    var epoch = 0
    var starts = 0
    var stops = 0
    var scanMuted = false
    var wideCaptureEnabled = false
    func setWideCaptureEnabled(_ enabled: Bool) { wideCaptureEnabled = enabled }
    var antenna = ReceiverAntenna.a
    var deskGain = ReceiverGainSettings()
    var deskSuspended = false
    var serviceGain: ReceiverGainSettings?
    var frame = 0
    var audioEpoch: Int?
    func discover() {
        guard let found = discoverDevices?() else { return }
        if delayDiscovery { pendingDiscovery = found } else { devices = found }
    }
    @MainActor func waitUntilDiscoveryFinished() async {
        if pendingDiscovery != nil {
            await withCheckedContinuation { discoveryWaiter = $0 }
        }
    }
    @MainActor func finishDiscovery() {
        devices = pendingDiscovery!
        pendingDiscovery = nil
        delayDiscovery = false
        discoveryWaiter?.resume()
        discoveryWaiter = nil
    }
    func start(device: UInt32, frequency: UInt32) { starts += 1; deviceID = device; self.frequency = frequency; running = true }
    func stop() { stops += 1; running = false }
    func tune(_ frequency: UInt32) { tune(frequency, mode: nil) }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) { epoch += 1; self.frequency = frequency; if let mode { self.mode = mode } }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); return epoch }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func setMode(_ mode: ReceiverMode) { self.mode = mode }
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) { scanMuted = value }
    func setAntenna(_ antenna: ReceiverAntenna) { self.antenna = antenna }
    func setDeskControls(gain: ReceiverGainSettings, bandwidths: [String: Int]) { deskGain = gain }
    func suspendDeskControls(_ suspended: Bool) { deskSuspended = suspended }
    func setServiceGain(_ gain: ReceiverGainSettings?) { serviceGain = gain }
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) { audioEpoch = epoch }
    func clearAudioTap() { audioEpoch = nil }
    func snapshot() -> RadioSnapshot {
        frame += 1
        return RadioSnapshot(devices: devices, status: running ? "Receiving" : "Stopped", running: running,
                             spectrum: running ? [-60, -40, -60] : [], frame: frame,
                             inputRate: mode.radioRate, tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, deskGainDevice: deviceID,
                             receiverGain: serviceGain ?? (deskSuspended ? ReceiverGainSettings() : deskGain),
                             receiverAntenna: antenna)
    }
}

// Let the test window handle the first click without taking keyboard focus.
@MainActor private final class AircraftDeskWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

// Use the same live SDR list as ReceiverDeskHostView's lower-left picker,
// without starting Kenwood or Ferrite hardware discovery in this test.
@MainActor private struct AircraftDeskPicker: View {
    @ObservedObject var session: RadioSession
    let selection: ReceiverDeskSelection
    var body: some View {
        Picker("Listening receiver", selection: .constant(selection.device(in: session)?.id ?? session.selectedDevice)) {
            ForEach(session.availableReceivers) { device in Text(device.name).tag(device.id) }
        }.labelsHidden().frame(width: 150)
    }
}

// SwiftUI checkboxes are drawn directly in the offscreen host. Locate their
// labels in the rendered view and dispatch clicks only to the test window.
@MainActor private func gainControl(_ label: String, in host: NSView) -> CGPoint? {
    host.layoutSubtreeIfNeeded()
    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let request = VNRecognizeTextRequest()
    request.usesLanguageCorrection = false
    request.recognitionLevel = .fast
    try! VNImageRequestHandler(cgImage: bitmap.cgImage!, options: [:]).perform([request])
    for row in request.results ?? [] {
        guard let text = row.topCandidates(1).first, let range = text.string.range(of: label, options: .caseInsensitive),
              text.string.count < label.count + 10 else { continue }
        let box = (try? text.boundingBox(for: range))?.boundingBox ?? row.boundingBox
        return CGPoint(x: box.midX * host.bounds.width, y: (host.isFlipped ? 1 - box.midY : box.midY) * host.bounds.height)
    }
    return nil
}

@MainActor private func click(_ point: CGPoint, in host: NSView) {
    let window = host.window!
    let location = host.convert(point, to: nil)
    let now = ProcessInfo.processInfo.systemUptime
    // Post mouse-up before dispatching mouse-down so AppKit can track the
    // checkbox synchronously. Both events stay inside the test process.
    let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: now,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [], timestamp: now + 0.01,
        windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
    NSApp.postEvent(up, atStart: false)
    window.sendEvent(down)
    if let pending = NSApp.nextEvent(matching: .leftMouseUp, until: Date(timeIntervalSinceNow: 0.05), inMode: .default, dequeue: true) {
        window.sendEvent(pending)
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
    let primary = makeRadio()
    let session = RadioSession(radio: primary, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
        transmissionFolder: root.appendingPathComponent("clips"), backgroundRadio: makeRadio(),
        independentRadioFactory: { _ in
            // A new engine inherits the original inventory, then performs its
            // own USB discovery. The driver may omit a busy SDRplay there.
            let engine = makeRadio()
            engine.devices = primary.snapshot().devices
            engine.discoverDevices = { primary.running && primary.mode == .adsb ? [rtl] : [rtl, rsp] }
            return engine
        })
    session.updateReceiverSelection([rtl, rsp])
    session.selectReceiver(rsp.id)
    let listeningGain = ReceiverGainSettings(rspLNA: 1, rspAutomaticIF: false, rspIFReduction: 35)
    session.setDeskGain(listeningGain)
    precondition(session.aircraftGain(for: rsp) == ReceiverGainSettings())
    var selection = ReceiverDeskSelection(receiverID: rsp.id)
    let kenwood = KenwoodDeskModel(discover: { [] }, audioDevices: { [] }, permission: { false }, monitorAudio: false)
    let fleet = DiscoveryFleet(root: root.appendingPathComponent("discovery"), preferences: prefs,
                               journal: SignalJournalStore(folder: root.appendingPathComponent("journal")))
    let alerts = SpaceWeatherAlerts()
    @MainActor func desk() -> some View {
        let receiver = selection.device(in: session)
        let picker = AircraftDeskPicker(session: session, selection: selection)
        return ReceiverView(session: session, spaceWeatherAlerts: alerts, kenwood: kenwood, usesKenwood: false,
                     receiverSelector: AnyView(picker), compactReceiverSelector: AnyView(picker), inspectedReceiverID: receiver?.id,
                     fleet: fleet)
            .defaultAppStorage(prefs)
    }
    let host = NSHostingView(rootView: desk())
    let window = AircraftDeskWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 940), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.alphaValue = 0
    window.orderBack(nil)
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
        precondition(aircraft.running && aircraft.scanMuted && aircraft.frequency == 1_090_000_000 && aircraft.antenna == .b &&
                     (aircraft.starts, aircraft.stops, aircraft.epoch) == before, "Desk disturbed aircraft monitoring")
        precondition(session.gainSettings(for: rsp) == listeningGain, "Aircraft gain changed the SDRplay listening preset")
        precondition(radios.allSatisfy { $0 === aircraft || $0.serviceGain == nil }, "Gain reached a different radio")
    }
    try? await Task.sleep(for: .milliseconds(300))
    var toggle: CGPoint?
    await waitFor("Studio is missing the active ADS-B gain toggle") {
        toggle = gainControl("Automatic IF gain", in: host)
        return toggle != nil
    }
    click(toggle!, in: host)
    await waitFor("Studio gain control did not enable manual IF on the aircraft radio") {
        aircraft.serviceGain?.rspAutomaticIF == false
    }
    await waitFor("Manual IF slider is missing in Studio") { gainControl("IF gain reduction", in: host) != nil }
    let manual = ReceiverGainSettings(rspLNA: 5, rspAutomaticIF: false, rspIFReduction: 47)
    session.setAircraftGain(manual, for: rsp)
    precondition(aircraft.serviceGain == manual && session.aircraftGain(for: rsp) == manual)
    if !previousPlayback {
        try? await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "aircraft-gain-studio.png"))
    }
    session.setAircraftGain(.init(rspLNA: 6), for: rsp)
    session.setAircraftGain(.init(rspIFReduction: 19), for: rsp)
    session.setAircraftGain(.init(rtlManualGain: 125), for: rsp)
    session.setAircraftGain(.init(rtlManualGain: 125), for: rtl)
    precondition(aircraft.serviceGain == manual && session.aircraftGain(for: rsp) == manual &&
                 session.aircraftGain(for: rtl) == ReceiverGainSettings(), "Invalid or wrong-device ADS-B gain was accepted")
    verifyAircraft()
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
    await waitFor("Inspecting the SDRplay should lock tuning and retain live gain") {
        dial(host) == nil && gainControl("Automatic IF gain", in: host) != nil
    }
    precondition(playback.running && playback.frequency == 101_100_000)
    verifyAircraft()
    prefs.set("classic", forKey: "ReceiverDeskLayout")
    host.rootView = desk()
    await waitFor("Classic lost manual IF while the SDRplay was tracking") {
        dial(host) == nil && gainControl("IF gain reduction", in: host) != nil
    }
    let playbackEpoch = playback.epoch
    let automatic = ReceiverGainSettings(rspLNA: 2)
    session.setAircraftGain(automatic, for: rsp)
    precondition(aircraft.serviceGain == automatic && session.aircraftGain(for: rsp) == automatic)
    precondition(playback.running && playback.epoch == playbackEpoch && playback.frequency == 101_100_000 &&
                 playback.deskGain == ReceiverGainSettings(), "Parked ADS-B gain disturbed RTL playback")
    verifyAircraft()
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
    } else if !previousPlayback {
        prefs.set("studio", forKey: "ReceiverDeskLayout")
        host.rootView = desk()
        await waitFor("Expected only the RTL in USB discovery, but both radios in the Studio picker") {
            playback.devices == [rtl] && session.availableReceivers == [rtl, rsp] && dial(host) == "99.500"
        }
        playback.delayDiscovery = true
    }
    session.stopAircraftTracking()
    await waitFor("Aircraft monitoring did not stop") { session.assignedReceiver(for: .aircraft) == nil }
    session.setAircraftGain(manual, for: rsp)
    precondition(aircraft.serviceGain == nil && !aircraft.deskSuspended && session.aircraftGain(for: rsp) == automatic,
                 "A stopped ADS-B session retained or accepted a gain override")
    precondition(session.gainSettings(for: rsp) == listeningGain)
    let restore = previousPlayback && !closeDuringTracking
    precondition(session.deskOwnsPlayback(rsp) == restore, "Unexpected SDRplay Desk ownership after tracking")
    if restore {
        precondition(session.snapshot(forReceiver: rsp.id)?.tunedFrequency == 146_520_000 &&
                     session.snapshot(forReceiver: rsp.id)?.mode == .amateurFM &&
                     session.snapshot(forReceiver: rsp.id)?.receiving == true &&
                     session.snapshot(forReceiver: rsp.id)?.receiverGain == listeningGain)
    } else {
        precondition(!radios.contains { $0.deviceID == rsp.id && $0.running }, "Unrequested SDRplay playback")
    }
    if !closeDuringTracking {
        if !previousPlayback {
            let rtlEpoch = playback.epoch
            await waitFor("ADS-B release did not refresh the active RTL Desk's inventory") {
                playback.pendingDiscovery == [rtl, rsp]
            }
            // Force a Desk timer update while the active engine still reports its
            // stale inventory. Neither the menu nor its selection guard may lose the RSP.
            session.updateReceiverSelection(playback.snapshot().devices)
            precondition(session.availableReceivers == [rtl, rsp] && session.receiverDevices == [rtl, rsp],
                         "The released SDRplay disappeared while discovery was pending")
            playback.finishDiscovery()
            await waitFor("Studio lost the released SDRplay after discovery") {
                session.availableReceivers == [rtl, rsp] && session.receiverDevices == [rtl, rsp]
            }
            precondition(selection.select(rsp.id, in: session) && session.selectedDevice == rsp.id && !session.listeningBusy)
            host.rootView = desk()
            session.listen(145_500_000, mode: .amateurFM)
            await waitFor("Released SDRplay could not be selected and tuned from Studio") {
                dial(host) == "145.500" && session.listeningReceiver == rsp && session.deskOwnsPlayback(rsp) &&
                    session.snapshot(forReceiver: rsp.id)?.tunedFrequency == 145_500_000 &&
                    session.snapshot(forReceiver: rsp.id)?.receiving == true
            }
            precondition(playback.running && playback.epoch == rtlEpoch && playback.frequency == 99_500_000 &&
                         playback.starts == 1 && playback.stops == 0, "Restoring SDRplay access disturbed the RTL stream")
            session.stopDeskReceiver(rsp)
            await waitFor("Released SDRplay playback did not stop") { session.deskSession(for: rsp)?.closing == false }
            precondition(selection.select(rtl.id, in: session) && (session.radio as? BannerRadio) === playback)
            host.rootView = desk()
            await waitFor("RTL playback was not retained") { dial(host) == "99.500" }

            // The RTL is now the listening radio. A new aircraft request uses the spare engine.
            session.startAircraftTracking(receiverID: rsp.id, antenna: .b)
            await waitFor("Spare SDRplay did not resume the saved ADS-B gain") {
                session.usesSpareReceiver(for: .aircraft) && session.snapshot(for: .aircraft).receiving &&
                    session.snapshot(for: .aircraft).receiverGain == automatic
            }
            let spare = radios.first { $0.deviceID == rsp.id && $0.running && $0.mode == .adsb }!
            let spareBefore = (spare.starts, spare.stops, spare.epoch)
            session.setAircraftGain(manual, for: rsp)
            precondition(spare !== aircraft && spare.serviceGain == manual && spare.frequency == 1_090_000_000 &&
                         spare.running && spare.scanMuted && (spare.starts, spare.stops, spare.epoch) == spareBefore)
            // A genuinely disconnected RSP must disappear once fresh discovery completes.
            playback.discoverDevices = { [rtl] }
            playback.discover()
            playback.delayDiscovery = true
            session.stopAircraftTracking()
            await waitFor("Spare SDRplay gain was not cleared") { !session.scanning && spare.serviceGain == nil }
            await waitFor("Spare release did not refresh the active Desk") { playback.pendingDiscovery == [rtl] }
            playback.finishDiscovery()
            await waitFor("Disconnected SDRplay remained in the Studio picker") {
                session.availableReceivers == [rtl] && session.receiverDevices == [rtl]
            }
            precondition(!selection.select(rsp.id, in: session))
            precondition(!spare.running && playback.epoch == rtlEpoch && playback.serviceGain == nil)
            let reopened = RadioSession(radio: makeRadio(), preferences: prefs,
                pinDatabaseURL: root.appendingPathComponent("verify.sqlite"), transmissionFolder: root.appendingPathComponent("verify-clips"))
            precondition(reopened.aircraftGain(for: rsp) == manual && reopened.aircraftGain(for: rtl) == ReceiverGainSettings() &&
                         reopened.gainSettings(for: rsp) == listeningGain, "Aircraft gain did not persist separately by receiver")
        }
        precondition(session.selectedDevice == rtl.id && playback.running && playback.frequency == 99_500_000 &&
                     playback.starts == 1 && playback.stops == 0, "Stopping aircraft monitoring changed RTL-SDR playback")
        window.contentView = nil; window.close()
        await waitFor("Desk playback leaked after close") { radios.allSatisfy { !$0.running } }
    }
    print("PASS live SDRplay ADS-B gain + editable RTL-SDR in Studio and Classic, prior playback \(previousPlayback), early close \(closeDuringTracking)")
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
    precondition(!session.wideCaptureEnabled && !aircraft.wideCaptureEnabled)
    let owner = UUID()
    if sharingPhone {
        let route = try! session.acquirePhoneReceiver(rtl, owner: owner)
        route.radio.tune(101_100_000, mode: .broadcastFM)
        route.radio.start(device: rtl.id, frequency: 101_100_000)
    }
    session.startAircraftTracking(receiverID: rsp.id)
    precondition(!aircraft.running && session.listeningBusy)
    session.setWideCaptureEnabled(true)
    precondition(!aircraft.wideCaptureEnabled, "Wide Capture must not reconfigure the aircraft engine")
    session.selectReceiver(rtl.id)
    precondition(session.selectedDevice == rtl.id && !session.listeningBusy)
    let desk = session.radio as! BannerRadio
    session.setWideCaptureEnabled(true)
    precondition(desk.wideCaptureEnabled == !sharingPhone && !aircraft.wideCaptureEnabled,
                 "Only the available Desk engine can opt into wide capture")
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
