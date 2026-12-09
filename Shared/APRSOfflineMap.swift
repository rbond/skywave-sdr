import CoreGraphics
import CoreText
import ImageIO
import MapKit
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A display-only copy of the positions already selected by the map's filters.
/// Neither initializer can connect a source, change a history or select a sender.
struct APRSOfflineMapItem: Identifiable, Equatable, Sendable {
    let id: String
    let position: APRSPosition?
    let symbol: String?
    let receivedVia: APRSReceiveSource?
    let trail: [APRSPosition]
    let isOld: Bool
    var submittedBeacon: APRSSubmittedBeacon? = nil
    var submittedOnMac = false

    init(station: APRSStationHistory.Station, isOld: Bool = false) {
        id = station.id; position = station.position; symbol = station.positionSymbol
        receivedVia = station.positionReceivedVia
        trail = station.trail.map(\.position).filter(\.valid)
        self.isOld = isOld
    }

    init(station: RemoteAPRSStation, isOld: Bool = false) {
        id = station.id
        if let latitude = station.latitude, let longitude = station.longitude {
            position = APRSPosition(latitude: latitude, longitude: longitude)
        } else { position = nil }
        symbol = station.positionSymbol; receivedVia = station.positionReceivedVia
        trail = (station.trail ?? []).map { APRSPosition(latitude: $0.latitude, longitude: $0.longitude) }.filter(\.valid)
        self.isOld = isOld
    }

    init(submitted beacon: APRSSubmittedBeacon, isOld: Bool = false, throughMac: Bool = false) {
        id = beacon.id; position = beacon.position; symbol = beacon.symbol
        receivedVia = nil; trail = []; self.isOld = isOld; submittedBeacon = beacon; submittedOnMac = throughMac
    }

    var displayLabel: String {
        submittedBeacon.map { $0.source + " · Submitted " + (submittedOnMac ? "on Mac" : "here") } ?? id
    }
    var isInternet: Bool { receivedVia?.isRF == false }
    var accessibilityDescription: String {
        let description = symbol.flatMap { APRSSymbol(rawValue: $0) }?.accessibilityDescription ?? "APRS symbol not recorded"
        if submittedBeacon != nil { return "\(displayLabel), \(description), reception not confirmed" }
        return "\(id), \(description), position input: \(receivedVia?.label ?? "not recorded")\(isOld ? ", older position" : "")"
    }
}

/// The offline presentation uses the same bindings as the online SwiftUI map.
/// User gestures have an explicit callback: MapCameraPosition.positionedByUser
/// is read-only and cannot be manufactured by a native map bridge.
@MainActor struct APRSOfflineMap: View {
    @Binding var camera: MapCameraPosition
    @Binding var selection: String?
    let items: [APRSOfflineMapItem]
    let sources: [APRSOfflineTileSource]
    let onUserGesture: () -> Void
    let onVisibleRegionChange: (MKCoordinateRegion) -> Void

    var body: some View {
        APRSOfflineNativeMap(parent: self)
            .accessibilityLabel("Downloaded APRS map")
    }
}

#if os(macOS)
private typealias APRSOfflineMapRepresentable = NSViewRepresentable
#else
private typealias APRSOfflineMapRepresentable = UIViewRepresentable
#endif

@MainActor private struct APRSOfflineNativeMap: APRSOfflineMapRepresentable {
    var parent: APRSOfflineMap
    func makeCoordinator() -> APRSOfflineMapCoordinator { APRSOfflineMapCoordinator(parent: parent) }

    #if os(macOS)
    func makeNSView(context: Context) -> MKMapView { context.coordinator.makeMap() }
    func updateNSView(_ map: MKMapView, context: Context) { context.coordinator.update(map, parent: parent) }
    static func dismantleNSView(_ map: MKMapView, coordinator: APRSOfflineMapCoordinator) { coordinator.dismantle(map) }
    #else
    func makeUIView(context: Context) -> MKMapView { context.coordinator.makeMap() }
    func updateUIView(_ map: MKMapView, context: Context) { context.coordinator.update(map, parent: parent) }
    static func dismantleUIView(_ map: MKMapView, coordinator: APRSOfflineMapCoordinator) { coordinator.dismantle(map) }
    #endif
}

@MainActor final class APRSOfflineMapCoordinator: NSObject, MKMapViewDelegate {
    private var parent: APRSOfflineMap
    private var sources: [APRSOfflineTileSource] = []
    private var tileOverlay: APRSOfflineMapTileOverlay?
    private var annotations: [String: APRSOfflineMapAnnotation] = [:]
    private var trails: [String: (item: APRSOfflineMapItem, overlay: MKPolyline)] = [:]
    private var trailStyles: [ObjectIdentifier: APRSOfflineMapItem] = [:]
    private var lastCamera: MapCameraPosition?
    private var cameraRevision = 0
    private var programmaticChange = false
    private var selectionChange = false
    private var repeatedSelectionID: String?
    #if os(macOS)
    private var eventMonitor: Any?
    private var selectionMouseDown: CGPoint?
    #else
    private weak var selectionTap: UITapGestureRecognizer?
    #endif

    init(parent: APRSOfflineMap) { self.parent = parent }

    func makeMap() -> MKMapView {
        let map = MKMapView()
        map.delegate = self
        map.pointOfInterestFilter = .excludingAll
        map.showsBuildings = false; map.showsTraffic = false; map.showsUserLocation = false
        map.showsCompass = true; map.showsScale = true
        map.isPitchEnabled = false
        #if os(macOS)
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .scrollWheel, .leftMouseDragged, .magnify, .rotate]) { [weak self, weak map] event in
            guard let self, let map, event.window === map.window else { return event }
            let point = map.convert(event.locationInWindow, from: nil)
            guard map.bounds.contains(point) else {
                if event.type == .leftMouseDragged || event.type == .leftMouseUp {
                    self.repeatedSelectionID = nil; self.selectionMouseDown = nil
                }
                return event
            }
            switch event.type {
            case .leftMouseDown:
                let id = self.annotationID(at: point, in: map)
                self.repeatedSelectionID = id == self.parent.selection ? id : nil
                self.selectionMouseDown = point
            case .leftMouseUp:
                defer { self.repeatedSelectionID = nil; self.selectionMouseDown = nil }
                if let id = self.repeatedSelectionID, let start = self.selectionMouseDown,
                   hypot(point.x - start.x, point.y - start.y) <= 4 {
                    self.clearRepeatedSelection(id, in: map)
                }
            default:
                self.repeatedSelectionID = nil
                self.beginUserGesture()
            }
            return event
        }
        #else
        // These observers recognize alongside MapKit without consuming touches.
        // They cancel following before a report arriving mid-pan can recenter.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(observeGesture(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(observeGesture(_:)))
        let rotate = UIRotationGestureRecognizer(target: self, action: #selector(observeGesture(_:)))
        for gesture in [pan, pinch, rotate] {
            gesture.delegate = self; gesture.cancelsTouchesInView = false
            map.addGestureRecognizer(gesture)
        }
        let tap = UITapGestureRecognizer(target: self, action: #selector(repeatedAnnotationTap(_:)))
        tap.delegate = self; tap.cancelsTouchesInView = false
        selectionTap = tap
        map.addGestureRecognizer(tap)
        #endif
        update(map, parent: parent)
        return map
    }

    private func annotationID(at point: CGPoint, in map: MKMapView) -> String? {
        #if os(macOS)
        var view = map.hitTest(map.convert(point, to: map.superview))
        #else
        var view = map.hitTest(point, with: nil)
        #endif
        while let current = view {
            if let pin = current as? MKAnnotationView,
               let annotation = pin.annotation as? APRSOfflineMapAnnotation { return annotation.item.id }
            view = current.superview
        }
        return nil
    }

    /// Run after MapKit's normal selection handling, without consuming a pan or first tap.
    private func clearRepeatedSelection(_ id: String, in map: MKMapView) {
        DispatchQueue.main.async { [weak self, weak map] in
            guard let self, let map, map.delegate === self, self.parent.selection == id else { return }
            self.selectionChange = true
            for annotation in map.selectedAnnotations where (annotation as? APRSOfflineMapAnnotation)?.item.id == id {
                map.deselectAnnotation(annotation, animated: false)
            }
            self.selectionChange = false
            self.parent.selection = nil
        }
    }

    private func activateAnnotation(_ id: String, in map: MKMapView) {
        guard map.delegate === self, let annotation = annotations[id] else { return }
        let next = APRSMapSelection.toggled(current: parent.selection, selecting: id)
        selectionChange = true
        if next == nil { map.deselectAnnotation(annotation, animated: false) }
        else { map.selectAnnotation(annotation, animated: false) }
        selectionChange = false
        parent.selection = next
    }

    func update(_ map: MKMapView, parent: APRSOfflineMap) {
        self.parent = parent
        if tileOverlay == nil || sources != parent.sources {
            tileOverlay?.cancelPendingLoads()
            if let tileOverlay { map.removeOverlay(tileOverlay) }
            sources = parent.sources
            let overlay = APRSOfflineMapTileOverlay(sources: sources)
            tileOverlay = overlay
            // Keep saved basemap below already installed reported trails.
            map.insertOverlay(overlay, at: 0, level: .aboveLabels)
        }
        let validItems = parent.items.filter { $0.position?.valid == true }
        let ids = Set(validItems.map(\.id))
        for id in Set(annotations.keys).subtracting(ids) {
            if let annotation = annotations.removeValue(forKey: id) { map.removeAnnotation(annotation) }
        }
        for item in validItems {
            if let annotation = annotations[item.id] {
                annotation.update(item)
                if let view = map.view(for: annotation) as? APRSOfflineMapAnnotationView {
                    view.configure(item: item, selected: item.id == parent.selection)
                }
            } else {
                let annotation = APRSOfflineMapAnnotation(item: item)
                annotations[item.id] = annotation
                map.addAnnotation(annotation)
            }
        }
        updateTrails(map, items: validItems)
        selectionChange = true
        let selectedAnnotations = map.selectedAnnotations.compactMap { $0 as? APRSOfflineMapAnnotation }
        for annotation in selectedAnnotations where annotation.item.id != parent.selection {
            map.deselectAnnotation(annotation, animated: false)
        }
        if let id = parent.selection, let annotation = annotations[id],
           !selectedAnnotations.contains(where: { $0.item.id == id }) {
            map.selectAnnotation(annotation, animated: false)
        }
        selectionChange = false
        if lastCamera != parent.camera {
            lastCamera = parent.camera
            applyCamera(map, camera: parent.camera, items: validItems)
        }
    }

    func dismantle(_ map: MKMapView) {
        cameraRevision += 1
        tileOverlay?.cancelPendingLoads()
        map.delegate = nil
        #if os(macOS)
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
        #endif
    }

    func beginUserGesture() {
        cameraRevision += 1; programmaticChange = false
        parent.onUserGesture()
    }

    private func applyCamera(_ map: MKMapView, camera: MapCameraPosition, items: [APRSOfflineMapItem]) {
        cameraRevision += 1; programmaticChange = true
        if let region = camera.region, Self.validRegion(region) {
            map.setRegion(region, animated: false)
        } else if let rect = camera.rect, !rect.isNull, !rect.isEmpty,
                  [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].allSatisfy(\.isFinite) {
            map.setVisibleMapRect(rect, animated: false)
        } else if let camera = camera.camera,
                  CLLocationCoordinate2DIsValid(camera.centerCoordinate),
                  camera.distance.isFinite, camera.distance > 0,
                  camera.heading.isFinite, camera.pitch.isFinite {
            map.setCamera(MKMapCamera(lookingAtCenter: camera.centerCoordinate, fromDistance: camera.distance,
                pitch: camera.pitch, heading: camera.heading), animated: false)
        } else {
            let targets = items.compactMap { item in item.position.map { APRSMapTarget(id: item.id, position: $0) } }
            if let region = APRSMapNavigation.region(fitting: targets) { map.setRegion(region, animated: false) }
            else if let source = sources.first, source.package.bounds.valid {
                let bounds = source.package.bounds
                let midpoint = bounds.west + bounds.longitudeSpan / 2
                let longitude = midpoint > 180 ? midpoint - 360 : midpoint
                map.setRegion(.init(center: .init(latitude: (bounds.south + bounds.north) / 2, longitude: longitude),
                    span: .init(latitudeDelta: bounds.north - bounds.south, longitudeDelta: bounds.longitudeSpan)), animated: false)
            } else {
                map.setRegion(.init(center: .init(latitude: 0, longitude: 0), span: .init(latitudeDelta: 140, longitudeDelta: 300)), animated: false)
            }
        }
        let revision = cameraRevision
        DispatchQueue.main.async { [weak self, weak map] in
            guard let self, let map, self.cameraRevision == revision else { return }
            self.programmaticChange = false
            self.publishRegion(map.region)
        }
    }

    static func validRegion(_ region: MKCoordinateRegion) -> Bool {
        CLLocationCoordinate2DIsValid(region.center)
            && region.span.latitudeDelta.isFinite && region.span.longitudeDelta.isFinite
            && region.span.latitudeDelta > 0 && region.span.latitudeDelta <= 180
            && region.span.longitudeDelta > 0 && region.span.longitudeDelta <= 360
    }

    private func publishRegion(_ region: MKCoordinateRegion) {
        guard Self.validRegion(region) else { return }
        let position = MapCameraPosition.region(region)
        // Remember writeback before changing the binding. A station refresh
        // must not reapply an old command and undo the user's pan/zoom.
        lastCamera = position
        parent.camera = position
        parent.onVisibleRegionChange(region)
    }

    func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
        if !programmaticChange { beginUserGesture() }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        let revision = cameraRevision
        let region = mapView.region
        DispatchQueue.main.async { [weak self] in
            guard let self, self.cameraRevision == revision else { return }
            self.programmaticChange = false; self.publishRegion(region)
        }
    }

    private func updateTrails(_ map: MKMapView, items: [APRSOfflineMapItem]) {
        let ids = Set(items.filter { $0.trail.count > 1 }.map(\.id))
        for id in Set(trails.keys).subtracting(ids) {
            if let old = trails.removeValue(forKey: id) {
                trailStyles.removeValue(forKey: ObjectIdentifier(old.overlay)); map.removeOverlay(old.overlay)
            }
        }
        for item in items where item.trail.count > 1 {
            if let existing = trails[item.id], existing.item.trail == item.trail,
               existing.item.isOld == item.isOld, existing.item.isInternet == item.isInternet { continue }
            if let old = trails.removeValue(forKey: item.id) {
                trailStyles.removeValue(forKey: ObjectIdentifier(old.overlay)); map.removeOverlay(old.overlay)
            }
            let coordinates = item.trail.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            let overlay = MKPolyline(coordinates: coordinates, count: coordinates.count)
            trails[item.id] = (item, overlay); trailStyles[ObjectIdentifier(overlay)] = item
            map.addOverlay(overlay, level: .aboveLabels)
        }
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
        if let tile = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: tile) }
        if let trail = overlay as? MKPolyline, let item = trailStyles[ObjectIdentifier(trail)] {
            let renderer = MKPolylineRenderer(polyline: trail)
            #if os(macOS)
            renderer.strokeColor = (item.isInternet ? NSColor.systemPurple : NSColor.systemCyan).withAlphaComponent(item.isOld ? 0.2 : 0.65)
            #else
            renderer.strokeColor = (item.isInternet ? UIColor.systemPurple : UIColor.systemCyan).withAlphaComponent(item.isOld ? 0.2 : 0.65)
            #endif
            renderer.lineWidth = 2
            return renderer
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        guard let annotation = annotation as? APRSOfflineMapAnnotation else { return nil }
        let view = (mapView.dequeueReusableAnnotationView(withIdentifier: "APRSOfflineStation") as? APRSOfflineMapAnnotationView)
            ?? APRSOfflineMapAnnotationView(annotation: annotation, reuseIdentifier: "APRSOfflineStation")
        view.annotation = annotation
        let id = annotation.item.id
        view.onActivate = { [weak self, weak mapView] in
            guard let self, let mapView else { return }
            self.activateAnnotation(id, in: mapView)
        }
        view.configure(item: annotation.item, selected: parent.selection == annotation.item.id)
        return view
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard !selectionChange, let annotation = view.annotation as? APRSOfflineMapAnnotation,
              parent.selection != annotation.item.id else { return }
        let id = annotation.item.id
        DispatchQueue.main.async { [weak self, weak mapView] in
            guard let self, let mapView, mapView.delegate === self,
                  mapView.selectedAnnotations.contains(where: { ($0 as? APRSOfflineMapAnnotation)?.item.id == id }) else { return }
            self.parent.selection = id
        }
    }

    func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
        guard !selectionChange, let annotation = view.annotation as? APRSOfflineMapAnnotation,
              parent.selection == annotation.item.id else { return }
        DispatchQueue.main.async { [weak self, weak mapView] in
            guard let self, let mapView, mapView.delegate === self,
                  self.parent.selection == annotation.item.id,
                  !mapView.selectedAnnotations.contains(where: { $0 is APRSOfflineMapAnnotation }) else { return }
            self.parent.selection = nil
        }
    }
}

#if !os(macOS)
extension APRSOfflineMapCoordinator: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === selectionTap, let map = gestureRecognizer.view as? MKMapView {
            let id = annotationID(at: touch.location(in: map), in: map)
            repeatedSelectionID = id == parent.selection ? id : nil
        }
        return true
    }
    @objc private func repeatedAnnotationTap(_ gesture: UITapGestureRecognizer) {
        defer { repeatedSelectionID = nil }
        guard gesture.state == .ended, let id = repeatedSelectionID,
              let map = gesture.view as? MKMapView else { return }
        clearRepeatedSelection(id, in: map)
    }
    @objc private func observeGesture(_ gesture: UIGestureRecognizer) {
        if gesture.state == .began { beginUserGesture() }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
}
#endif

private final class APRSOfflineMapAnnotation: NSObject, MKAnnotation {
    var item: APRSOfflineMapItem
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var title: String? { item.displayLabel }
    init(item: APRSOfflineMapItem) {
        self.item = item
        coordinate = .init(latitude: item.position!.latitude, longitude: item.position!.longitude)
    }
    func update(_ item: APRSOfflineMapItem) {
        self.item = item
        if let position = item.position,
           coordinate.latitude != position.latitude || coordinate.longitude != position.longitude {
            coordinate = .init(latitude: position.latitude, longitude: position.longitude)
        }
    }
}

private struct APRSOfflineMapPin: View {
    let item: APRSOfflineMapItem
    let selected: Bool
    var body: some View {
        VStack(spacing: 3) {
            APRSStationMapIcon(symbol: item.symbol, isSelected: selected)
                .overlay(alignment: .bottomTrailing) {
                    if item.isInternet || item.submittedBeacon != nil {
                        Image(systemName: item.submittedBeacon == nil ? "globe" : "paperplane.fill").font(.caption2.weight(.semibold))
                            .foregroundStyle(.purple).padding(2)
                            .background(.background, in: Circle()).offset(x: 3, y: 3)
                    }
                }
            Text(item.displayLabel).font(.caption2.monospaced()).lineLimit(1)
                .padding(.horizontal, 3).background(.background, in: RoundedRectangle(cornerRadius: 3))
        }
        .opacity(item.isOld ? 0.4 : 1)
        .frame(width: 146, height: 60)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor private final class APRSOfflineMapAnnotationView: MKAnnotationView {
    var onActivate: (() -> Void)?
    #if os(macOS)
    private var host: NSHostingView<APRSOfflineMapPin>?

    override func accessibilityPerformPress() -> Bool {
        guard let onActivate else { return super.accessibilityPerformPress() }
        onActivate()
        return true
    }
    #else
    private var host: UIHostingController<APRSOfflineMapPin>?

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return super.accessibilityActivate() }
        onActivate()
        return true
    }
    #endif

    func configure(item: APRSOfflineMapItem, selected: Bool) {
        frame.size = .init(width: 146, height: 60)
        centerOffset = .init(x: 0, y: 10)
        canShowCallout = false
        let content = APRSOfflineMapPin(item: item, selected: selected)
        #if os(macOS)
        if let host { host.rootView = content }
        else {
            let host = NSHostingView(rootView: content); self.host = host
            host.frame = bounds; host.autoresizingMask = [.width, .height]; addSubview(host)
        }
        setAccessibilityElement(true); setAccessibilityRole(.button)
        setAccessibilityLabel(item.accessibilityDescription)
        setAccessibilityValue(selected ? "Selected" : nil)
        #else
        if let host { host.rootView = content }
        else {
            let host = UIHostingController(rootView: content); self.host = host
            host.view.backgroundColor = .clear; host.view.frame = bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.view.isUserInteractionEnabled = false; addSubview(host.view)
        }
        isAccessibilityElement = true; accessibilityLabel = item.accessibilityDescription
        accessibilityTraits = selected ? [.button, .image, .selected] : [.button, .image]
        #endif
    }
}

/// Only complete downloaded packages enter this loader. It contains no URL
/// session or endpoint: missing/removed/corrupt tiles remain an opaque gap.
final class APRSOfflineMapTileOverlay: MKTileOverlay, @unchecked Sendable {
    private let sources: [APRSOfflineTileSource]
    private let cache = NSCache<NSString, NSData>()
    private let lock = NSLock()
    private var cancelled = false
    private static let queue = DispatchQueue(label: "com.skywave.aprs.offline-raster", qos: .userInitiated)
    static let maximumTileBytes = 2 * 1024 * 1024

    init(sources: [APRSOfflineTileSource]) {
        self.sources = sources.filter { $0.directory.isFileURL && $0.package.valid }.sorted {
            if $0.package.downloadedAt != $1.package.downloadedAt { return $0.package.downloadedAt > $1.package.downloadedAt }
            return $0.package.id.uuidString < $1.package.id.uuidString
        }
        super.init(urlTemplate: nil)
        minimumZ = 0; maximumZ = 22; tileSize = .init(width: 256, height: 256)
        canReplaceMapContent = true
        cache.totalCostLimit = 32 * 1024 * 1024; cache.countLimit = 192
    }

    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancelPendingLoads() { lock.lock(); cancelled = true; lock.unlock(); cache.removeAllObjects() }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, (any Error)?) -> Void) {
        let completion = APRSOfflineTileCompletion(result)
        let z = path.z, x = path.x, y = path.y
        Self.queue.async { [self] in
            guard !isCancelled, Self.validTile(z: z, x: x, y: y) else {
                completion.call(Self.placeholderPNG(), nil); return
            }
            let key = "\(z)/\(x)/\(y)" as NSString
            if let cached = cache.object(forKey: key) { completion.call(cached as Data, nil); return }
            let image = raster(z: z, x: x, y: y) ?? Self.placeholderPNG()
            if let image, !isCancelled { cache.setObject(image as NSData, forKey: key, cost: image.count) }
            completion.call(image, nil)
        }
    }

    static func validTile(z: Int, x: Int, y: Int) -> Bool {
        (0...22).contains(z) && x >= 0 && y >= 0 && x < (1 << z) && y < (1 << z)
    }

    /// Highest available exact/ancestor tile wins, with newer packages breaking
    /// equal-zoom ties. Native zooming crops vector geometry before rasterizing.
    func raster(z: Int, x: Int, y: Int) -> Data? {
        guard Self.validTile(z: z, x: x, y: y), !isCancelled else { return nil }
        // A package also contains broad low-zoom ancestor tiles. They must not
        // make a distant, undownloaded area appear covered at street zoom.
        let candidates = sources.filter { Self.intersectsRequestedTile(z: z, x: x, y: y, bounds: $0.package.bounds) }
        guard !candidates.isEmpty else { return nil }
        let highest = min(z, candidates.map { $0.package.maxZoom }.max() ?? z)
        guard highest >= 0 else { return nil }
        for zoom in stride(from: highest, through: 0, by: -1) {
            let shift = z - zoom
            let parentX = x >> shift, parentY = y >> shift
            for source in candidates where source.package.minZoom <= zoom && zoom <= source.package.maxZoom {
                guard !isCancelled else { return nil }
                let url = source.directory.appendingPathComponent("tiles", isDirectory: true)
                    .appendingPathComponent(String(zoom), isDirectory: true)
                    .appendingPathComponent(String(parentX), isDirectory: true)
                    .appendingPathComponent("\(parentY).pbf")
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                      let count = attributes[.size] as? NSNumber, count.intValue > 0, count.intValue <= Self.maximumTileBytes,
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
                let mask = (1 << shift) - 1
                if let image = try? APRSOfflineVectorTile.render(data, tileZoom: zoom,
                    displayZoom: z, childX: x & mask, childY: y & mask), !isCancelled { return image }
            }
        }
        return nil
    }

    static func intersectsRequestedTile(z: Int, x: Int, y: Int, bounds: APRSOfflineBounds) -> Bool {
        guard validTile(z: z, x: x, y: y), bounds.valid else { return false }
        let count = Double(1 << z)
        let west = Double(x) / count * 360 - 180
        let east = Double(x + 1) / count * 360 - 180
        func latitude(_ row: Int) -> Double { atan(sinh(.pi * (1 - 2 * Double(row) / count))) * 180 / .pi }
        let north = latitude(y), south = latitude(y + 1)
        guard north >= bounds.south && south <= bounds.north else { return false }
        if bounds.east > bounds.west { return east >= bounds.west && west <= bounds.east }
        return east >= bounds.west || west <= bounds.east
    }

    static func placeholderPNG() -> Data? {
        guard let context = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
            bytesPerRow: 256 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0.94, alpha: 1)); context.fill(.init(x: 0, y: 0, width: 256, height: 256))
        context.setStrokeColor(CGColor(gray: 0.87, alpha: 1)); context.setLineWidth(1)
        context.stroke(.init(x: 0.5, y: 0.5, width: 255, height: 255))
        let string = NSAttributedString(string: "Map not downloaded", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.4, alpha: 1)
        ])
        let line = CTLineCreateWithAttributedString(string)
        context.textPosition = .init(x: (256 - CTLineGetTypographicBounds(line, nil, nil, nil)) / 2, y: 125)
        CTLineDraw(line, context)
        guard let image = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

private final class APRSOfflineTileCompletion: @unchecked Sendable {
    let result: (Data?, (any Error)?) -> Void
    init(_ result: @escaping (Data?, (any Error)?) -> Void) { self.result = result }
    func call(_ data: Data?, _ error: (any Error)?) { result(data, error) }
}
