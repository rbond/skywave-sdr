import AppKit
import SwiftUI
@testable import SkywaveSDR

private enum TrackingCheckError: Error { case failed(String) }

@MainActor private func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw TrackingCheckError.failed(message) }
}

@MainActor private func capture(_ host: NSView) throws -> NSBitmapImageRep {
    host.layoutSubtreeIfNeeded()
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw TrackingCheckError.failed("Could not capture the dashboard")
    }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    return bitmap
}

private func pixels(in image: CGImage, rect: CGRect) -> Data {
    NSBitmapImageRep(cgImage: image.cropping(to: rect)!).tiffRepresentation!
}

private func mapBounds(in bitmap: NSBitmapImageRep) throws -> CGRect {
    // Find the offline map's navy background, so the image check follows the
    // production layout rather than relying on fixed screen coordinates.
    var bounds = CGRect.null
    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 8) {
        for x in stride(from: bitmap.pixelsWide / 2, to: bitmap.pixelsWide, by: 8) {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                  abs(color.redComponent - 0.025) < 0.05,
                  abs(color.greenComponent - 0.075) < 0.05,
                  abs(color.blueComponent - 0.13) < 0.05 else { continue }
            bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
        }
    }
    guard bounds.width > 200 && bounds.height > 200 else {
        throw TrackingCheckError.failed("Offline map must be visible")
    }
    return bounds
}

@MainActor private func checkLiveTracking() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SatelliteTracking-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = SatellitePlannerStore(directory: folder)
    let now = Date()
    // Keep the reference orbit near the real clock so the production view's
    // one-second timer can run without overriding its time source.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let year = calendar.component(.year, from: now)
    let yearStart = calendar.date(from: DateComponents(year: year, month: 1, day: 1))!
    let epoch = String(format: "%02d%012.8f", year % 100, now.timeIntervalSince(yearStart) / 86400 + 1)
    var line = Array("1 00005U 58002B   00179.78495062  .00000023  00000-0  28098-4 0  4753".utf8)
    line.replaceSubrange(18..<32, with: epoch.utf8)
    let checksum = line.prefix(68).reduce(0) { $0 + ((48...57).contains($1) ? Int($1 - 48) : $1 == 45 ? 1 : 0) }
    line[68] = UInt8(checksum % 10 + 48)
    let elements = SatelliteElements(line1: String(decoding: line, as: UTF8.self),
        line2: "2 00005  34.2682 348.7242 1859667 331.7664  19.3264 10.82419157413667")
    let link = SatelliteDownlink(id: "voice", name: "FM", frequencyHz: 435_000_000,
        mode: "FM", source: "Fixture", reportedStatus: "Fixture")
    let satellite = SatelliteRecord(id: 5, name: "Live tracking regression", category: "Amateur",
        elements: elements, downlinks: [link], source: "Vallado reference orbit with current epoch", fetchedAt: now)
    let observer = SatelliteObserver(name: "Field", latitude: 37.5, longitude: -77.5,
        altitudeMeters: 80, timeZoneIdentifier: "America/New_York")
    let engine = try SatellitePrediction(record: satellite, observer: observer)
    let start = now.addingTimeInterval(-60), end = now.addingTimeInterval(120)
    let track = try stride(from: 0, through: 180, by: 5).map { try engine.point(at: start.addingTimeInterval(Double($0))) }
    let peak = track.max { $0.elevation < $1.elevation }!
    let pass = SatellitePass(id: "tracking-fixture", satelliteID: satellite.id, start: start, peak: peak.date, end: end,
        maximumElevation: peak.elevation, track: track)
    func dashboard(_ phase: ScenePhase) -> some View {
        SatelliteOperatingView(satellite: satellite, observer: observer, pass: pass,
            minimumElevation: 10, store: store, profileID: .constant(store.library.profiles.first?.id),
            downlinkID: .constant(link.id), frequencyText: .constant("435.000000"))
            .environment(\.scenePhase, phase)
    }
    var failures: [String] = []
    for phase in [ScenePhase.active, .inactive, .background] {
        let host = NSHostingView(rootView: dashboard(phase))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 1000),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(500))
        let first = try capture(host)
        let firstImage = first.cgImage!
        // The large countdown occupies the upper-right corner of this fixed
        // hosting size. Keep its crop separate from the timestamp and map.
        let countdownRect = CGRect(x: Double(first.pixelsWide) * 0.75, y: Double(first.pixelsHigh) * 0.09,
            width: Double(first.pixelsWide) * 0.24, height: Double(first.pixelsHigh) * 0.07)
        let before = pixels(in: firstImage, rect: countdownRect)
        let mapRect = try mapBounds(in: first)
        let beforeMap = pixels(in: firstImage, rect: mapRect)
        // The pass detail's own Follow time clock reconstructs the sheet's view.
        // Faster parent updates expose timer subscription resets reliably.
        for _ in 0..<20 {
            host.rootView = dashboard(phase)
            try await Task.sleep(for: .milliseconds(200))
        }
        let last = try capture(host)
        let after = pixels(in: last.cgImage!, rect: countdownRect)
        let afterMap = pixels(in: last.cgImage!, rect: mapRect)
        for (name, bitmap) in [("before", first), ("after", last)] {
            try bitmap.representation(using: .png, properties: [:])!.write(to:
                URL(fileURLWithPath: ".build/satellite-operating/\(phase)-\(name).png"))
        }
        print("\(phase): countdown changed: \(before != after); map changed: \(beforeMap != afterMap)")
        if before == after { failures.append("\(phase): countdown stalled during parent updates") }
        if beforeMap == afterMap { failures.append("\(phase): satellite marker did not move") }
    }
    try require(failures.isEmpty, failures.joined(separator: "; "))
    print("PASS: production live dashboard counts down and moves its map in every Mac scene phase during parent refreshes")
}

@_cdecl("satellite_live_tracking_check_main")
func satelliteLiveTrackingCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        var finished = false, result: Int32 = 0
        Task { @MainActor in
            do { try await checkLiveTracking() }
            catch { print("FAIL:", error); result = 1 }
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
