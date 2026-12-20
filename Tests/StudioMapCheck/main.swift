import AppKit
import MapKit
import SwiftUI
@testable import SkywaveSDR

// These are synthetic, receive-only tracks. The harness never opens an SDR,
// serial port, network feed, or live Skywave profile.
private final class MapRadio: ScanRadio, @unchecked Sendable {
    let device = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro · Simulated",
                             family: .sdrplay, identity: "studio-map-test")
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var starts = 0, stops = 0, epoch = 0, frame = 0, discoveries = 0
    var running = false
    func discover() { discoveries += 1 }
    func start(device: UInt32, frequency: UInt32) {
        precondition(device == self.device.id)
        starts += 1; running = true; self.frequency = frequency
    }
    func stop() { stops += 1; running = false }
    func tune(_ value: UInt32) { tune(value, mode: nil) }
    func tune(_ value: UInt32, mode: ReceiverMode?) {
        frequency = value; epoch += 1
        if let mode { self.mode = mode }
    }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); return epoch }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) {
        (frequency, mode, 0, running)
    }
    func setMode(_ mode: ReceiverMode) { self.mode = mode }
    func setScanMuted(_ value: Bool) {}
    func selectHDProgram(_ value: UInt32) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}

    func snapshot() -> RadioSnapshot {
        frame += 1
        var result = RadioSnapshot(devices: [device], status: running ? "Receiving" : "Idle", running: running,
            spectrum: running ? [-66, -27, -66] : [], frame: frame, inputRate: mode.radioRate,
            tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, deskGainDevice: device.id)
        guard running else { return result }
        if mode == .adsb {
            result.aircraftMessages = 1_495 + frame
            let points = [(33.641, -84.425), (33.892, -84.714), (34.121, -84.290),
                          (33.775, -84.160), (33.432, -84.549), (33.542, -83.95)]
            for (n, coordinates) in points.enumerated() {
                let time = Date().addingTimeInterval(-Double(n))
                let point = AircraftPosition(latitude: coordinates.0, longitude: coordinates.1, receivedAt: time)
                let heading = 35 + 59 * n
                let angle = Double(heading) * .pi / 180
                let start = AircraftPosition(latitude: point.latitude - cos(angle) * 0.13,
                    longitude: point.longitude - sin(angle) * 0.13, receivedAt: time.addingTimeInterval(-45))
                let callsign = ["AAL0123", "DAL279", "SWA340", "N8123", "JBU462", "UAL523"][n]
                let track = AircraftTrack(id: 0xA12341 + UInt32(n), callsign: callsign,
                    altitudeFeet: 3_700 + 5_800*n, groundSpeedKnots: Double(180 + n*39),
                    trueTrackDegrees: Double(heading), lastSeen: time, position: point, trail: [start, point])
                result.aircraft.append(track)
            }
        } else if mode == .ais {
            result.aisChannelCounts = [112 + frame, 89 + frame]
            result.aisMessages = result.aisChannelCounts.reduce(0, +)
            let points = [("COASTAL STAR", 32.029, -80.906), ("SEA LARK", 32.076, -81.024),
                          ("TIDAL RIVER", 31.951, -80.854), ("NORTH WIND", 32.139, -81.142),
                          ("PORT LIGHT", 31.997, -80.772)]
            for (n, entry) in points.enumerated() {
                let time = Date().addingTimeInterval(-Double(n))
                let point = AISPosition(latitude: entry.1, longitude: entry.2, receivedAt: time)
                let start = AISPosition(latitude: entry.1 - 0.012, longitude: entry.2 + 0.022,
                                        receivedAt: time.addingTimeInterval(-400))
                result.aisVessels.append(AISVessel(id: 366_001_100 + UInt32(n), lastSeen: time,
                    channel: n.isMultiple(of: 2) ? "A" : "B", position: point, trail: [start, point],
                    name: entry.0, speed: Double(7 + n), course: 303))
            }
        }
        return result
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

@MainActor private func waitFor(_ message: String, ready: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(5)
    repeat {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(75))
    } while ContinuousClock.now < end
    throw Failure(message)
}

@MainActor private func mapView(_ view: NSView) -> MKMapView? {
    if let map = view as? MKMapView { return map }
    for child in view.subviews {
        if let map = mapView(child) { return map }
    }
    return nil
}

@MainActor func capture(_ host: NSView, to url: URL) throws {
    host.layoutSubtreeIfNeeded()
    guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure("No bitmap") }
    host.cacheDisplay(in: host.bounds, to: image)
    guard let png = image.representation(using: .png, properties: [:]) else { throw Failure("PNG encoding failed") }
    try png.write(to: url)
}

@MainActor private func check(_ band: ScanBand, output: URL) async throws {
    let suite = "StudioMapCheck-\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set(APRSInputSource.sdr.rawValue, forKey: MacAPRSWindowKind.local.inputKey)
    let root = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let maps = APRSOfflineMapStore(directory: root.appendingPathComponent("maps"), preferences: prefs)
    let radio = MapRadio()
    let serial = APRSSerialInput(discover: { [] }, connect: { _,_,_ in throw Failure("Unexpected serial request") })
    let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
        transmissionFolder: root.appendingPathComponent("clips"),
        kenwoodRemoteAPRS: KenwoodRemoteAPRS(serial: serial,
            inbox: APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "studioCheckUSB"), preferences: prefs))
    let device = radio.device
    session.updateReceiverSelection([device]); session.selectReceiver(device.id)
    let view: AnyView
    let name: String
    let compact: NSSize
    switch band {
    case .aircraft:
        name = "aircraft"; compact = NSSize(width: 860, height: 590)
        prefs.set("AAL123", forKey: "Aircraft.flightWatch")
        session.startAircraftTracking(receiverID: device.id, antenna: .a)
        view = AnyView(AircraftMapView(session: session))
    case .ais:
        name = "ships"; compact = NSSize(width: 850, height: 580)
        session.startAISTracking(receiverID: device.id, antenna: .a)
        view = AnyView(AISMapView(session: session))
    case .aprs:
        name = "aprs"; compact = NSSize(width: 800, height: 680)
        guard session.startLocalSDRAPRS(receiverID: device.id, antenna: .a) else { throw Failure("APRS did not start") }
        for line in ["N0CALL>APRS,WIDE1-1:!3345.00N/08423.00W>Sample mobile position",
                     "N0WX>APRS,WIDE2-1:!3356.50N/08418.75W_220/004g005t068h45",
                     "N0TEST>APRS,WIDE1-1:!3344.70N/08410.50W-Sample fixed station"] {
            guard let packet = APRSPacket(tnc2: line) else { throw Failure("Bad sample packet") }
            session.sdrAPRSTools.receive(packet.received(on: .init(kind: .sdr)))
        }
        view = AnyView(APRSMapView(session: session))
    default: throw Failure("Unexpected map")
    }
    try await waitFor("\(name) did not start") { radio.running && session.snapshot(for: band).receiving }
    let original = (radio.epoch, radio.frequency, radio.mode, radio.starts, radio.stops)
    let regular = NSSize(width: 1280, height: 860)
    let host = NSHostingView(rootView: view.defaultAppStorage(prefs).environment(\.aprsOfflineStore, maps)
        .background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: regular), styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    try await waitFor("No native \(name) map") { mapView(host) != nil }
    guard let map = mapView(host) else { throw Failure("Missing \(name) map") }
    try await Task.sleep(for: .milliseconds(900))
    let discoveries = radio.discoveries
    var pannedCenter: CLLocationCoordinate2D?
    var classicBounds = NSRect.zero
    for (label, layout, appearance, size) in [
        ("classic", "classic", "system", regular), ("dark", "studio", "dark", regular),
        ("compact", "studio", "dark", compact), ("light", "studio", "light", regular),
        ("return", "classic", "system", regular)
    ] {
        if label != "classic" { prefs.set(layout, forKey: ReceiverDeskLayout.preferenceKey) }
        if layout == "studio" { prefs.set(appearance, forKey: StudioAppearance.preferenceKey) }
        window.setContentSize(size)
        // MapKit redraws its backing tiles asynchronously, particularly
        // after appearance changes. Let the new style settle before capture.
        try await Task.sleep(for: .milliseconds(label == "return" ? 600 : 1_400))
        host.layoutSubtreeIfNeeded()
        let bounds = map.convert(map.bounds, to: host)
        // A hidden MapKit backing layer can retain a previous frame after
        // resizing. Verify the window's actual appearance and layout.
        let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let systemDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        print("\(name) \(label) \(host.bounds.size) map \(bounds), \(map.annotations.count) pins, dark \(dark), discoveries \(radio.discoveries)")
        if label != "return" { try capture(host, to: output.appendingPathComponent("\(name)-\(label).png")) }
        guard host.bounds.size == size, mapView(host) === map, bounds.intersection(host.bounds).width > 250,
              bounds.intersection(host.bounds).height > 120, !map.annotations.isEmpty else {
            throw Failure("\(name) \(label) replaced or collapsed the map")
        }
        if label == "compact" {
            // With the simulated SDRplay name, a compressed source row used
            // to wrap the name into six lines. Leave room for the map and footer.
            guard bounds.height >= 320, bounds.maxY <= host.bounds.maxY - 30,
                  band != .ais || bounds.minY < 190 else {
                throw Failure("\(name) compact source controls crowded the map or hid its footer")
            }
        }
        if label == "classic" {
            classicBounds = bounds
            var point = map.centerCoordinate
            point.latitude += 0.04
            map.setCenter(point, animated: false)
            try await Task.sleep(for: .milliseconds(250))
            pannedCenter = map.centerCoordinate
        } else if label == "dark", let pannedCenter {
            guard bounds != classicBounds else { throw Failure("\(name) never switched to Studio") }
            // MapKit rounds differently when a change in chrome resizes the
            // viewport. Measure visible drift in points at the new zoom.
            let expected = map.convert(pannedCenter, toPointTo: map)
            let actual = map.convert(map.centerCoordinate, toPointTo: map)
            let moved = hypot(actual.x - expected.x, actual.y - expected.y)
            guard moved < 3 else { throw Failure("\(name) changed the panned center by \(moved) pt") }
        } else if label == "return" {
            guard abs(bounds.minX - classicBounds.minX) <= 1, abs(bounds.minY - classicBounds.minY) <= 1 else {
                throw Failure("\(name) did not return to Classic")
            }
        }
        if dark != (layout == "studio" ? appearance == "dark" : systemDark) {
            throw Failure("\(name) ignored \(layout) \(appearance) appearance")
        }
        guard radio.discoveries == discoveries else { throw Failure("\(name) \(label) triggered new device discovery") }
        guard session.assignedReceiver(for: band) == device, radio.running,
              (radio.epoch, radio.frequency, radio.mode, radio.starts, radio.stops) == original,
              !serial.isRunning, !session.kenwoodBluetoothAPRS.active, !session.kenwoodRemoteAPRS.beacon.isAutomatic else {
            throw Failure("\(name) \(label) interrupted tracking, changed receiver or activated a packet service")
        }
        if band == .aprs && (!session.sdrAPRSTools.isReceiving || session.sdrAPRSTools.sessionPacketCount != 3) {
            throw Failure("APRS session history lost on \(label)")
        }
    }
    if band == .aprs {
        try await checkMapDetails(session: session, preferences: prefs, maps: maps, output: output)
        guard mapView(host) === map, radio.running, radio.discoveries == discoveries,
              session.assignedReceiver(for: band) == device,
              (radio.epoch, radio.frequency, radio.mode, radio.starts, radio.stops) == original else {
            throw Failure("The detail windows changed the APRS session")
        }
    }
    if band == .aircraft {
        let matchesFlight: (MKAnnotation) -> Bool = {
            abs($0.coordinate.latitude - 33.641) < 0.0001 && abs($0.coordinate.longitude + 84.425) < 0.0001
        }
        guard let plane = map.annotations.first(where: matchesFlight) else { throw Failure("Watched aircraft missing") }
        map.selectAnnotation(plane, animated: false)
        try await waitFor("Watched plane cannot be selected") { map.selectedAnnotations.contains(where: matchesFlight) }
        try await Task.sleep(for: .milliseconds(750))
        try capture(host, to: output.appendingPathComponent("aircraft-selected.png"))
        prefs.removeObject(forKey: "Aircraft.flightWatch")
        try await Task.sleep(for: .milliseconds(700))
        guard mapView(host) === map, map.annotations.contains(where: matchesFlight), radio.running,
              (radio.epoch, radio.frequency, radio.mode, radio.starts, radio.stops) == original else {
            throw Failure("Clearing the flight watch interrupted tracking")
        }
        try capture(host, to: output.appendingPathComponent("aircraft-cleared.png"))
        print("PASS  Watched aircraft selection and clearing the alert without retuning")
    }
    if band == .ais {
        // Select a simulated ship in MapKit, then let the bound SwiftUI
        // inspector and camera update without mouse events or a visible window.
        let matchesVessel: (MKAnnotation) -> Bool = {
            abs($0.coordinate.latitude - 32.029) < 0.0001 && abs($0.coordinate.longitude + 80.906) < 0.0001
        }
        guard let vessel = map.annotations.first(where: matchesVessel) else { throw Failure("No AIS sample vessel") }
        map.selectAnnotation(vessel, animated: false)
        try await waitFor("Could not select the AIS vessel") { map.selectedAnnotations.contains(where: matchesVessel) }
        for layout in ["studio", "classic"] {
            prefs.set(layout, forKey: ReceiverDeskLayout.preferenceKey)
            try await Task.sleep(for: .milliseconds(800))
            if layout == "studio" { try capture(host, to: output.appendingPathComponent("ships-selected.png")) }
            guard mapView(host) === map, map.selectedAnnotations.contains(where: matchesVessel), radio.running,
                  (radio.epoch, radio.frequency, radio.mode, radio.starts, radio.stops) == original else {
                throw Failure("AIS lost the selected vessel or restarted tracking in \(layout)")
            }
        }
        print("PASS  The selected AIS vessel survived Classic → Studio → Classic")
    }
    window.contentView = nil
    try await waitFor("\(name) failed to stop when closed") { !radio.running && !session.receiverActivities.contains(band) }
    print("PASS  \(name) kept the active receiver, tuning and map instance through layout changes and stopped on close")
}

@_cdecl("studio_map_check_main")
func studioMapCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        var result: Int32?
        Task { @MainActor in
            do {
                let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
                guard Bundle.main.bundleIdentifier == "com.skywave.check.studio-maps",
                      URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
                        .deletingLastPathComponent().path == output.resolvingSymlinksInPath().path,
                      ProcessInfo.processInfo.environment["SKYWAVE_TEST_LOG_DIRECTORY"] != nil
                else { throw Failure("Map checks require a test bundle, scratch data and isolated logs") }
                _ = NSApplication.shared
                NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
                guard NSImage(named: "APRSSymbolPrimary") != nil,
                      Bundle.main.url(forResource: "APRSSymbolNames", withExtension: "json") != nil
                else { throw Failure("Missing bundled APRS artwork or symbol names") }
                for band in [ScanBand.aircraft, .ais, .aprs] { try await check(band, output: output) }
                result = 0
            } catch {
                print("FAIL  \(error)")
                result = 1
            }
        }
        while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result!
    }
}
