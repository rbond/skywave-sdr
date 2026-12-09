import AppKit
import CoreGraphics
import ImageIO
import MapKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class OfflineMapViewState {
    var camera = MapCameraPosition.automatic
    var selection: String?
    var following: String? = "N0DEMO"
    var gestures = 0
    var visibleRegion: MKCoordinateRegion?
}

@_cdecl("aprs_offline_map_view_check_main") func aprsOfflineMapViewCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false, status: Int32 = 0
        Task { @MainActor in
            do {
                var count = 0
                func check(_ condition: @autoclosure () -> Bool, _ message: String) {
                    precondition(condition(), message); count += 1
                }
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SkywaveOfflineViewQA-\(UUID())", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                let fixture13 = try Data(contentsOf: URL(fileURLWithPath: "Tests/APRSOfflineVectorCheck/Fixtures/denver-13-1706-3108.pbf"))
                let fixture9 = try Data(contentsOf: URL(fileURLWithPath: "Tests/APRSOfflineVectorCheck/Fixtures/denver-9-106-194.pbf"))
                func source(_ name: String, maxZoom: Int, date: Double) throws -> APRSOfflineTileSource {
                    let package = APRSOfflineMapPackage(id: UUID(), name: name,
                        bounds: .init(south: 39.7, north: 39.8, west: -105.1, east: -104.8),
                        minZoom: 0, maxZoom: maxZoom, tileCount: 1, byteCount: 1,
                        downloadedAt: Date(timeIntervalSince1970: date),
                        sourceTemplate: "https://tiles.openfreemap.org/planet/20261201_000001_pt/{z}/{x}/{y}.pbf")
                    let folder = directory.appendingPathComponent(package.id.uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    return .init(package: package, directory: folder)
                }
                func write(_ bytes: Data, source: APRSOfflineTileSource, z: Int, x: Int, y: Int) throws -> URL {
                    let path = source.directory.appendingPathComponent("tiles/\(z)/\(x)/\(y).pbf")
                    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try bytes.write(to: path); return path
                }
                func dimensions(_ data: Data?) -> (Int, Int)? {
                    guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
                          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
                    return (image.width, image.height)
                }
                func tile(_ overlay: APRSOfflineMapTileOverlay, z: Int, x: Int, y: Int) async -> Data? {
                    await withCheckedContinuation { continuation in
                        overlay.loadTile(at: .init(x: x, y: y, z: z, contentScaleFactor: 2)) { data, error in
                            precondition(error == nil); continuation.resume(returning: data)
                        }
                    }
                }
                let high = try source("Older street detail", maxZoom: 13, date: 100)
                let low = try source("Newer overview", maxZoom: 9, date: 200)
                let highFile = try write(fixture13, source: high, z: 13, x: 1706, y: 3108)
                _ = try write(fixture9, source: low, z: 9, x: 106, y: 194)
                let overlay = APRSOfflineMapTileOverlay(sources: [low, high])
                check(overlay.canReplaceMapContent, "Downloaded basemap uses an opaque replacement layer")
                check(overlay.urlTemplate == nil, "Offline layer has no remote URL template")
                check(APRSOfflineMapTileOverlay.validTile(z: 0, x: 0, y: 0), "World tile path is valid")
                check(!APRSOfflineMapTileOverlay.validTile(z: -1, x: 0, y: 0), "Negative zoom is rejected before shifts")
                check(!APRSOfflineMapTileOverlay.validTile(z: 30, x: 0, y: 0), "Excess zoom is rejected before shifts")
                check(!APRSOfflineMapTileOverlay.validTile(z: 13, x: -1, y: 0)
                    && !APRSOfflineMapTileOverlay.validTile(z: 13, x: 8192, y: 0), "Out-of-world tile coordinates are rejected")
                let expected = try APRSOfflineVectorTile.render(fixture13, tileZoom: 13)
                let exact = overlay.raster(z: 13, x: 1706, y: 3108)
                check(exact == expected, "Higher-resolution package wins over newer overview data")
                let crop = overlay.raster(z: 14, x: 3413, y: 6217)
                check(dimensions(crop)?.0 == 512 && dimensions(crop)?.1 == 512 && crop != exact,
                    "Zooming above downloaded detail crops a saved parent tile")
                let delivered = await tile(overlay, z: 13, x: 1706, y: 3108)
                check(delivered == exact, "Asynchronous serial loader supplies the same saved raster")
                try FileManager.default.removeItem(at: highFile)
                let cached = await tile(overlay, z: 13, x: 1706, y: 3108)
                check(dimensions(cached)?.0 == 512, "Cache or saved-parent fallback remains valid when detailed backing data is removed")
                let fallback = APRSOfflineMapTileOverlay(sources: [low, high]).raster(z: 13, x: 1706, y: 3108)
                check(dimensions(fallback)?.0 == 512 && fallback != exact, "Missing detail falls back only to an available saved parent")
                _ = try write(Data([1, 2, 3]), source: high, z: 13, x: 1706, y: 3108)
                check(APRSOfflineMapTileOverlay(sources: [high]).raster(z: 13, x: 1706, y: 3108) == nil,
                    "Corrupt saved protobuf is not drawn or sent to a network fallback")
                _ = try write(Data(repeating: 0, count: APRSOfflineMapTileOverlay.maximumTileBytes + 1), source: high, z: 13, x: 1706, y: 3108)
                check(APRSOfflineMapTileOverlay(sources: [high]).raster(z: 13, x: 1706, y: 3108) == nil,
                    "Oversized saved tile is refused before loading/decoding")
                let missing = await tile(APRSOfflineMapTileOverlay(sources: []), z: 13, x: 1706, y: 3108)
                check(dimensions(missing)?.0 == 256 && dimensions(missing)?.1 == 256, "Missing coverage produces a local opaque placeholder")
                overlay.cancelPendingLoads()
                let cancelled = await tile(overlay, z: 13, x: 1706, y: 3108)
                check(dimensions(cancelled)?.0 == 256, "Cancelling/deleting a package clears raster use and returns a local placeholder")
                check(overlay.raster(z: 13, x: 1706, y: 3108) == nil, "Cancelled overlay cannot reopen its downloaded data")
                let bounds = high.package.bounds
                check(APRSOfflineMapTileOverlay.intersectsRequestedTile(z: 13, x: 1706, y: 3108, bounds: bounds),
                    "Requested street tile intersects the downloaded area")
                check(!APRSOfflineMapTileOverlay.intersectsRequestedTile(z: 13, x: 0, y: 0, bounds: bounds),
                    "An unrelated requested tile cannot borrow broad ancestors outside the downloaded area")
                let crossing = APRSOfflineBounds(south: -1, north: 1, west: 179, east: -179)
                check(APRSOfflineMapTileOverlay.intersectsRequestedTile(z: 8, x: 0, y: 127, bounds: crossing)
                    && APRSOfflineMapTileOverlay.intersectsRequestedTile(z: 8, x: 255, y: 127, bounds: crossing),
                    "Downloaded date-line regions cover both east and west tile edges")
                check(!APRSOfflineMapTileOverlay.intersectsRequestedTile(z: 8, x: 128, y: 127, bounds: crossing),
                    "A date-line download does not claim prime-meridian coverage")

                let now = Date.now
                let radio = APRSReceiveSource(kind: .bbLink), internet = APRSReceiveSource(kind: .aprsIS)
                var history = APRSStationHistory()
                history.receive(APRSPacket(tnc2: "N0DEMO>APRS:!3945.00N/10459.40W>Car", time: now.addingTimeInterval(-100))!.received(on: radio))
                history.receive(APRSPacket(tnc2: "N0DEMO>APRS:!3946.00NR10458.40W_000/000t071", time: now)!.received(on: internet))
                var filter = APRSMapFilter(); filter.input = .rf
                let filtered = filter.mappedStations(from: Array(history.stations.values), at: now)[0]
                let item = APRSOfflineMapItem(station: filtered, isOld: true)
                check(item.symbol == "/>" && !item.isInternet && item.receivedVia == radio,
                    "Offline pin keeps the displayed RF symbol and input instead of the newer Internet weather")
                check(item.isOld && item.trail.last == item.position, "Offline pin retains the caller's age/trail projection")
                check(item.accessibilityDescription.contains("Car") && item.accessibilityDescription.contains("B.B. Link"),
                    "Offline annotation accessibility includes the original symbol and position source")
                let legacy = RemoteAPRSStation(id: "LEGACY", source: "N0PEER", heardAt: now,
                    latitude: nil, longitude: nil, positionAt: nil, detail: ">No coordinate", weather: "")
                check(APRSOfflineMapItem(station: legacy).position == nil, "A legacy missing coordinate is not fabricated")

                let state = OfflineMapViewState()
                @MainActor func presentation(_ items: [APRSOfflineMapItem] = [item]) -> APRSOfflineMap {
                    .init(camera: Binding(get: { state.camera }, set: { state.camera = $0 }),
                        selection: Binding(get: { state.selection }, set: { state.selection = $0 }),
                        items: items, sources: [low], onUserGesture: {
                            state.gestures += 1; state.following = nil
                        }, onVisibleRegionChange: { state.visibleRegion = $0 })
                }
                state.camera = .region(.init(center: .init(latitude: 39.75, longitude: -104.99),
                    span: .init(latitudeDelta: 0.1, longitudeDelta: 0.1)))
                let coordinator = APRSOfflineMapCoordinator(parent: presentation())
                let map = coordinator.makeMap(); map.frame = .init(x: 0, y: 0, width: 400, height: 300)
                let window = NSWindow(contentRect: map.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = map; window.alphaValue = 0; window.orderFront(nil)
                defer { coordinator.dismantle(map); window.contentView = nil; window.close() }
                try await Task.sleep(for: .milliseconds(350))
                check(map.annotations.filter { !($0 is MKUserLocation) }.count == 1, "Only the filtered/capped input item becomes an annotation")
                check(!map.showsUserLocation, "Offline map never starts a location observation")
                check(map.overlays.contains { $0 is APRSOfflineMapTileOverlay }, "Native map has the disk-only tile renderer")
                check(state.gestures == 0, "Programmatic initialization and layout must not cancel following as a user gesture")
                coordinator.beginUserGesture()
                check(state.following == nil && state.gestures > 0, "Native pan callback cancels follow explicitly without a synthetic positionedByUser flag")
                map.setRegion(.init(center: .init(latitude: 39.78, longitude: -104.96),
                    span: .init(latitudeDelta: 0.05, longitudeDelta: 0.05)), animated: false)
                try await Task.sleep(for: .milliseconds(150))
                let userRegion = map.region
                coordinator.update(map, parent: presentation())
                check(abs(map.region.center.latitude - userRegion.center.latitude) < 0.000001
                    && abs(map.region.center.longitude - userRegion.center.longitude) < 0.000001,
                    "A display refresh cannot snap the map back to an obsolete camera request")
                state.selection = item.id; coordinator.update(map, parent: presentation())
                check(map.selectedAnnotations.contains { $0.title == item.id }, "Existing selection binding selects the native station annotation")
                state.camera = .region(.init(center: .init(latitude: 39.70, longitude: -105.0),
                    span: .init(latitudeDelta: 0.1, longitudeDelta: 0.1)))
                coordinator.update(map, parent: presentation())
                try await Task.sleep(for: .milliseconds(150))
                check(abs(map.region.center.latitude - 39.70) < 0.001, "Fit/follow programmatic camera commands reach the native map")
                check(state.visibleRegion != nil, "Native viewport is reported for choosing the next download area")
                state.camera = .region(.init(center: .init(latitude: 39.75, longitude: -104.99),
                    span: .init(latitudeDelta: 0.04, longitudeDelta: 0.04)))
                coordinator.update(map, parent: presentation())
                try await Task.sleep(for: .milliseconds(400))
                map.layoutSubtreeIfNeeded()
                guard let annotation = map.annotations.first(where: { !($0 is MKUserLocation) }),
                      let view = map.view(for: annotation) else {
                    preconditionFailure("Selected station has no onscreen native annotation view")
                }
                check(view.bounds.width > 0 && view.bounds.height > 0 && !view.isHidden,
                    "Selected station has a visible native annotation view with nonzero bounds")
                let historyEncoder = JSONEncoder(); historyEncoder.outputFormatting = [.sortedKeys]
                let retainedBeforeSelection = try historyEncoder.encode(history)
                let coordinateBeforeSelection = annotation.coordinate
                check(view.accessibilityPerformPress() && state.selection == nil
                    && !map.selectedAnnotations.contains { $0 === annotation },
                    "Activating the selected offline marker clears both the binding and native annotation selection")
                coordinator.update(map, parent: presentation())
                check(view.accessibilityPerformPress() && state.selection == item.id
                    && map.selectedAnnotations.contains { $0 === annotation },
                    "Activating the same offline marker again restores its binding and native annotation selection")
                coordinator.update(map, parent: presentation())

                // A native didSelect callback is queued. Clear that selection before it runs;
                // the older callback must not resurrect the card after an explicit dismissal.
                _ = view.accessibilityPerformPress()
                map.selectAnnotation(annotation, animated: false)
                state.selection = item.id
                _ = view.accessibilityPerformPress()
                try await Task.sleep(for: .milliseconds(150))
                check(state.selection == nil && !map.selectedAnnotations.contains { $0 === annotation },
                    "A queued native selection cannot restore a marker after an explicit accessibility dismissal")
                _ = view.accessibilityPerformPress()
                coordinator.update(map, parent: presentation())

                // Queue both events before dispatch: MapKit can track mouse-up inside mouse-down.
                // Fetching through NSApplication also exercises the coordinator's local event monitor.
                @MainActor func clickMarker() {
                    let location = view.convert(.init(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        let event = NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                        NSApp.postEvent(event, atStart: false)
                    }
                    for _ in 0..<2 {
                        if let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp],
                            until: Date().addingTimeInterval(0.1), inMode: .default, dequeue: true) {
                            NSApp.sendEvent(event)
                        }
                    }
                }
                clickMarker()
                try await Task.sleep(for: .milliseconds(200))
                check(state.selection == nil && !map.selectedAnnotations.contains { $0 === annotation },
                    "Clicking an already selected offline marker again collapses its selection")
                coordinator.update(map, parent: presentation())
                // First-click selection is owned by MapKit. The hidden test window cannot
                // become key, so use its native selection API to exercise that delegate path.
                map.selectAnnotation(annotation, animated: false)
                try await Task.sleep(for: .milliseconds(200))
                check(state.selection == item.id && map.selectedAnnotations.contains { $0 === annotation },
                    "MapKit can select the same offline marker again after a repeated-click dismissal")
                coordinator.update(map, parent: presentation())
                let retainedAfterSelection = try historyEncoder.encode(history)
                check(presentation().items == [item] && retainedAfterSelection == retainedBeforeSelection
                    && map.annotations.filter { !($0 is MKUserLocation) }.count == 1
                    && annotation.coordinate.latitude == coordinateBeforeSelection.latitude
                    && annotation.coordinate.longitude == coordinateBeforeSelection.longitude,
                    "Repeated selection changes no display item, retained history, coordinate or annotation inventory")
                if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    if let png = bitmap.representation(using: .png, properties: [:]) {
                        try png.write(to: URL(fileURLWithPath: ".build/offline-map-view/native-annotation.png"))
                    }
                }
                if let bitmap = map.bitmapImageRepForCachingDisplay(in: map.bounds) {
                    map.cacheDisplay(in: map.bounds, to: bitmap)
                    if let png = bitmap.representation(using: .png, properties: [:]) {
                        try png.write(to: URL(fileURLWithPath: ".build/offline-map-view/native-map.png"))
                    }
                }
                check(!APRSOfflineMapCoordinator.validRegion(.init(center: .init(latitude: .nan, longitude: 0),
                    span: .init(latitudeDelta: 1, longitudeDelta: 1))), "Non-finite camera commands are rejected")
                _ = view.accessibilityPerformPress()
                map.selectAnnotation(annotation, animated: false)
                coordinator.dismantle(map)
                try await Task.sleep(for: .milliseconds(150))
                check(state.selection == nil, "A queued native selection cannot update the binding after the map is dismantled")
                _ = view.accessibilityPerformPress()
                check(state.selection == nil, "An old annotation accessibility callback cannot reactivate a dismantled map")
                print("PASS: \(count) offline map renderer assertions; disk-only exact/parent/cache behavior, corrupt/missing/deleted tiles, source/symbol projection, native camera/selection, repeated-marker mouse dismissal/accessibility toggle and gesture cancellation. No physical radio or public tile service used. First-click mouse selection in a key window and iPhone touch/VoiceOver remain device checks.")
            } catch { print("FAIL: \(error)"); status = 1 }
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return status
    }
}
