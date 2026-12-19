import AppKit
import SwiftUI
@testable import SkywaveSDR

private struct NoMapDownloads: APRSOfflineHTTPTransport {
    func data(from url: URL, maximumBytes: Int) async throws -> Data {
        throw URLError(.notConnectedToInternet)
    }
}

// Synthetic contours exercise both frame loading and transparency. These are
// deliberately labelled test patterns, independent of maps and weather feeds.
@MainActor private func testPattern(phase: Int, transparent: Bool) throws -> Data {
    let width = 480, height = 270
    guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32),
          let bytes = image.bitmapData else { throw RadioError.message("Cannot allocate test pattern") }
    let colors: [(UInt8, UInt8, UInt8)] = [
        (18, 37, 64), (22, 73, 125), (31, 127, 171), (49, 181, 188), (129, 223, 203),
        (248, 221, 141), (234, 128, 84)
    ]
    for y in 0..<height {
        for x in 0..<width {
            let u = Double(x + phase * 18) / 38, v = Double(y) / 34
            let wave = sin(1.4 * u + cos(v)) + cos(1.7 * v + sin(u)) + 0.5 * cos(u + 2 * v)
            let level = Int(((wave + 2.5) * 1.39).rounded(.down))
            let (r, g, b) = colors[level]
            let offset = (y * width + x) * 4
            if transparent && level < 3 {
                for c in 0..<4 { bytes[offset + c] = 0 }
            } else {
                bytes[offset] = r
                bytes[offset + 1] = g
                bytes[offset + 2] = b
                bytes[offset + 3] = 255
            }
        }
    }
    guard let data = image.representation(using: .png, properties: [:]) else {
        throw RadioError.message("Cannot encode test pattern")
    }
    return data
}

@MainActor func checkImagery(_ session: RadioSession, root: URL, prefs: UserDefaults, desk: ToolRadio) async throws {
    let archive = root.appendingPathComponent("Simulated sequence", isDirectory: true)
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    for i in 0..<3 {
        let url = archive.appendingPathComponent("test-\(i).png")
        try testPattern(phase: i, transparent: false).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(Double(i - 3) * 60)],
                                              ofItemAtPath: url.path)
    }
    try await render(GOESWeatherView(session: session, archive: archive),
                     "goes-images", width: 1080, height: 760, compare: true, rootWindow: true)
    try await render(GOESWeatherView(session: session, archive: archive, settingsExpanded: true),
                     "goes-setup", width: 1080, height: 850, compare: true, rootWindow: true)
    try await render(GOESWeatherView(session: session, archive: archive, settingsExpanded: true),
                     "goes-small", width: 820, height: 590, rootWindow: true)

    let sensors = WeatherSensorReceiver()
    sensors.loadSample(band: .uhf433)
    try await render(WeatherSensorView(session: session, receiver: sensors),
                     "sensors", width: 1020, height: 790, compare: true, rootWindow: true)
    guard sensors.sensors.values.first?.history[.temperature]?.count == 45 else {
        throw RadioError.message("Backyard sensor history lost")
    }
    try await render(WeatherSensorView(session: session), "sensors-small",
                     width: 820, height: 610, rootWindow: true)

    try await render(BalloonTrackerView(session: session),
                     "balloon-small", width: 800, height: 625, rootWindow: true)
    let balloon = BalloonReceiver()
    balloon.loadSample()
    guard let track = balloon.tracks.values.first, track.id.source == .sample else {
        throw RadioError.message("Sample flight missing")
    }
    try await render(BalloonTrackerView(session: session, receiver: balloon),
                     "balloon", width: 1080, height: 760, compare: true, rootWindow: true)
    try await render(BalloonFlightProfile(track: track).padding(.vertical, 10),
                     "balloon-profile", width: 390, height: 730, compare: true)

    let fax = root.appendingPathComponent("fax", isDirectory: true)
    try await render(WeatherFaxView(session: session, archive: fax, guideExpanded: true),
                     "weather-fax", width: 1000, height: 760, compare: true, rootWindow: true)
    try await render(WeatherFaxView(session: session, archive: fax),
                     "fax-small", width: 830, height: 590, rootWindow: true)
    guard !FileManager.default.fileExists(atPath: fax.path) else {
        throw RadioError.message("Idle weather fax wrote an archive")
    }

    let maps = APRSOfflineMapStore(directory: root.appendingPathComponent("maps"), preferences: prefs,
                                   transport: NoMapDownloads())
    let previous = desk.weather
    defer { desk.weather = previous }
    for (index, type) in [13, 13, 8].enumerated() {
        desk.weather.accept(type: type, sequence: index, timestamp: Date.now.timeIntervalSince1970 - Double(index * 60),
                            north: 45, west: -100, south: 30, east: -80, name: "simulated-\(index).png",
                            data: try testPattern(phase: index, transparent: true))
    }
    guard desk.weather.frames.count == 2, desk.weather.trafficFrames.count == 1,
          desk.weather.frames.allSatisfy({ $0.hasTransparency && !$0.isFullyTransparent }) else {
        throw RadioError.message("HD frame fixtures incomplete")
    }
    try await render(HDWeatherView(session: session, maps: maps, display: .image),
                     "hd-weather", width: 1000, height: 840, compare: true, rootWindow: true)
    try await render(HDWeatherView(session: session, maps: maps, imageKind: .traffic, display: .image, searchExpanded: true),
                     "hd-traffic", width: 1000, height: 930, compare: true, rootWindow: true)
    try await render(HDWeatherView(session: session, maps: maps, display: .image),
                     "hd-small", width: 950, height: 650, rootWindow: true)
}
