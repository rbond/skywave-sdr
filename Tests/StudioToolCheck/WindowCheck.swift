import AppKit
import PDFKit
import MapKit
import SwiftUI
@testable import SkywaveSDR

// The test drives RadioSession on the main actor. Snapshots supply new samples, but
// only explicit commands can change tuning, playback, audio or receiver assignment.
final class ToolRadio: ScanRadio, @unchecked Sendable {
    let devices: [RadioDevice]
    var deviceID: UInt32?
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    var replaying = false
    var rfOverload = false
    var rds = RDSInfo()
    var weather = HDWeatherHistory()
    var frame = 0
    var epoch = 0
    var starts = 0
    var stops = 0
    var commands = 0
    var monitorSignals = [UInt32]()
    var discoveries = 0
    init(_ devices: [RadioDevice]) { self.devices = devices }
    func discover() { discoveries += 1 }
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
            return Float(monitorSignals.isEmpty ? max(floor, signal) : floor)
        } : []
        var snapshot = RadioSnapshot(devices: devices, status: running ? "Receiving" : "Stopped", running: running,
            spectrum: bins, frame: frame, replaySeconds: 15, replaying: replaying, rds: rds,
            tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, deskGainDevice: deviceID)
        snapshot.hd.weather = weather
        snapshot.rfOverload = rfOverload
        snapshot.inputRate = mode.radioRate
        if running && !monitorSignals.isEmpty {
            snapshot.tunerOffset = mode.tunerOffset
            snapshot.activitySpectrum = [Float](repeating: -85, count: 8192)
            for signal in monitorSignals {
                let offset = Int64(signal) - Int64(frequency) - Int64(snapshot.tunerOffset)
                let bin = 4096 + Int((Double(offset) / 250).rounded())
                guard snapshot.activitySpectrum.indices.contains(bin) else { continue }
                let strength = -Float(37 + (Int(signal / 10_000) * 7 + frame / 9) % 18)
                snapshot.activitySpectrum[bin] = strength
                snapshot.spectrum[bin / 32] = strength
            }
        }
        return snapshot
    }
}

@MainActor enum Fixtures {
    static let suite = "StudioTools-\(UUID())"
    static let prefs = UserDefaults(suiteName: suite)!
    static let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static var discoveryCount: () -> Int = { 0 }
    static var mapWindows: Set<String> = []
    static var checkFrame: () throws -> Void = {}
}

@MainActor private func mapView(_ view: NSView) -> MKMapView? {
    if let map = view as? MKMapView { return map }
    for child in view.subviews {
        if let map = mapView(child) { return map }
    }
    return nil
}

@MainActor private func chartView(in view: NSView) -> PDFView? {
    if let chart = view as? PDFView { return chart }
    for child in view.subviews {
        if let chart = chartView(in: child) { return chart }
    }
    return nil
}

@MainActor func render<V: View>(_ view: V, _ name: String, width: CGFloat, height: CGFloat,
                               compare: Bool = false, rootWindow: Bool = false) async throws {
    let prefs = Fixtures.prefs
    let size = NSSize(width: width, height: height)
    let layout = ReceiverDeskLayout.preferenceKey
    let appearance = StudioAppearance.preferenceKey
    prefs.set(compare ? "classic" : "studio", forKey: layout)
    prefs.set("dark", forKey: appearance)
    // Present standalone sheets with the same environment as their parent.
    // Root views must supply the environment and color scheme on their own.
    let content = rootWindow ? AnyView(view) : AnyView(view.studioToolWindow())
    let host = NSHostingView(rootView: content
        .defaultAppStorage(prefs).background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.orderFront(nil)
    defer { window.contentView = nil; window.close() }
    var frames = Set<Data>()
    var discoveries: Int?
    var firstSize: NSSize?
    var map: MKMapView?
    var chart: PDFView?
    var zoom: CGFloat = 0
    for state in compare ? ["classic", "studio", "light", "return"] : ["studio"] {
        let studio = state == "studio" || state == "light"
        prefs.set(studio ? "studio" : "classic", forKey: layout)
        if studio { prefs.set(state == "light" ? "light" : "dark", forKey: appearance) }
        try await Task.sleep(for: .milliseconds(420))
        if name == "monitor-live" && state == "studio" {
            // Let the preview accumulate waterfall rows from the running engine.
            try await Task.sleep(for: .seconds(4))
        }
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        try Fixtures.checkFrame()
        if let discoveries, discoveries != Fixtures.discoveryCount() {
            throw RadioError.message("\(name) rediscovered receivers when switching to \(state)")
        }
        discoveries = Fixtures.discoveryCount()
        let current = host.bounds.size
        if let firstSize {
            guard firstSize == current else { throw RadioError.message("\(name) resized \(firstSize) to \(current)") }
        } else { firstSize = current }
        guard current.width >= width, current.height >= height else {
            throw RadioError.message("\(name) clipped its viewport at \(current)")
        }
        if studio {
            let actual = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            guard actual == (state == "light" ? .aqua : .darkAqua) else {
                throw RadioError.message("\(name) did not reflect Studio \(state)")
            }
        }
        if Fixtures.mapWindows.contains(name) {
            guard let visibleMap = mapView(host), visibleMap.bounds.width > 150,
                  map == nil || map === visibleMap else {
                throw RadioError.message("\(name) lost its map during the \(state) switch")
            }
            map = visibleMap
        }
        if name == "allocations" || name.hasPrefix("manual-") {
            // PDFKit renders pages out of process. A cached NSView bitmap
            // alone cannot verify that the chart loaded or kept its zoom.
            guard let current = chartView(in: host), let document = current.document,
                  document.pageCount > 0, current.currentPage != nil else {
                throw RadioError.message("Bundled PDF did not load for \(name)")
            }
            if let chart {
                guard current === chart, abs(current.scaleFactor - zoom) < 0.001 else {
                    throw RadioError.message("Layout change replaced the PDF or reset zoom for \(name)")
                }
            } else {
                chart = current
                current.autoScales = false
                current.scaleFactor = current.scaleFactorForSizeToFit * 1.4
                zoom = current.scaleFactor
            }
        }
        if state == "return" { continue }
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw RadioError.message("No image for \(name)")
        }
        host.cacheDisplay(in: host.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]), data.count > 4_000,
              frames.insert(data).inserted else {
            throw RadioError.message("\(name) rendered empty or duplicate output for \(state)")
        }
        try data.write(to: Fixtures.output.appendingPathComponent("\(name)-\(state).png"))
    }
    print("PASS  \(name) \(frames.count) presentation(s) \(host.bounds.size)")
}

func runToolChecks(identifier: String, exercise: @escaping @MainActor (URL) async throws -> Void) -> Int32 {
    MainActor.assumeIsolated {
        var result: Int32?
        Task { @MainActor in
            do {
                let scratch = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
                guard Bundle.main.bundleIdentifier == identifier,
                      scratch.resolvingSymlinksInPath().deletingLastPathComponent().path ==
                          Fixtures.output.resolvingSymlinksInPath().path,
                      ProcessInfo.processInfo.environment["SKYWAVE_TEST_LOG_DIRECTORY"] != nil else {
                    throw RadioError.message("Tool checks require an isolated host and scratch folder.")
                }
                _ = NSApplication.shared
                NSApp.setActivationPolicy(.prohibited)
                NSApp.finishLaunching()
                try await exercise(scratch)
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
