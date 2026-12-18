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
    var rds = RDSInfo()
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
            spectrum: bins, frame: frame, replaySeconds: 15, replaying: replaying, rds: rds,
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
@MainActor private func checkWaterfallViewport() throws {
    func view(_ mode: ReceiverMode, _ frequency: UInt32, zoom: Double = 1,
              receiver: ClosedRange<UInt32>? = ReceiverFamily.rtlSDR.frequencyRange,
              custom: SpectrumRange? = nil, explore: ClosedRange<UInt32>? = nil) throws -> WaterfallViewport {
        guard let result = WaterfallViewport(frequency: frequency, offset: mode.tunerOffset, rate: mode.radioRate,
            mode: mode, bins: 8192, zoom: zoom, customRange: custom, exploreRange: explore, receiverRange: receiver)
        else { throw Failure("Missing waterfall for \(mode) at \(frequency), zoom \(zoom)") }
        return result
    }

    for mode in [ReceiverMode.broadcastFM, .hdRadio] {
        let dial: UInt32 = 99_500_000
        let fit = try view(mode, dial)
        let legacy = try view(mode, dial, zoom: 0, receiver: nil)
        try check(fit.isFit && fit.visible == fit.capture && fit.span == Double(mode.radioRate)
                  && legacy.visible == fit.visible && legacy.maximumSpan == fit.span,
                  "\(mode) Fit or non-Desk capture bounds changed")
        var full = fit
        for _ in 0..<8 where full.span < full.maximumSpan {
            full = try view(mode, dial, zoom: full.zoomFactor(multiplier: 2))
        }
        try check(full.visible == 88_000_000...108_000_000 && full.isOverview && !full.isFit
                  && full.maximumSpan == full.span && full.zoomFactor(multiplier: 2) == 0,
                  "\(mode) Zoom Out did not reach the full FM band")
        let plotWidth = full.plot.upperBound - full.plot.lowerBound
        try check(full.sampled == fit.capture && full.available == fit.available && full.normalized == 0...1
                  && abs(plotWidth * full.span - fit.span) < 0.001
                  && full.frequency(at: full.plot.lowerBound) == fit.capture.lowerBound
                  && full.frequency(at: full.plot.upperBound) == fit.capture.upperBound,
                  "\(mode) overview stretched the sampled bins")
        let x = full.position(of: Double(dial))
        try check(abs(x - 0.575) < 1e-9 && full.columnPosition(at: x) == 0.5
                  && full.columnPosition(at: 0.1) == nil && full.columnPosition(at: 0.9) == nil,
                  "\(mode) overview click did not map to the measured bins")
        let detail = try view(mode, dial, zoom: 4)
        let closest = try view(mode, dial, zoom: 1e9)
        try check(detail.normalized == 0.375...0.625 && detail.plot == 0...1
                  && detail.columnPosition(at: 0) == 0 && detail.columnPosition(at: 1) == nil
                  && closest.span == 4 * Double(mode.radioRate) / 8192 && closest.span == closest.minimumSpan,
                  "\(mode) close zoom lost input bins, screen bounds or four-bin minimum")
        try check(full.zoomFactor(multiplier: 0.01) == 1 && detail.zoomFactor(multiplier: 8) == 1,
                  "\(mode) zoom skipped Fit when crossing the capture width")

        let lower = try view(mode, 88_000_000, zoom: 0)
        let upper = try view(mode, 108_000_000, zoom: 0)
        try check(lower.normalized == 0.5...1 && lower.plot.lowerBound == 0 && lower.columnPosition(at: 0) == 0
                  && upper.normalized == 0...0.5 && upper.plot.upperBound == 1 && upper.columnPosition(at: 1) == nil
                  && lower.available.lowerBound == 88_000_000 && upper.available.upperBound == 108_000_000,
                  "\(mode) band endpoints used bins outside the service")
    }

    let amateur = try view(.amateurFM, 146_520_000, zoom: 0)
    try check(amateur.visible == 144_000_000...148_000_000 && amateur.isOverview
              && amateur.sampled == amateur.capture, "2 m overview lost the band or the actual capture")
    let gmrs = try view(.gmrsFM, 462_562_500, zoom: 0)
    try check(gmrs.visible == 461_666_500...463_714_500 && gmrs.visible == gmrs.capture
              && gmrs.available == 462_540_000...462_735_000 && gmrs.position(of: 462_562_500) == 0.4375
              && gmrs.columnPosition(at: 0.4375) == 0.4375 && gmrs.columnPosition(at: 0.25) == nil,
              "GMRS overview lost the 128 kHz offset or allowed tuning outside the channel group")
    let am = try view(.broadcastAM, 600_000, zoom: 0)
    try check(am.visible == 500_000...1_752_000 && am.available == 535_000...1_705_000
              && am.normalized.lowerBound > 0 && am.plot == 0...1 && am.columnPosition(at: 0) == nil,
              "AM overview exceeded the RTL tuning limit or enabled out-of-band clicks")

    guard let custom = SpectrumRange("99.6", "99.8") else { throw Failure("Invalid custom waterfall range") }
    let customFit = try view(.broadcastFM, 99_500_000, custom: custom)
    let customDetail = try view(.broadcastFM, 99_500_000, zoom: 4, custom: custom)
    let customWide = try view(.broadcastFM, 99_500_000, zoom: 0, custom: custom)
    try check(customFit.visible == custom.hz && customDetail.visible == 99_675_000...99_725_000
              && customWide.available == custom.hz && customWide.columnPosition(at: customWide.position(of: 99_500_000)) == nil
              && customWide.columnPosition(at: customWide.position(of: 99_700_000)) != nil,
              "Custom waterfall lost its own center or allowed tuning outside the selected interval")
    let explore = try view(.broadcastFM, 99_500_000, zoom: 0, custom: custom, explore: 98_000_000...99_900_000)
    try check(explore.visible == 98_476_000...99_900_000 && explore.maximumSpan == explore.fitSpan && explore.isFit,
              "Explore must stay inside its own range and the live capture")
    print("PASS  Waterfall zoom, FM and HD band edges, hardware limits, measured clicks, custom range and Explore")
}

@MainActor private func checkPinnedFM(folder: URL, output: URL) async throws {
    let suite = "StudioPinnedFM-\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set(true, forKey: "HasOpenedReceiverSetup")
    prefs.set(ReceiverDeskLayout.studio.rawValue, forKey: ReceiverDeskLayout.preferenceKey)
    prefs.set(StudioAppearance.dark.rawValue, forKey: StudioAppearance.preferenceKey)
    prefs.set(false, forKey: StudioPreference.pins)
    let rtl = RadioDevice(id: 0, name: "RTL-SDR Blog V4", identity: "layout-fm")
    let radio = LayoutRadio([rtl])
    radio.rds = RDSInfo(station: "WJAZ", text: "Jazz at Noon", groups: 24, receiving: true)
    let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("fm.sqlite"),
                               transmissionFolder: folder.appendingPathComponent("fm-clips"))
    session.updateReceiverSelection([rtl])
    session.selectReceiver(rtl.id)
    let fm = PinnedStation(frequency: 94_900_000, mode: .broadcastFM, name: "Local Jazz")
    let hd = PinnedStation(frequency: fm.frequency, mode: .hdRadio, name: "Jazz HD")
    session.togglePin(fm)
    session.listen(94_900_000, mode: .broadcastFM)
    let live = radio.snapshot()
    func label(_ state: RadioSnapshot, _ pins: [PinnedStation]) -> String? {
        StudioStation(state: state, name: rtl.name, pins: pins).pinnedName
    }
    try check(label(live, session.pinnedStations) == fm.name, "Manual FM tuning must show the saved name alongside RDS")
    try check(label(live, [hd, fm]) == fm.name && label(live, [hd]) == hd.name, "FM must prefer an exact mode over HD")
    var alternate = live
    alternate.mode = .hdRadio
    try check(label(alternate, [fm, hd]) == hd.name && label(alternate, [fm]) == fm.name, "HD must prefer its own pin over FM")
    alternate.mode = .amateurFM
    let same = PinnedStation(frequency: fm.frequency, mode: .hdRadio, name: fm.name)
    try check(label(alternate, [fm, hd]) == nil && label(alternate, [fm, same]) == fm.name,
              "Only a unique name can be used across modes")
    alternate = live
    alternate.running = false
    try check(label(alternate, [fm]) == nil, "Stopped receivers must not retain a pin name")
    try check(StudioStation(state: alternate, name: rtl.name, pins: [fm], idleDial: fm).pinnedName == fm.name,
              "The idle Desk should match its displayed dial without starting playback")
    alternate = live
    alternate.tunedFrequency += 200_000
    try check(label(alternate, [fm]) == nil, "Changing the dial must clear the old name")

    let hub = FerriteRadioHub(defaults: prefs)
    let fleet = DiscoveryFleet(root: folder.appendingPathComponent("fm-discovery"), preferences: prefs,
                               journal: SignalJournalStore(folder: folder.appendingPathComponent("fm-journal")))
    let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(),
        kenwood: KenwoodDeskModel(discover: { [] }, audioDevices: { [] }), usesKenwood: false,
        receiverSelector: AnyView(Text(rtl.name).background(SelectorMarker())),
        radtelAPRS: RadtelAPRSManager(hub: hub, preferences: prefs), ferrite: hub, fleet: fleet)
    let host = NSHostingView(rootView: view.defaultAppStorage(prefs))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 940),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.contentView = nil; window.close() }
    try await Task.sleep(for: .milliseconds(300))
    try session.editPin(fm.id, name: "Sunday Jazz", frequencyMHz: fm.frequencyMHz, mode: fm.mode)
    try await Task.sleep(for: .milliseconds(500))
    let geometry = DeskGeometry(host)
    try check(label(radio.snapshot(), session.pinnedStations) == "Sunday Jazz" && !prefs.bool(forKey: StudioPreference.pins)
              && (geometry.selectorY ?? 0) > geometry.size.height - 125, "The edited name must be available with Studio pins collapsed")
    try capture(host, output, "studio-pinned-fm")
    let original = session.activeProfileID
    try session.createProfile(name: "Away")
    try check(label(radio.snapshot(), session.pinnedStations) == nil, "The previous profile's pin must disappear")
    session.selectProfile(original)
    try check(label(radio.snapshot(), session.pinnedStations) == "Sunday Jazz", "Switching back must restore the edited pin")
    try session.removePin(fm.id)
    try check(label(radio.snapshot(), session.pinnedStations) == nil && radio.starts == 1 && radio.stops == 0
              && radio.frequency == fm.frequency && radio.epoch == live.tuneEpoch, "Editing or removing a pin changed playback")
    print("PASS  Studio shows saved names on manual tuning, handles FM and HD overlap and follows pin edits and removal")
}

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
    #if !LAYOUT_BASELINE
    try checkWaterfallViewport()
    #endif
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
    #if !LAYOUT_BASELINE
    try await checkPinnedFM(folder: folder, output: output)
    #endif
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
