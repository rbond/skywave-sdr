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
    #if !LAYOUT_BASELINE
    var wideRate: UInt32 = 0
    var wideError: String?
    var wideCaptureEnabled = false
    func setWideCaptureEnabled(_ enabled: Bool) { wideCaptureEnabled = enabled }

    // Simulated carriers remain at fixed RF frequencies across a retune.
    private func wideFMBins() -> [Float] {
        var bins = (0..<1024).map { i in Float(-84 + (i * 17 + i * i * 7 + frame * 5) % 11) }
        let stations = [91.1, 92.9, 93.7, 94.9, 95.5, 97.1, 98.5, 99.7, 101.5, 103.3]
        let binHz = Double(wideRate) / 1024
        for (index, station) in stations.enumerated() {
            let center = 512 + Int(((station * 1e6 - Double(frequency)) / binHz).rounded())
            let peak = station == 99.7 ? -28 : -32 - index * 7 % 19
            for delta in -18...18 where bins.indices.contains(center + delta) {
                let slope = Int(pow(Double(abs(delta)) / 9, 3) * 14)
                let variation = abs(delta * 7 + frame * 3) % 8
                let level = (15...18).contains(abs(delta)) ? peak - 26 : peak - slope
                bins[center + delta] = max(bins[center + delta], Float(level - variation))
            }
        }
        return bins
    }
    #endif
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
        var snapshot = RadioSnapshot(devices: devices, status: running ? "Receiving" : "Stopped", running: running,
            spectrum: bins, frame: frame, replaySeconds: 15, replaying: replaying, rds: rds,
            tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, deskGainDevice: deviceID)
        #if !LAYOUT_BASELINE
        snapshot.inputRate = mode.radioRate
        snapshot.wideCaptureError = wideError
        if running, wideCaptureEnabled, wideRate > 0 {
            snapshot.wideCaptureRate = wideRate
            snapshot.wideSpectrum = wideFMBins()
            snapshot.hd.synchronized = true
            snapshot.hd.playing = true
            snapshot.hd.station = frequency == 94_900_000 ? "BULL" : "HD Radio"
            snapshot.hd.title = "Simulated reception"
        }
        #endif
        return snapshot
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
        func wide(_ receiver: ReceiverFamily, _ dial: UInt32, zoom: Double = 1) throws -> WaterfallViewport {
            let width = receiver == .sdrplay ? RadioSnapshot.rspWideCaptureRate : RadioSnapshot.rtlWideCaptureRate
            guard let viewport = WaterfallViewport(frequency: dial, offset: 0, rate: width, mode: mode,
                bins: 1024, zoom: zoom, receiverRange: receiver.frequencyRange) else { throw Failure("Missing Wide Capture") }
            return viewport
        }
        let rsp = try wide(.sdrplay, 94_900_000)
        try check(rsp.visible == 89_900_000...99_900_000 && rsp.wideCaptureEdges == [0...0.1, 0.9...1]
            && rsp.wideFMChannel(at: 0.98) == 99_700_000 && rsp.wideFMChannel(at: 0.976) == 99_700_000,
            "\(mode) RSP2 94.9 did not expose the reduced-sensitivity 99.7 channel")
        let next = try wide(.sdrplay, 99_700_000)
        try check(next.visible == 94_700_000...104_700_000 && next.position(of: 99_700_000) == 0.5
            && next.wideFMChannel(at: next.position(of: 101_500_000)) == 101_500_000,
            "\(mode) Wide Capture retune did not recenter and reveal higher stations")
        let rtl = try wide(.rtlSDR, 94_900_000)
        try check(rtl.visible == 93_620_000...96_180_000 && rtl.wideCaptureEdges.isEmpty
            && rtl.wideFMChannel(at: rtl.position(of: 95_500_000)) == 95_500_000
            && rtl.wideFMChannel(at: rtl.position(of: 99_700_000)) == nil,
            "\(mode) RTL Wide Capture must use its own span")
        let rtlBand = try wide(.rtlSDR, 94_900_000, zoom: 0)
        let edge = try wide(.sdrplay, 107_900_000)
        let zoomed = try wide(.sdrplay, 94_900_000, zoom: 2)
        try check(rtlBand.wideFMChannel(at: rtlBand.position(of: 99_700_000)) == nil
            && edge.wideFMChannel(at: edge.position(of: 107_900_000)) == 107_900_000
            && edge.visible.upperBound == 108_000_000 && edge.wideCaptureEdges.count == 1
            && zoomed.wideCaptureEdges.isEmpty && zoomed.wideFMChannel(at: 0.5) == 94_900_000,
            "\(mode) Wide Capture zoom or band clipping enabled an unmeasured station")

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
    try checkWideServices()
    print("PASS  Waterfall zoom, FM and HD band edges, hardware limits, measured clicks, custom range and Explore")
}

@MainActor private func checkWideServices() throws {
    for mode in ReceiverMode.allCases {
        try check(mode.supportsWideCapture == (mode != .adsb && mode != .ais), "Wrong Wide Capture eligibility for \(mode)")
    }
    func view(_ mode: ReceiverMode, _ dial: UInt32, zoom: Double = 1,
              limits: ClosedRange<UInt32> = ReceiverFamily.sdrplay.frequencyRange) throws -> WaterfallViewport {
        guard let result = WaterfallViewport(frequency: dial, offset: mode.tunerOffset,
            rate: RadioSnapshot.rspWideCaptureRate, mode: mode, bins: 16_384, zoom: zoom,
            receiverRange: limits, detailBins: 8192) else { throw Failure("Missing wide view for \(mode)") }
        let center = Double(dial + mode.tunerOffset)
        try check(result.capture.lowerBound == center - 5e6 && result.capture.upperBound == center + 5e6,
                  "\(mode) lost tuner offset")
        return result
    }
    func click(_ viewport: WaterfallViewport, mode: ReceiverMode, dial: UInt32, target: UInt32) throws {
        let count = viewport.usesDecoderDetail ? 8192 : 16_384
        var bins = [Float](repeating: -95, count: count)
        let step = (viewport.binCapture.upperBound - viewport.binCapture.lowerBound) / Double(count)
        let peak = Int(((Double(target) - viewport.binCapture.lowerBound) / step).rounded())
        guard bins.indices.contains(peak) else { throw Failure("Peak outside \(mode) capture") }
        bins[peak] = -27
        let x = viewport.position(of: viewport.binCapture.lowerBound + (Double(peak) + 0.5) * step)
        let selected = viewport.station(at: x, bins: bins, mode: mode, tuned: dial, step: mode.defaultDeskStep, wide: true)
        try check(selected == target, "\(mode) selected \(String(describing: selected)) instead of \(target)")
    }
    let am = try view(.broadcastAM, 1_000_000)
    let nearEdge = try view(.broadcastAM, 1_300_000)
    try check(!nearEdge.usesDecoderDetail && !am.usesDecoderDetail,
              "AM must retain stations outside the narrow filter")
    try click(nearEdge, mode: .broadcastAM, dial: 1_300_000, target: 550_000)
    let amDetail = try view(.broadcastAM, 1_000_000, zoom: 2)
    try check(amDetail.usesDecoderDetail && am.visible == 535_000...1_705_000, "AM lost service bounds or close zoom detail")
    try click(am, mode: .broadcastAM, dial: 1_000_000, target: 1_500_000)
    let air = try view(.aviationAM, 123_000_000)
    try check(!air.usesDecoderDetail && air.visible == 118_000_000...128_000_000,
              "Aviation AM lost measured span")
    try click(air, mode: .aviationAM, dial: 123_000_000, target: 127_725_000)
    let weather = try view(.weather, 162_475_000)
    try check(weather.usesDecoderDetail && weather.visible == 162_400_000...162_550_000,
              "Weather lost its service bounds")
    try click(weather, mode: .weather, dial: 162_475_000, target: 162_525_000)
    let weatherWide = try view(.weather, 162_475_000, zoom: 0)
    try check(!weatherWide.usesDecoderDetail && weatherWide.span == 10e6 &&
              weatherWide.columnPosition(at: 0.1) == nil, "Weather allowed out-of-service clicks")
    let usb = try view(.amateurUSB, 14_175_000)
    try check(usb.usesDecoderDetail && usb.minimumSpan == 1_000 &&
              usb.binCapture == 13_279_000...15_327_000, "USB detail lost 128 kHz tuner offset")
    try click(usb, mode: .amateurUSB, dial: 14_175_000, target: 14_200_000)
    let lsb = try view(.amateurLSB, 7_100_000)
    try click(lsb, mode: .amateurLSB, dial: 7_100_000, target: 7_200_000)
    let sw = try view(.shortwaveAM, 10_000_000)
    try check(sw.visible == 5_128_000...15_128_000 && !sw.usesDecoderDetail, "Shortwave capture lost offset")
    try click(sw, mode: .shortwaveAM, dial: 10_000_000, target: 14_500_000)
    let highZ = try view(.shortwaveAM, 29_000_000, zoom: 0, limits: 1_000...30_000_000)
    try check(highZ.visible.upperBound == 30_000_000 &&
              highZ.columnPosition(at: highZ.position(of: 29_900_000)) == nil &&
              highZ.columnPosition(at: highZ.position(of: 29_870_000)) != nil &&
              highZ.columnPosition(at: highZ.position(of: 31_000_000)) == nil,
              "High-Z allowed a click above 30 MHz")
    print("PASS  Wide Capture eligibility, AM, aviation, NOAA, USB, LSB, shortwave, decoder detail and High-Z clipping")
}

@MainActor private func checkStudioDial(_ host: NSView, value: String) throws -> NSTextField {
    host.layoutSubtreeIfNeeded()
    guard let field = find(host, matching: {
        guard let field = $0 as? NSTextField else { return false }
        return field.isEditable && field.stringValue == value
    }) as? NSTextField else { throw Failure("Missing Studio dial for \(value)") }
    let frame = field.convert(field.bounds, to: host)
    let visible = frame.intersection(field.convert(field.visibleRect, to: host))
    try check(frame.height >= 40 && visible.height >= frame.height - 1,
              "Studio clipped \(value) MHz. Frame \(frame), visible \(visible)")
    return field
}

@MainActor private func checkStudioSpectrumMenu(_ host: NSView, radio: LayoutRadio) async throws {
    func spectrumMenu() throws -> NSMenu {
        guard let button = find(host, matching: { $0.identifier?.rawValue == "StudioSpectrumMenu" }) as? NSPopUpButton,
              let menu = button.menu, button.pullsDown, button.isEnabled else {
            throw Failure("Missing Studio spectrum menu")
        }
        return menu
    }
    func select(_ title: String, _ value: String) async throws {
        let menu = try spectrumMenu()
        guard let child = menu.item(withTitle: title)?.submenu, let item = child.item(withTitle: value) else {
            throw Failure("Missing \(title) option \(value)")
        }
        let frame = radio.frame
        try await Task.sleep(for: .milliseconds(1150))
        let refreshed = try spectrumMenu()
        try check(radio.frame > frame && refreshed === menu && refreshed.item(withTitle: title)?.submenu === child &&
                  child.item(withTitle: value) === item, "\(title) rebuilt or reception stalled during live updates")
        child.performActionForItem(at: child.index(of: item))
        try await Task.sleep(for: .milliseconds(250))
        let updated = try spectrumMenu()
        try check(updated.item(withTitle: title)?.submenu?.item(withTitle: value)?.state == .on,
                  "Selecting \(title) → \(value) did not update its checkmark")
    }
    let epoch = radio.epoch
    let menu = try spectrumMenu()
    try check(menu.items.contains { $0.title.hasPrefix("Wide Capture") && $0.state == .on && $0.isEnabled },
              "Wide Capture selection missing from the live Spectrum menu")
    try await select("Level range", "50 dB")
    try await select("Smoothing", "Smooth")
    try await select("Display", "Full FM Spectrum")
    try await select("Display", "Live Spectrum & Waterfall")
    try check(radio.epoch == epoch && radio.starts == 1 && radio.stops == 0 && radio.wideCaptureEnabled,
              "Changing a Spectrum display option interrupted reception")
    print("PASS  Studio Display, Level range and Smoothing submenus persist across live frames and apply choices")
}

@MainActor private func checkWideCapture(folder: URL, output: URL) async throws {
    let suite = "StudioWideCapture-\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set(true, forKey: "HasOpenedReceiverSetup")
    prefs.set(ReceiverDeskLayout.studio.rawValue, forKey: ReceiverDeskLayout.preferenceKey)
    prefs.set(StudioAppearance.dark.rawValue, forKey: StudioAppearance.preferenceKey)
    let device = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro", family: .sdrplay, identity: "layout-wide")
    let radio = LayoutRadio([device])
    radio.wideRate = RadioSnapshot.rspWideCaptureRate
    let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("wide.sqlite"),
                               transmissionFolder: folder.appendingPathComponent("wide-clips"))
    session.updateReceiverSelection([device])
    session.selectReceiver(device.id)
    try check(!session.wideCaptureEnabled, "Wide Capture must be opt-in")
    session.setWideCaptureEnabled(true)
    session.togglePin(PinnedStation(frequency: 94_900_000, mode: .hdRadio, name: "94.9 The Bull HD"))
    session.listen(94_900_000, mode: .hdRadio)
    var trace = WideCaptureDeskTrace()
    let first = radio.snapshot()
    trace.receive(first, after: RadioSnapshot(), smoothing: .smooth)
    trace.receive(first, after: first, smoothing: .smooth)
    try check(trace.rows.count == 1 && trace.trace.bins.count == 1024
              && first.spectrum.count == 256 && first.inputRate == ReceiverMode.hdRadio.radioRate,
              "Wide Capture changed decoder bins or duplicated a row")
    let cache = WaterfallImageCache()
    let frame = cache.image(rows: trace.rows, historyDepth: 100, horizontalRange: 0...1, maximumColumns: 1024)
    try check(frame?.width == 1024, "Wide Capture lost RF resolution during drawing")
    let hub = FerriteRadioHub(defaults: prefs)
    let fleet = DiscoveryFleet(root: folder.appendingPathComponent("wide-discovery"), preferences: prefs,
                              journal: SignalJournalStore(folder: folder.appendingPathComponent("wide-journal")))
    let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(),
        kenwood: KenwoodDeskModel(discover: { [] }, audioDevices: { [] }), usesKenwood: false,
        receiverSelector: AnyView(Text(device.name).background(SelectorMarker())),
        radtelAPRS: RadtelAPRSManager(hub: hub, preferences: prefs), ferrite: hub, fleet: fleet)
    let host = NSHostingView(rootView: view.defaultAppStorage(prefs))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.contentView = nil; window.close() }
    // Open directly on SDRplay HD at minimum size, with the inspector below.
    // A scroll or restored offset must never carry the dial behind the header.
    try await Task.sleep(for: .milliseconds(250))
    let field = try checkStudioDial(host, value: "94.900")
    let dialY = field.convert(field.bounds, to: host).minY
    let deadline = ContinuousClock.now + .seconds(4)
    while find(host, matching: { $0 is SignalInspectionMenu.Surface && !$0.bounds.isEmpty }) == nil &&
            ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(50))
    }
    try await Task.sleep(for: .milliseconds(250))
    try capture(host, output, "studio-sdrplay-compact")
    guard let waterfall = find(host, matching: { $0 is SignalInspectionMenu.Surface }),
          let scroll = waterfall.enclosingScrollView, let document = scroll.documentView else {
        throw Failure("Missing compact SDRplay plots")
    }
    let offset = document.bounds.height - scroll.contentView.bounds.height
    try check(offset > 0, "Expected a compact plot that needs scrolling")
    scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
    scroll.reflectScrolledClipView(scroll.contentView)
    try await Task.sleep(for: .milliseconds(100))
    let beforeFocus = try checkStudioDial(host, value: "94.900")
    try check(abs(beforeFocus.convert(beforeFocus.bounds, to: host).minY - dialY) <= 1,
              "Scrolling the waterfall moved the SDRplay dial")
    try capture(host, output, "studio-sdrplay-scrolled")
    try check(window.makeFirstResponder(beforeFocus), "Studio frequency does not accept focus")
    try await Task.sleep(for: .milliseconds(120))
    let focused = try checkStudioDial(host, value: "94.900")
    try check(abs(focused.convert(focused.bounds, to: host).minY - dialY) <= 1,
              "Studio moved the SDRplay dial on focus")
    window.makeFirstResponder(nil)
    window.setContentSize(NSSize(width: 1320, height: 940))
    try await Task.sleep(for: .milliseconds(250))
    _ = try checkStudioDial(host, value: "94.900")
    try check(radio.epoch == first.tuneEpoch, "Focusing the Studio dial retuned SDRplay")
    print("PASS  Studio SDRplay frequency visible on opening, scrolling, focus and resize without retuning")
    try await Task.sleep(for: .seconds(6))
    try capture(host, output, "studio-wide-fm-949")
    // The hidden window has no event number. Confirm its measured surface
    // exists, then resolve a click through the same station picker as the UI.
    guard find(host, matching: { $0 is SignalInspectionMenu.Surface && !$0.bounds.isEmpty }) != nil,
          let viewport = WaterfallViewport(frequency: first.tunedFrequency, offset: first.tunerOffset,
              rate: radio.wideRate, mode: first.mode, bins: trace.rows[0].count, zoom: 1,
              receiverRange: device.family.frequencyRange),
          let channel = viewport.station(at: 0.98, bins: trace.rows[0], mode: first.mode,
              tuned: first.tunedFrequency, step: session.deskStep(for: first.mode), wide: true) else {
        throw Failure("Wide Capture waterfall did not resolve the selected channel")
    }
    session.listen(channel, mode: first.mode)
    let second = radio.snapshot()
    try check(second.tunedFrequency == 99_700_000 && second.mode == .hdRadio && second.tuneEpoch == first.tuneEpoch + 1,
              "94.9 HD waterfall click must tune 99.7 HD exactly once, observed \(second.tunedFrequency)")
    trace.receive(second, after: first, smoothing: .smooth)
    try check(trace.rows == [second.wideSpectrum] && trace.trace.bins == second.wideSpectrum,
              "Retune left history or smoothing from the previous station")
    try await Task.sleep(for: .seconds(6))
    try capture(host, output, "studio-wide-fm-997")
    try await checkStudioSpectrumMenu(host, radio: radio)
    prefs.set(ReceiverDeskLayout.classic.rawValue, forKey: ReceiverDeskLayout.preferenceKey)
    try await Task.sleep(for: .milliseconds(250))
    prefs.set(ReceiverDeskLayout.studio.rawValue, forKey: ReceiverDeskLayout.preferenceKey)
    try await Task.sleep(for: .milliseconds(250))
    try check(session.wideCaptureEnabled && radio.wideCaptureEnabled && radio.epoch == second.tuneEpoch,
              "Layout switch restarted or disabled Wide Capture")
    radio.wideRate = 0
    radio.wideError = "Wide Capture needs Automatic hardware bandwidth."
    trace.receive(radio.snapshot(), after: second, smoothing: .smooth)
    try check(trace.rows.isEmpty && trace.trace.bins.isEmpty && radio.starts == 1 && radio.stops == 0,
              "Wide Capture fallback left stale data or Desk drawing changed playback")
    try await Task.sleep(for: .milliseconds(250))
    try capture(host, output, "studio-wide-fm-fallback")
    print("PASS  Wide Capture 94.9 to 99.7, RTL limits, edge markers, 1024-column raster, history reset and fallback")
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
    #if !LAYOUT_BASELINE
    if ProcessInfo.processInfo.environment["SKYWAVE_DESK_WIDE_ONLY"] == "1" {
        try await checkWideCapture(folder: folder, output: output)
        return
    }
    #endif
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
    try await checkWideCapture(folder: folder, output: output)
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
