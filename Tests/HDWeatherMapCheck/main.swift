import AppKit
import Foundation
import ImageIO
import MapKit
import SwiftUI
@testable import SkywaveSDR

private struct FixtureFailure: Error, CustomStringConvertible { let description: String }

private final class FixtureRadio: ScanRadio, @unchecked Sendable {
    private(set) var operations = 0
    private(set) var discoveries = 0
    var state = RadioSnapshot(tunedFrequency: 94_900_000, mode: .hdRadio)
    func discover() { discoveries += 1 }
    func start(device: UInt32, frequency: UInt32) { operations += 1 }
    func tune(_ frequency: UInt32) { operations += 1 }
    func stop() { operations += 1 }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) { operations += 1 }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { operations += 1; return 0 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (94_900_000, .hdRadio, 0, false) }
    func setMode(_ mode: ReceiverMode) { operations += 1 }
    func selectHDProgram(_ value: UInt32) { operations += 1 }
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func snapshot() -> RadioSnapshot { state }
}

private actor FixtureMaps: APRSOfflineHTTPTransport {
    private(set) var requests = 0
    func data(from url: URL, maximumBytes: Int) async throws -> Data {
        requests += 1
        throw FixtureFailure(description: "Native fixture never downloads a map")
    }
}

@MainActor private final class FixtureTransport: BBLinkTransport {
    var onEvent: ((BBLinkTransportEvent) -> Void)?
    private(set) var operations = 0
    func scan() { operations += 1 }
    func connect(_ id: UUID) { operations += 1 }
    func setForeground(_ foreground: Bool) {}
    func disconnect(completion: @escaping () -> Void) { completion() }
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        operations += 1
        completion(.failure(FixtureFailure(description: "Fixture never opens a radio transport")))
    }
}

/// The production image and station controls are rendered together at the
/// feature's supported window sizes. This wrapper does not replace either view.
@MainActor private struct ImageFixture: View {
    let session: RadioSession
    let frame: HDWeatherFrame
    let size: CGSize
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("HD Weather/Traffic · Image Only").font(.title2.bold())
            HDWeatherStationControls(session: session, frequency: 94_900_000,
                stationName: "Fixture HERE station", tune: { _ in })
            Text("Broadcast image · synthetic validation fixture").font(.caption)
            HDWeatherImageView(frame: frame).frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(HDWeatherImageView.description(of: frame)).font(.caption)
        }
        .padding(20).frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .light)
    }
}

@MainActor private struct Checks {
    var count = 0
    mutating func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try value() else { throw FixtureFailure(description: message) }
        count += 1
    }
}

@MainActor private func accessibleElement(_ title: String, in root: NSView) -> (any NSAccessibilityProtocol)? {
    var seen = Set<ObjectIdentifier>()
    func visit(_ candidate: Any, depth: Int) -> (any NSAccessibilityProtocol)? {
        guard depth < 40, let object = candidate as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return nil }
        if let element = candidate as? any NSAccessibilityProtocol {
            if element.accessibilityLabel() == title || element.accessibilityTitle() == title { return element }
            for child in element.accessibilityChildren() ?? [] {
                if let found = visit(child, depth: depth + 1) { return found }
            }
        }
        if let view = candidate as? NSView {
            for child in view.subviews {
                if let found = visit(child, depth: depth + 1) { return found }
            }
        }
        return nil
    }
    return visit(root, depth: 0)
}

@MainActor private func selectNativeSegment(_ title: String, in root: NSView) -> Bool {
    if let control = root as? NSSegmentedControl {
        for index in 0..<control.segmentCount where control.label(forSegment: index) == title {
            control.selectedSegment = index
            if let action = control.action { return control.sendAction(action, to: control.target) }
        }
    }
    return root.subviews.contains { selectNativeSegment(title, in: $0) }
}

@MainActor private func clickLocalElement(_ element: any NSAccessibilityProtocol, window: NSWindow) -> Bool {
    let frame = element.accessibilityFrame()
    guard frame.width > 0 && frame.height > 0 else { return false }
    let point = window.convertPoint(fromScreen: .init(x: frame.midX, y: frame.midY))
    let timestamp = ProcessInfo.processInfo.systemUptime
    guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: timestamp,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
          let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: timestamp + 0.01,
        windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else { return false }
    // Native AppKit segments can track mouse-up inside mouse-down.
    NSApp.postEvent(up, atStart: false)
    window.sendEvent(down)
    return true
}

@MainActor private func activateSegment(_ title: String, in root: NSView, window: NSWindow) -> Bool {
    guard let element = accessibleElement(title, in: root) else { return false }
    return element.accessibilityPerformPress() || selectNativeSegment(title, in: root)
        || clickLocalElement(element, window: window)
}

private func generatedPNG(sparse: Bool) -> Data {
    let size = 64
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    if sparse {
        for row in 16..<32 {
            for column in 16..<32 {
                let offset = (row * size + column) * 4
                pixels[offset + 1] = 140; pixels[offset + 2] = 220; pixels[offset + 3] = 255
            }
        }
    }
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
        decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let data = NSMutableData()
    let output = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(output, image, nil)
    precondition(CGImageDestinationFinalize(output))
    return data as Data
}

@MainActor private func runChecks() async throws {
    let manager = FileManager.default
    let temporary = manager.temporaryDirectory.appendingPathComponent("Skywave-HDWeatherMapCheck-\(UUID())", isDirectory: true)
    let output = URL(fileURLWithPath: ".build/hd-weather-map-check", isDirectory: true)
    try manager.createDirectory(at: temporary, withIntermediateDirectories: true)
    try manager.createDirectory(at: output, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: temporary) }
    var checks = Checks()
    let bytes = try Data(contentsOf: URL(fileURLWithPath: "SkywaveSDR/Assets.xcassets/AppIcon.appiconset/icon_16x16@1x.png"))
    func frame(north: Double = 45, west: Double = -100, south: Double = 30, east: Double = -80) -> HDWeatherFrame {
        HDWeatherFrame(broadcast: Date(), received: Date(), north: north, west: west, south: south, east: east,
            name: "test", data: bytes, pixelWidth: 16, pixelHeight: 16, visiblePixelCount: 256, hasTransparency: false)
    }
    let ordinary = HDWeatherMapBounds(frame: frame())!
    try checks.require(ordinary.segments.count == 1, "Ordinary image was split")
    try checks.require(ordinary.mapRect.width > 0 && ordinary.mapRect.height > 0, "Degenerate map bounds")
    try checks.require(abs(MKMapPoint(x: ordinary.mapRect.minX, y: ordinary.mapRect.minY).coordinate.latitude - 45) < 0.0001, "North edge misplaced")
    try checks.require(abs(MKMapPoint(x: ordinary.mapRect.maxX, y: ordinary.mapRect.maxY).coordinate.longitude + 80) < 0.0001, "East edge misplaced")
    let crossing = HDWeatherMapBounds(frame: frame(west: 170, east: -170))!
    try checks.require(crossing.segments.count == 2, "Dateline image not split")
    try checks.require(abs(crossing.segments.reduce(0) { $0 + $1.imageWidth } - 1) < 0.000001, "Dateline crops lost pixels")
    try checks.require(crossing.segments[0].mapRect.maxX == MKMapRect.world.maxX && crossing.segments[1].mapRect.minX == 0, "Dateline segment edges misplaced")
    let fitting = HDWeatherMapBounds.fittingRect(for: [crossing])!
    try checks.require(abs(fitting.width / MKMapRect.world.width * 360 - 20) < 0.00001, "Dateline fit covers the world")
    try checks.require(HDWeatherMapBounds(frame: frame(west: 180, east: -180)) == nil, "Zero wrapped width accepted")
    try checks.require(HDWeatherMapBounds(frame: frame(north: .nan)) == nil, "Invalid map bounds accepted")
    try checks.require(HDWeatherMapBounds(frame: frame(north: 90, south: 89)) == nil, "Fully polar rectangle accepted")

    // A real bundled vector tile exercises the production offline loader. No
    // downloader or HTTP transport is constructed for these map sources.
    let vector = try Data(contentsOf: URL(fileURLWithPath: "Tests/APRSOfflineVectorCheck/Fixtures/denver-13-1706-3108.pbf"))
    let sourceFolder = temporary.appendingPathComponent("map", isDirectory: true)
    let tile = sourceFolder.appendingPathComponent("tiles/13/1706/3108.pbf")
    try manager.createDirectory(at: tile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try vector.write(to: tile)
    let package = APRSOfflineMapPackage(id: UUID(), name: "Fixture Denver",
        bounds: .init(south: 39.70, north: 39.85, west: -105.05, east: -104.90), minZoom: 0, maxZoom: 13,
        tileCount: 1, byteCount: Int64(vector.count), downloadedAt: Date(),
        sourceTemplate: "https://tiles.openfreemap.org/planet/test/{z}/{x}/{y}.pbf")
    let source = APRSOfflineTileSource(package: package, directory: sourceFolder)
    try checks.require(package.valid, "Bundled source package is invalid")
    let map = MKMapView(frame: .init(x: 0, y: 0, width: 640, height: 400))
    let coordinator = HDWeatherMapView.Coordinator()
    map.delegate = coordinator
    defer { map.delegate = nil; map.removeOverlays(map.overlays) }
    let first = frame()
    var parent = HDWeatherMapView(frames: [first], offlineSources: [source])
    coordinator.update(map, parent: parent)
    try checks.require(map.overlays.count == 2, "Basemap/weather overlay count wrong")
    let originalTile = map.overlays.first as! APRSOfflineMapTileOverlay
    try checks.require(originalTile.canReplaceMapContent, "Offline basemap allows online fallback")
    try checks.require(originalTile.raster(z: 13, x: 1706, y: 3108) != nil, "Real downloaded vector source did not rasterize")
    try checks.require(map.overlays.last is HDWeatherImageOverlay, "Received image not above downloaded map")
    let custom = MKCoordinateRegion(center: .init(latitude: 40, longitude: -90), span: .init(latitudeDelta: 2, longitudeDelta: 3))
    parent.requestedRegion = custom
    coordinator.update(map, parent: parent)
    let camera = map.region
    parent = HDWeatherMapView(frames: [frame()], offlineSources: [source], requestedRegion: custom)
    coordinator.update(map, parent: parent)
    try checks.require(abs(map.region.span.latitudeDelta - camera.span.latitudeDelta) < 0.001, "New timestamp reset camera")
    var replacement = package; replacement.name = "Updated map source"
    parent.offlineSources = [.init(package: replacement, directory: sourceFolder)]
    coordinator.update(map, parent: parent)
    try checks.require(originalTile.raster(z: 13, x: 1706, y: 3108) == nil, "Replaced offline loader was not cancelled")
    try checks.require(map.overlays.first is APRSOfflineMapTileOverlay && map.overlays.last is HDWeatherImageOverlay, "Basemap switch covered received image")
    parent.offlineSources = []
    coordinator.update(map, parent: parent)
    let missingTile = map.overlays.first as! APRSOfflineMapTileOverlay
    try checks.require(missingTile.canReplaceMapContent && missingTile.raster(z: 13, x: 1706, y: 3108) == nil,
        "No downloaded coverage must remain an offline placeholder")
    // The native map remains detached. The runner also denies IP networking,
    // so testing this mode transition cannot fetch Apple's online map tiles.
    parent.offlineSources = nil
    coordinator.update(map, parent: parent)
    try checks.require(map.overlays.count == 1 && map.overlays.first is HDWeatherImageOverlay, "Online transition removed received image")
    parent = HDWeatherMapView(frames: [first, frame(west: -80, east: -70)], offlineSources: [])
    coordinator.update(map, parent: parent)
    try checks.require(map.overlays.filter { $0 is HDWeatherImageOverlay }.count == 2, "Traffic mosaic lost a tile")
    let emptyRegion = MKCoordinateRegion(center: .init(latitude: 39.75, longitude: -104.99),
        span: .init(latitudeDelta: 0.1, longitudeDelta: 0.1))
    parent = HDWeatherMapView(frames: [], offlineSources: [source], requestedRegion: emptyRegion)
    coordinator.update(map, parent: parent)
    try checks.require(map.overlays.count == 1 && map.overlays.first is APRSOfflineMapTileOverlay,
        "Downloaded map cannot display before weather or traffic images arrive")
    try checks.require(abs(map.region.center.latitude - emptyRegion.center.latitude) < 0.001
        && abs(map.region.center.longitude - emptyRegion.center.longitude) < 0.001,
        "Show on Map did not move an empty-category map to the requested saved area")

    // In a downward-Y map context, the source PNG's northern row stays red.
    let pixels: [UInt8] = [255, 0, 0, 255, 255, 0, 0, 255, 0, 0, 255, 255, 0, 0, 255, 255]
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    let image = CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let imageOverlay = HDWeatherImageOverlay(image: image,
        segment: .init(mapRect: .init(x: 0, y: 0, width: 16, height: 16), imageStart: 0, imageWidth: 1))
    let renderer = HDWeatherImageRenderer(overlay: imageOverlay)
    let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.translateBy(x: 0, y: 16); context.scaleBy(x: 1, y: -1)
    renderer.draw(imageOverlay.boundingMapRect, zoomScale: 1, in: context)
    let rendered = context.data!.assumingMemoryBound(to: UInt8.self)
    let top = (3 * 16 + 8) * 4, bottom = (12 * 16 + 8) * 4
    try checks.require(rendered[top] > rendered[top + 2] && rendered[bottom + 2] > rendered[bottom], "PNG flipped north to south")

    let suite = "Skywave.HDWeatherMapCheck.\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let radio = FixtureRadio(), transport = FixtureTransport()
    let link = BBLinkAPRSSession(transport: transport, preferences: preferences, startTimers: false)
    let bluetooth = MacKenwoodBluetoothAPRS(link: link, preferences: preferences, observesSleep: false)
    let usb = KenwoodRemoteAPRS(inbox: APRSMessageInbox(historyURL: nil, preferences: preferences), preferences: preferences)
    let database = temporary.appendingPathComponent("pins.sqlite")
    func session() -> RadioSession {
        RadioSession(radio: radio, preferences: preferences, pinDatabaseURL: database,
            transmissionFolder: temporary.appendingPathComponent("clips"), channelActivityURL: temporary.appendingPathComponent("activity.sqlite"),
            kenwoodBluetoothAPRS: bluetooth, kenwoodRemoteAPRS: usb,
            aprsIS: MacAPRSISService(preferences: preferences, observesLifecycle: false))
    }
    let desk = session()
    let station = PinnedStation(frequency: 94_900_000, mode: .hdRadio, name: "Fixture HERE station")
    desk.togglePin(station)
    try checks.require(desk.pinError == nil && desk.isPinned(station), "HD station pin was not saved through Receiver Desk APIs")
    let defaultProfile = desk.activeProfileID
    try desk.createProfile(name: "Field site")
    let fieldProfile = desk.activeProfileID
    try checks.require(fieldProfile != defaultProfile && desk.pinnedStations.isEmpty, "HD station leaked into another location profile")
    let fieldStation = PinnedStation(frequency: station.frequency, mode: .hdRadio, name: "Field HERE station")
    desk.togglePin(fieldStation)
    let reopened = session()
    try checks.require(reopened.activeProfileID == fieldProfile && reopened.pinnedStations.first?.name == fieldStation.name,
        "Active location and HD pins did not survive session reload")
    reopened.selectProfile(defaultProfile)
    try checks.require(reopened.pinnedStations.count == 1 && reopened.pinnedStations[0].name == station.name,
        "Receiver Desk and HD controls did not share the original location's pins")
    desk.selectProfile(defaultProfile)

    var history = HDWeatherHistory()
    for (index, sparse) in [false, true].enumerated() {
        history.accept(type: 13, sequence: index, timestamp: Date().timeIntervalSince1970 + Double(index),
            north: 45, west: -100, south: 30, east: -80, name: sparse ? "sparse.png" : "transparent.png", data: generatedPNG(sparse: sparse))
    }
    try checks.require(history.frames.count == 2 && history.frames[0].isFullyTransparent && history.frames[1].visiblePixelCount == 256,
        "Synthetic image fixtures did not exercise production alpha analysis")
    for size in [CGSize(width: 950, height: 650), CGSize(width: 1000, height: 800)] {
        for (index, frame) in history.frames.enumerated() {
            let host = NSHostingView(rootView: ImageFixture(session: desk, frame: frame, size: size).defaultAppStorage(preferences))
            let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; window.appearance = NSAppearance(named: .aqua)
            window.alphaValue = 0.01; window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(180))
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let imageData = bitmap.representation(using: .png, properties: [:])!
            let name = "image-\(index == 0 ? "transparent" : "sparse")-\(Int(size.width))x\(Int(size.height))"
            try imageData.write(to: output.appendingPathComponent(name + ".png"))
            try checks.require(host.bounds.size == size && imageData.count > 5_000, "Native image fixture was clipped or not rendered: \(name)")
            var light = 0, dark = 0, blue = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.genericRGB) else { continue }
                    let red = color.redComponent, green = color.greenComponent, value = color.blueComponent
                    if abs(red - green) < 0.01 && abs(green - value) < 0.01 {
                        if (0.92...0.96).contains(red) { light += 1 }
                        if (0.81...0.85).contains(red) { dark += 1 }
                    }
                    if value - red > 0.4 && green - red > 0.15 { blue += 1 }
                }
            }
            try checks.require(light > 1_000 && dark > 1_000, "Image Only transparency grid was not visible: \(name)")
            if index == 1 { try checks.require(blue > 100, "Sparse broadcast pixels disappeared: \(name)") }
            window.contentView = nil; window.close()
        }
    }
    let fixtureTransport = FixtureMaps()
    let savedMaps = APRSOfflineMapStore(directory: temporary.appendingPathComponent("full-window-maps"),
        preferences: preferences, transport: fixtureTransport)
    savedMaps.useOfflineMaps = true
    radio.state.hd.weather = history
    radio.state.hd.station = station.name
    radio.state.hd.synchronized = true
    radio.state.running = true
    for size in [CGSize(width: 950, height: 650), CGSize(width: 1000, height: 800)] {
        radio.state.hd.weather = history
        let host = NSHostingView(rootView: HDWeatherView(session: desk, maps: savedMaps)
            .defaultAppStorage(preferences).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.appearance = NSAppearance(named: .darkAqua)
        window.alphaValue = 0.01; window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        guard let imageOnly = accessibleElement("Image Only", in: host) else {
            throw FixtureFailure(description: "Full production window did not expose the Image Only segment to local accessibility")
        }
        let activated = activateSegment("Image Only", in: host, window: window)
        try checks.require(activated, "Image Only segment could not be activated in the production window")
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = bitmap.representation(using: .png, properties: [:])!
        let name = "window-image-only-\(Int(size.width))x\(Int(size.height)).png"
        try data.write(to: output.appendingPathComponent(name))
        try checks.require(host.bounds.size == size && data.count > 5_000, "Full production window did not render at \(size)")
        var gridPixels = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.genericRGB) else { continue }
                if (0.81...0.85).contains(color.redComponent)
                    && abs(color.redComponent - color.greenComponent) < 0.01
                    && abs(color.greenComponent - color.blueComponent) < 0.01 { gridPixels += 1 }
            }
        }
        try checks.require(gridPixels > 1_000, "Image Only action did not expose the production window's transparency grid")
        let originalSegmentFrame = imageOnly.accessibilityFrame()
        var refreshed = history
        let timestamp = Date().timeIntervalSince1970
        for tile in 0..<8 {
            refreshed.accept(type: 8, sequence: tile, timestamp: timestamp, north: 40,
                west: -105 + Double(tile) / 10, south: 39, east: -104.9 + Double(tile) / 10,
                name: "traffic-\(tile).png", data: generatedPNG(sparse: true))
        }
        for sample in 0..<4 {
            for index in 0..<3 {
                refreshed.accept(type: 13, sequence: sample, timestamp: timestamp + Double(sample * 3 + index + 1),
                    north: 45, west: -100, south: 30, east: -80,
                    name: "refresh-\(sample)-\(index).png", data: generatedPNG(sparse: true))
            }
            refreshed.accept(type: 8, sequence: sample, timestamp: timestamp + Double(sample + 1), north: 40,
                west: -104 + Double(sample) / 10, south: 39, east: -103.9 + Double(sample) / 10,
                name: "new-traffic-\(sample).png", data: generatedPNG(sparse: true))
            radio.state.hd.weather = refreshed
            radio.state.hd.synchronized = sample.isMultiple(of: 2)
            // Cross a production 250ms snapshot tick with changed counts/status.
            try await Task.sleep(for: .milliseconds(330))
            host.layoutSubtreeIfNeeded()
            let kind = (sample == 1 || sample == 2) ? "Traffic (\(refreshed.trafficFrames.count) tiles)" : "Weather (\(refreshed.frames.count))"
            let display = sample < 2 ? "Map" : "Image Only"
            try checks.require(activateSegment(kind, in: host, window: window), "Refreshed image-category control could not activate: \(kind), sample \(sample), \(size)")
            try checks.require(activateSegment(display, in: host, window: window), "Refreshed display control could not activate")
            try await Task.sleep(for: .milliseconds(80))
            host.layoutSubtreeIfNeeded()
            guard let displayElement = accessibleElement("Image Only", in: host),
                  let imagesElement = accessibleElement(kind, in: host) else {
                throw FixtureFailure(description: "Refresh removed a picker accessibility segment")
            }
            let displayFrame = displayElement.accessibilityFrame(), imagesFrame = imagesElement.accessibilityFrame()
            try checks.require((15...32).contains(displayFrame.height) && (15...32).contains(imagesFrame.height),
                "Counter/status refresh expanded a picker row vertically")
            try checks.require(abs(displayFrame.midY - originalSegmentFrame.midY) < 2
                && abs(displayFrame.midY - imagesFrame.midY) < 2,
                "Counter/status refresh moved or misaligned the Images/Display row")
            if sample == 1 || sample == 3 {
                host.displayIfNeeded()
                let capture = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: capture)
                let name = "window-label-refresh-dark-\(sample == 1 ? "map" : "image")-\(Int(size.width))x\(Int(size.height)).png"
                try capture.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
            }
        }
        window.contentView = nil; window.close()
    }
    let downloadRequests = await fixtureTransport.requests
    try checks.require(downloadRequests == 0, "Full production window attempted a map download")
    desk.togglePin(station)
    let removed = session()
    try checks.require(!removed.isPinned(station), "Removing an HD pin did not persist")
    removed.selectProfile(fieldProfile)
    try checks.require(removed.isPinned(fieldStation), "Removing another location's pin affected the field location")
    try checks.require(radio.operations == 0 && transport.operations == 0, "Rendering or pin management opened a radio route")
    print("PASS: \(checks.count) native HD Weather/Traffic assertions: real offline tile loader, geographic bounds/dateline/camera/mosaic/order/cancellation/north-up drawing, transparent and sparse Image Only renders, native full-window display actions and four timed dark-appearance picker-layout refreshes at each of 950×650 and 1000×800, Receiver Desk profile/pin persistence. No hardware route or download was started. Screenshots: \(output.path)")
}

@_cdecl("hd_weather_map_check_main") func hdWeatherMapCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false, result: Int32 = 1
        Task { @MainActor in
            defer { finished = true }
            do { try await runChecks(); result = 0 }
            catch { print("FAIL: HD Weather/Traffic native checks: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
