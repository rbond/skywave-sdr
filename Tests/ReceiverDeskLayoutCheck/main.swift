import AppKit
import SwiftUI
@testable import SkywaveSDR

// The test drives RadioSession on the main actor. Snapshots supply new samples, but
// only explicit commands can change tuning, playback, audio or receiver assignment.
private final class LayoutRadio: ScanRadio, @unchecked Sendable {
    let devices: [RadioDevice]
    var deviceID: UInt32?
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    var replaying = false
    var frame = 0
    var epoch = 0
    var starts = 0
    var stops = 0
    var commands = 0
    init(_ devices: [RadioDevice]) { self.devices = devices }
    func discover() { commands += 1 }
    func start(device: UInt32, frequency: UInt32) {
        commands += 1; starts += 1; deviceID = device; self.frequency = frequency; running = true
    }
    func stop() { commands += 1; stops += 1; running = false; replaying = false }
    func tune(_ frequency: UInt32) { tune(frequency, mode: nil) }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) {
        commands += 1; epoch += 1; self.frequency = frequency
        if let mode { self.mode = mode }
    }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); return epoch }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) {
        (frequency, mode, 0, running)
    }
    func setMode(_ mode: ReceiverMode) { commands += 1; self.mode = mode }
    func selectHDProgram(_ value: UInt32) { commands += 1 }
    func setScanMuted(_ value: Bool) { commands += 1 }
    func setForceMono(_ value: Bool) { commands += 1 }
    func setAudio(volume: Float, muted: Bool) { commands += 1 }
    func setMonitoringAudio(_ enabled: Bool) { commands += 1 }
    func startReplay() { commands += 1; replaying = true }
    func goLive() { commands += 1; replaying = false }

    func snapshot() -> RadioSnapshot {
        frame += 1
        let bins: [Float] = running ? (0..<256).map { bin in
            let floor = -94 + (bin * 23 + frame * 11) % 9
            let signal = -38 - 7 * abs(bin - 128)
            return Float(max(floor, signal))
        } : []
        return RadioSnapshot(devices: devices, status: running ? "Receiving" : "Stopped", running: running,
            spectrum: bins, frame: frame, replaySeconds: 15, replaying: replaying,
            tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, deskGainDevice: deviceID)
    }
}

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@MainActor private func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(message) }
}

private struct SelectorMarker: NSViewRepresentable {
    final class Marker: NSView { var scheme: ColorScheme? }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ nsView: Marker, context: Context) { nsView.scheme = context.environment.colorScheme }
}

@MainActor private func find(_ view: NSView, matching test: (NSView) -> Bool) -> NSView? {
    if test(view) { return view }
    for child in view.subviews {
        if let match = find(child, matching: test) { return match }
    }
    return nil
}

@MainActor private func capture(_ host: NSView, _ output: URL, _ name: String) throws {
    host.layoutSubtreeIfNeeded()
    guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure("No offscreen bitmap") }
    host.cacheDisplay(in: host.bounds, to: image)
    guard let png = image.representation(using: .png, properties: [:]) else { throw Failure("PNG encoding failed") }
    try png.write(to: output.appendingPathComponent(name + ".png"))
}

private enum InspectorPlacement { case right, bottom, hidden }

// Measure live controls in points. Frame origins below are relative to the top-left of the desk.
@MainActor private struct DeskGeometry {
    let size: NSSize
    var selectorY: CGFloat?
    var scheme: ColorScheme?
    var frequency: NSRect?
    var search: NSRect?
    var scrolls: [NSRect] = []

    init(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        size = host.bounds.size
        inspect(host, in: host)
    }

    private mutating func inspect(_ view: NSView, in host: NSView) {
        guard !view.isHidden else { return }
        if view is SelectorMarker.Marker || view is NSTextField || view is NSScrollView {
            var frame = view.convert(view.bounds, to: host)
            if !host.isFlipped { frame.origin.y = size.height - frame.maxY }
            if let marker = view as? SelectorMarker.Marker {
                selectorY = frame.midY
                scheme = marker.scheme
            } else if let field = view as? NSTextField, field.isEditable {
                if Double(field.stringValue) == 146.52 { frequency = frame }
                if field.placeholderString == "Search apps" || field.placeholderAttributedString?.string == "Search apps" {
                    search = frame
                }
            } else if view is NSScrollView, frame.intersects(host.bounds) {
                scrolls.append(frame)
            }
        }
        for child in view.subviews { inspect(child, in: host) }
    }

    func shows(studio: Bool) -> Bool {
        guard let selectorY, (0...size.height).contains(selectorY),
              let frequency, frequency.intersects(NSRect(origin: .zero, size: size)) else { return false }
        return studio ? selectorY > size.height - 125 : selectorY < 125
    }

    func verifyStudio(_ label: String, size expected: NSSize, appearance: ColorScheme,
                      inspector: InspectorPlacement, sidebar: Bool, activity: Bool) throws {
        try check(size == expected, "\(label) expected \(expected), got \(size)")
        try check(scheme == appearance, "\(label) rendered in \(String(describing: scheme))")
        try check((search != nil) == sidebar && (search?.minX ?? 0) < 242,
                  "\(label) unexpected sidebar search field \(String(describing: search))")
        // The activity list and inspector are separate native scroll views. Exclude
        // the shallow horizontal pin row and the vertical app library on the left.
        let strip = scrolls.contains { $0.midY > size.height - 125 && $0.width > 300 && $0.height <= 70 }
        let trailing = scrolls.contains { $0.maxX > size.width - 60 && (220...310).contains($0.width) && $0.height > 150 }
        let below = scrolls.contains { $0.width > size.width * 0.5 && $0.midY > size.height * 0.5 &&
                                      $0.height > 60 && $0.height < size.height * 0.5 }
        try check(strip == activity, "\(label) unexpected activity visibility. Scroll views \(scrolls)")
        try check(trailing == (inspector == .right) && below == (inspector == .bottom),
                  "\(label) unexpected inspector placement. Scroll views \(scrolls)")
    }
}

@MainActor private func measure(_ name: String) async throws {
    let start = ProcessCPUSample.current(at: ProcessInfo.processInfo.systemUptime)
    try await Task.sleep(for: .seconds(5))
    var usage = rusage()
    guard let start, let end = ProcessCPUSample.current(at: ProcessInfo.processInfo.systemUptime),
          let cores = end.cores(since: start), getrusage(RUSAGE_SELF, &usage) == 0 else {
        throw Failure("Cannot measure process usage")
    }
    print(String(format: "%@  %.2fs  CPU %.1f%% of one core  process peak RSS %.1f MiB",
                 name, end.uptime - start.uptime, 100 * cores, Double(usage.ru_maxrss) / 1_048_576))
}

#if !LAYOUT_BASELINE
// Exercise the actual compact inspector without opening the full Signal ID window
// or downloading a reference library. Both shared stores belong to this test process.
@MainActor private func checkSignalID(session: RadioSession, radio: LayoutRadio, prefs: UserDefaults,
                                     folder: URL, output: URL) async throws {
    let library = SignalLibrary.shared
    let stores = await [library.folder, SignalJournalStore.shared.folder]
    try check(stores.allSatisfy { $0.resolvingSymlinksInPath().path.hasPrefix(folder.path + "/") },
              "Signal ID stores must be inside the isolated test home")
    let snapshot = radio.snapshot()
    let commands = radio.commands
    let frequency = Double(snapshot.tunedFrequency) + 20_000
    let reference = SignalReference(name: "2 m simplex (simulated)", source: folder, details: "",
                                    frequencies: [frequency], widths: [], modes: ["NFM"], modulations: ["FM"],
                                    categories: [], location: "", acf: "", picture: nil, audio: nil)
    _ = try await library.install(SignalCatalog(updated: .now, signals: [reference]))
    let desk = SignalIDDesk.shared
    defer { desk.clear() }
    desk.inspect(session, snapshot: snapshot, rows: [snapshot.spectrum], frequency: frequency, frozen: false)
    guard let target = desk.observation, target.live, target.offset == 20_000,
          let cached = await library.load(),
          SignalCandidate.ranked(cached.signals, target: target, measurements: desk.measurements,
                                 similarities: [:]).first?.entry == reference else {
        throw Failure("Signal ID lost the off-dial observation or offline reference")
    }
    var requestedTune = false
    let panel = VStack(spacing: 0) {
        StudioSectionHeader(title: "Signal ID", symbol: "scope").padding(12)
        Divider()
        StudioSignalSummary(session: session, docked: false) { _, _ in requestedTune = true }
    }
    .background(StudioDeskColors.surface).preferredColorScheme(.dark).defaultAppStorage(prefs)
    let host = NSHostingView(rootView: panel)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: StudioMetrics.inspectorWidth, height: 640),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.contentView = nil; window.close() }
    try await Task.sleep(for: .milliseconds(300))
    try capture(host, output, "studio-signal-id")
    try check(find(host, matching: { $0 is NSScrollView && !$0.bounds.isEmpty }) != nil &&
              desk.observation?.id == target.id && !requestedTune && radio.commands == commands &&
              radio.frequency == snapshot.tunedFrequency, "Signal ID did not render or changed the receiver")
    print("PASS  Studio Signal ID inspected a local match 20 kHz above the dial without tuning")
}
#endif

@MainActor private func run() async throws {
    let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let folder = URL.applicationSupportDirectory.resolvingSymlinksInPath()
    try check(folder.path.hasPrefix(output.resolvingSymlinksInPath().path + "/"),
              "Application Support must be inside the isolated test directory")
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
    let suite = "ReceiverDeskLayoutCheck-\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let key = "ReceiverDeskLayout"
    prefs.set(true, forKey: "HasOpenedReceiverSetup")

    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro", family: .sdrplay, identity: "layout-rsp")
    let rtl = RadioDevice(id: 0, name: "RTL-SDR Blog V4", identity: "layout-rtl")
    let spare = RadioDevice(id: 1, name: "RTL-SDR", identity: "layout-scan")
    let devices = [rtl, rsp, spare]
    let desk = LayoutRadio(devices), phone = LayoutRadio(devices), scanner = LayoutRadio(devices)
    let inbox = APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "studio.test.kenwood")
    let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
        transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: scanner,
        independentRadioFactory: { _ in phone }, kenwoodRemoteAPRS: KenwoodRemoteAPRS(inbox: inbox, preferences: prefs))
    session.updateReceiverSelection(devices); session.selectReceiver(rsp.id)
    session.listen(146_520_000, mode: .amateurFM)
    let pin = PinnedStation(frequency: 146_520_000, mode: .amateurFM, name: "2 m simplex")
    session.togglePin(pin)
    var signal = ReceiverSignalSettings()
    signal.audio.noiseReduction = .low
    session.setDeskSignalSettings(signal)
    let owner = UUID()
    let route = try session.acquirePhoneReceiver(rtl, owner: owner)
    route.radio.tune(101_100_000, mode: .broadcastFM); route.radio.start(device: rtl.id, frequency: 101_100_000)
    session.phoneReceiverAudiences = ["sdr:\(rtl.physicalIdentity)": [
        .init(id: owner, name: "Test iPhone", streaming: true, bytesPerSecond: 128_000)
    ]]
    let aprs = APRSSerialActivity(receiverName: "TH-D74", source: .kiss, isConnected: true,
                                  status: "Receiving APRS packets over USB.", packetCount: 7)
    session.updateUSBAPRSActivity(aprs)
    session.startScan(threshold: 12, rdsSeconds: 0, receiverID: spare.id)
    defer { session.cancelScan(); session.releasePhoneReceiver(owner: owner) }
    let kenwood = KenwoodDeskModel(discover: { [] }, audioDevices: { [] })
    let hub = FerriteRadioHub(defaults: prefs)
    let radtel = RadtelAPRSManager(hub: hub, preferences: prefs)
    let selector = AnyView(Text("SDRplay RSP2pro").background(SelectorMarker()))
    #if LAYOUT_BASELINE
    let fleet = DiscoveryFleet.shared
    let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: kenwood,
        usesKenwood: false, receiverSelector: selector, radtelAPRS: radtel, ferrite: hub)
    let name = "baseline"
    #else
    let fleet = DiscoveryFleet(root: folder.appendingPathComponent("discovery"), preferences: prefs,
                               journal: SignalJournalStore(folder: folder.appendingPathComponent("journal")))
    let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: kenwood,
        usesKenwood: false, receiverSelector: selector, radtelAPRS: radtel, ferrite: hub, fleet: fleet)
    let name = "classic"
    #endif
    let hunt = fleet.hunt(for: rsp)
    await hunt.prepare(using: HuntIndex())
    hunt.enabled = true
    let host = NSHostingView(rootView: view.defaultAppStorage(prefs).background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 940),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = host
    try await Task.sleep(for: .milliseconds(500))
    try check(DeskGeometry(host).shows(studio: false), "A missing preference must use Classic")
    prefs.set("unknown-layout", forKey: key)
    try await Task.sleep(for: .milliseconds(150))
    try check(DeskGeometry(host).shows(studio: false), "An unknown layout must use Classic")
    prefs.set("classic", forKey: key)
    try await measure(name)
    try capture(host, output, name)
    let phoneCommands = phone.commands
    let deskRoute = session.deskSession(for: rsp)
    func verify(_ label: String, studio: Bool = false) throws {
        let geometry = DeskGeometry(host)
        try check(geometry.shows(studio: studio),
                  "\(label) misplaced selector or missing editable tuning field. \(geometry)")
        try check(session.selectedDevice == rsp.id && session.keepsDeskPlayback && session.deskSession(for: rsp) === deskRoute
                  && deskRoute?.isUsing(desk) == true && session.deskReceiverActivity?.frequency == 146_520_000
                  && desk.mode == .amateurFM && desk.starts == 1 && desk.stops == 0, "\(label) changed Mac reception")
        try check(session.phoneSession(for: rtl) === route && route.owners == [owner] && !route.closing
                  && phone.commands == phoneCommands && phone.running && phone.frequency == 101_100_000
                  && session.phoneReceiverActivities.first?.phones.first?.id == owner, "\(label) changed phone reception")
        try check(session.usbAPRSActivity == aprs && session.isPinned(pin) && session.deskSignalSettings == signal,
                  "\(label) lost APRS activity, pin or filters")
        try check(session.activeBand == .fm && session.backgroundScanReceiver == spare && scanner.running
                  && scanner.starts == 1 && scanner.stops == 0, "\(label) interrupted the background scan")
        try check(hunt.enabled && fleet.hunt(for: rsp) === hunt, "\(label) stopped or replaced discovery")
    }
    try verify(name)
    try check(!hunt.stream.rows.isEmpty, "No live discovery samples")
    #if !LAYOUT_BASELINE
    prefs.set(StudioAppearance.dark.rawValue, forKey: StudioAppearance.preferenceKey)
    // Exercise the real Settings control in a separate hosting tree. It should both
    // update the desk and follow changes written by another control such as View.
    let settings = NSHostingView(rootView: ReceiverDeskLayoutPicker().pickerStyle(.segmented).defaultAppStorage(prefs))
    let preferences = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 450, height: 80),
                               styleMask: .titled, backing: .buffered, defer: false)
    preferences.isReleasedWhenClosed = false
    preferences.contentView = settings
    defer { preferences.contentView = nil; preferences.close() }
    try await Task.sleep(for: .milliseconds(200))
    settings.layoutSubtreeIfNeeded()
    guard let picker = find(settings, matching: { $0 is NSSegmentedControl }) as? NSSegmentedControl,
          picker.selectedSegment == 0 else { throw Failure("Classic must be selected in Settings") }
    let comparePanels = ProcessInfo.processInfo.environment["SKYWAVE_DESK_COMPARE_CONTROLS"] == "1"
    if comparePanels {
        let commands = desk.commands
        prefs.set(true, forKey: "ReceiverDeskSignalControlsExpanded")
        try await Task.sleep(for: .milliseconds(500))
        try await measure("classic-controls-open")
        try capture(host, output, "classic-controls-open")
        prefs.set(false, forKey: "ReceiverDeskSignalControlsExpanded")
        try await Task.sleep(for: .milliseconds(500))
        try await measure("classic-controls-closed")
        try verify("Classic inspector comparison")
        try check(commands == desk.commands, "Classic inspector changed the receiver")
    }
    let firstEpoch = scanner.epoch
    for step in 1...100 {
        if step == 41 { desk.startReplay() }
        if step == 61 { desk.goLive() }
        let replay = (41...60).contains(step)
        let commands = desk.commands
        let toStudio = !step.isMultiple(of: 2)
        let layout = toStudio ? "studio" : "classic"
        let segment = toStudio ? 1 : 0
        if step <= 2 {
            picker.selectedSegment = segment
            _ = picker.sendAction(picker.action, to: picker.target)
        } else {
            prefs.set(layout, forKey: key)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            try await Task.sleep(for: .milliseconds(35))
            if DeskGeometry(host).shows(studio: toStudio), picker.selectedSegment == segment { break }
        } while ContinuousClock.now < deadline
        if step == 1 {
            try capture(host, output, "studio")
            try await measure("studio")
            if comparePanels {
                prefs.set(false, forKey: StudioPreference.controls)
                try await Task.sleep(for: .milliseconds(500))
                try await measure("studio-controls-closed")
                try capture(host, output, "studio-controls-closed")
                prefs.set(true, forKey: StudioPreference.controls)
                try await Task.sleep(for: .milliseconds(500))
                try await measure("studio-controls-open")
            }
        }
        try check(prefs.string(forKey: key) == layout && picker.selectedSegment == segment,
                  "Settings and desk disagree on switch \(step)")
        try check(desk.commands == commands && desk.replaying == replay, "Unexpected radio command on switch \(step)")
        try verify("Switch \(step)", studio: toStudio)
    }
    try check(scanner.epoch > firstEpoch && !hunt.stream.rows.isEmpty, "Scan or discovery failed to advance")
    try capture(host, output, "classic-return")
    print("PASS  100 visible layout changes during Mac and phone playback, APRS activity, replay, FM scan and discovery")

    let commands = desk.commands
    let wide = NSSize(width: 1440, height: 960)
    let standard = NSSize(width: 1100, height: 800)
    let narrow = NSSize(width: 900, height: 680)
    func sample(_ name: String, size: NSSize, appearance: ColorScheme, dock: StudioDock, inspector: InspectorPlacement,
                sidebar: Bool = true, activity: Bool = true) async throws {
        prefs.set(appearance == .dark ? "dark" : "light", forKey: StudioAppearance.preferenceKey)
        prefs.set(dock.rawValue, forKey: StudioDock.preferenceKey)
        prefs.set(inspector != .hidden, forKey: StudioPreference.controls)
        prefs.set(sidebar, forKey: StudioPreference.sidebar)
        prefs.set(activity, forKey: StudioPreference.activity)
        prefs.set("studio", forKey: key)
        window.setContentSize(size)
        try await Task.sleep(for: .milliseconds(300))
        let geometry = DeskGeometry(host)
        try capture(host, output, name)
        print("\(name)  \(geometry)")
        try geometry.verifyStudio(name, size: size, appearance: appearance, inspector: inspector,
                                  sidebar: sidebar, activity: activity)
        try verify(name, studio: true)
        try check(desk.commands == commands && picker.selectedSegment == 1, "\(name) changed the radio or lost Studio")
    }
    try await sample("studio-wide-dark", size: wide, appearance: .dark, dock: .right, inspector: .right)
    try await sample("studio-wide-light", size: wide, appearance: .light, dock: .right, inspector: .right)
    try await sample("studio-default", size: standard, appearance: .dark, dock: .bottom, inspector: .bottom)
    try await sample("studio-narrow", size: narrow, appearance: .light, dock: .right, inspector: .bottom)
    try await sample("studio-hidden", size: narrow, appearance: .dark, dock: .automatic, inspector: .hidden,
                     sidebar: false, activity: false)
    try await sample("studio-restored", size: wide, appearance: .dark, dock: .automatic, inspector: .right)
    try await checkSignalID(session: session, radio: desk, prefs: prefs, folder: folder, output: output)
    prefs.set("classic", forKey: key)
    try await Task.sleep(for: .milliseconds(200))
    try verify("Return to Classic")
    try check(picker.selectedSegment == 0 && desk.commands == commands, "Return to Classic changed the radio or picker")
    print("PASS  Studio dark and light, inspector positions, narrow fallback, hidden and restored navigation and activity")
    #endif

    window.contentView = nil; window.close()
    try await Task.sleep(for: .milliseconds(300))
    try check(desk.stops == 1 && !desk.running && session.deskReceiverSessions.isEmpty && !hunt.enabled,
              "Closing the desk failed to stop local playback and discovery exactly once")
    try check(phone.running && phone.commands == phoneCommands && route.owners == [owner] && scanner.running
              && session.usbAPRSActivity == aprs, "Closing the desk disrupted an independent receiver")
    print("PASS  Desk closure stopped Mac playback and discovery, preserving phone, APRS and scan")
}

@_cdecl("receiver_desk_layout_check_main")
func receiverDeskLayoutCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        var result: Int32?
        Task { @MainActor in
            do { try await run(); result = 0 }
            catch { print("FAIL  \(error)"); result = 1 }
        }
        while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result!
    }
}
