import AppKit
import ImageIO
import MapKit
import SwiftUI

/// The basemap supplies geography only. Every image remains the original
/// over-the-air payload, positioned using its broadcast geographic bounds.
@MainActor
struct HDWeatherMapView: NSViewRepresentable {
    let frames: [HDWeatherFrame]
    var fitRequest = 0
    /// nil uses Apple's online map; even an empty array selects local maps,
    /// whose existing loader deliberately never falls back to an online tile.
    var offlineSources: [APRSOfflineTileSource]?
    var requestedRegion: MKCoordinateRegion?
    var onVisibleRegionChange: (MKCoordinateRegion) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.pointOfInterestFilter = .excludingAll
        map.showsUserLocation = false
        map.showsTraffic = false
        map.showsBuildings = false
        map.showsScale = true
        map.showsCompass = true
        map.showsZoomControls = true
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        context.coordinator.update(map, parent: self)
    }

    static func dismantleNSView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.tileOverlay?.cancelPendingLoads()
        map.delegate = nil
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        fileprivate var tileOverlay: APRSOfflineMapTileOverlay?
        private var offlineSources: [APRSOfflineTileSource]?
        private var frameIDs: [UUID] = []
        private var imageOverlays: [UUID: [HDWeatherImageOverlay]] = [:]
        private var fittedBounds: [HDWeatherMapBounds] = []
        private var fitRequest: Int?
        private var requestedRegion: MKCoordinateRegion?
        private var onVisibleRegionChange: (MKCoordinateRegion) -> Void = { _ in }

        func update(_ map: MKMapView, parent: HDWeatherMapView) {
            onVisibleRegionChange = parent.onVisibleRegionChange
            if offlineSources != parent.offlineSources {
                tileOverlay?.cancelPendingLoads()
                if let tileOverlay { map.removeOverlay(tileOverlay) }
                offlineSources = parent.offlineSources
                tileOverlay = parent.offlineSources.map { APRSOfflineMapTileOverlay(sources: $0) }
                if let tileOverlay {
                    // Both use aboveLabels; index zero keeps downloaded geography
                    // below every weather/traffic image when switching basemaps.
                    map.insertOverlay(tileOverlay, at: 0, level: .aboveLabels)
                }
            }

            let nextIDs = parent.frames.map(\.id)
            if nextIDs != frameIDs {
                for overlays in imageOverlays.values { map.removeOverlays(overlays) }
                var next: [UUID: [HDWeatherImageOverlay]] = [:]
                for frame in parent.frames {
                    if let existing = imageOverlays[frame.id] { next[frame.id] = existing }
                    else if let bounds = HDWeatherMapBounds(frame: frame),
                            let source = CGImageSourceCreateWithData(frame.data as CFData, nil),
                            let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                        next[frame.id] = bounds.segments.map { HDWeatherImageOverlay(image: image, segment: $0) }
                    }
                    if let overlays = next[frame.id] { map.addOverlays(overlays, level: .aboveLabels) }
                }
                imageOverlays = next
                frameIDs = nextIDs
            }

            let bounds = Set(parent.frames.compactMap(HDWeatherMapBounds.init(frame:)))
                .sorted { $0.sortKey.lexicographicallyPrecedes($1.sortKey) }
            let shouldFit = fittedBounds != bounds || fitRequest != parent.fitRequest
            fittedBounds = bounds
            fitRequest = parent.fitRequest
            let regionChanged = !Self.sameRegion(requestedRegion, parent.requestedRegion)
            requestedRegion = parent.requestedRegion
            if regionChanged, let region = parent.requestedRegion, Self.validRegion(region) {
                map.setRegion(region, animated: false)
            } else if shouldFit, let rect = HDWeatherMapBounds.fittingRect(for: bounds) {
                map.setVisibleMapRect(rect, edgePadding: NSEdgeInsets(top: 22, left: 22, bottom: 22, right: 22), animated: false)
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            if let tile = overlay as? APRSOfflineMapTileOverlay { return MKTileOverlayRenderer(tileOverlay: tile) }
            if let image = overlay as? HDWeatherImageOverlay { return HDWeatherImageRenderer(overlay: image) }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let region = mapView.region
            let callback = onVisibleRegionChange
            // Avoid publishing SwiftUI state from a representable update.
            DispatchQueue.main.async { callback(region) }
        }

        private static func sameRegion(_ lhs: MKCoordinateRegion?, _ rhs: MKCoordinateRegion?) -> Bool {
            switch (lhs, rhs) {
            case (nil, nil): true
            case (let lhs?, let rhs?):
                lhs.center.latitude == rhs.center.latitude && lhs.center.longitude == rhs.center.longitude
                    && lhs.span.latitudeDelta == rhs.span.latitudeDelta && lhs.span.longitudeDelta == rhs.span.longitudeDelta
            default: false
            }
        }

        private static func validRegion(_ region: MKCoordinateRegion) -> Bool {
            CLLocationCoordinate2DIsValid(region.center)
                && region.span.latitudeDelta.isFinite && region.span.longitudeDelta.isFinite
                && region.span.latitudeDelta > 0 && region.span.latitudeDelta <= 180
                && region.span.longitudeDelta > 0 && region.span.longitudeDelta <= 360
        }
    }
}

/// Bounds are a camera identity independent of frame timestamps and payloads.
/// MapKit's Mercator world ends near 85 degrees; polar edges are limited to it.
struct HDWeatherMapBounds: Hashable {
    let north: Double, west: Double, south: Double, east: Double
    private static let maximumLatitude = 85.0511287798066

    init?(frame: HDWeatherFrame) {
        guard [frame.north, frame.west, frame.south, frame.east].allSatisfy(\.isFinite),
              abs(frame.north) <= 90, abs(frame.south) <= 90,
              abs(frame.west) <= 180, abs(frame.east) <= 180,
              frame.north > frame.south, frame.west != frame.east else { return nil }
        north = min(Self.maximumLatitude, max(-Self.maximumLatitude, frame.north))
        south = min(Self.maximumLatitude, max(-Self.maximumLatitude, frame.south))
        west = frame.west
        east = frame.east
        guard north > south, longitudeSpan > 0 else { return nil }
    }

    fileprivate var sortKey: [Double] { [north, west, south, east] }
    private var longitudeSpan: Double { east > west ? east - west : east - west + 360 }

    var mapRect: MKMapRect {
        let top = MKMapPoint(CLLocationCoordinate2D(latitude: north, longitude: west))
        let bottom = MKMapPoint(CLLocationCoordinate2D(latitude: south, longitude: west))
        return MKMapRect(x: top.x, y: top.y,
                         width: longitudeSpan / 360 * MKMapRect.world.width, height: bottom.y - top.y)
    }

    var segments: [HDWeatherMapSegment] {
        let rect = mapRect
        let firstWidth = min(rect.width, max(0, MKMapRect.world.maxX - rect.minX))
        var parts: [HDWeatherMapSegment] = []
        if firstWidth > 0 {
            parts.append(.init(mapRect: MKMapRect(x: rect.minX, y: rect.minY, width: firstWidth, height: rect.height),
                               imageStart: 0, imageWidth: firstWidth / rect.width))
        }
        let remaining = rect.width - firstWidth
        if remaining > 0 {
            parts.append(.init(mapRect: MKMapRect(x: 0, y: rect.minY, width: remaining, height: rect.height),
                               imageStart: firstWidth / rect.width, imageWidth: remaining / rect.width))
        }
        return parts
    }

    static func fittingRect(for bounds: [HDWeatherMapBounds]) -> MKMapRect? {
        guard let first = bounds.first else { return nil }
        let worldWidth = MKMapRect.world.width
        let anchor = first.mapRect.midX
        var result = first.mapRect
        for item in bounds.dropFirst() {
            var rect = item.mapRect
            rect.origin.x += ((anchor - rect.midX) / worldWidth).rounded() * worldWidth
            result = result.union(rect)
        }
        if result.width >= worldWidth {
            result.origin.x = 0
            result.size.width = worldWidth
        }
        return result
    }
}

struct HDWeatherMapSegment {
    let mapRect: MKMapRect
    let imageStart: Double
    let imageWidth: Double
}

final class HDWeatherImageOverlay: NSObject, MKOverlay {
    let coordinate: CLLocationCoordinate2D
    let boundingMapRect: MKMapRect
    let image: CGImage
    let segment: HDWeatherMapSegment

    init(image: CGImage, segment: HDWeatherMapSegment) {
        self.image = image
        self.segment = segment
        boundingMapRect = segment.mapRect
        coordinate = MKMapPoint(x: segment.mapRect.midX, y: segment.mapRect.midY).coordinate
        super.init()
    }
}

final class HDWeatherImageRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let image = overlay as? HDWeatherImageOverlay else { return }
        let area = rect(for: image.boundingMapRect)
        let fullWidth = area.width / image.segment.imageWidth
        let destination = CGRect(x: area.minX - fullWidth * image.segment.imageStart,
                                 y: area.minY, width: fullWidth, height: area.height)
        context.saveGState()
        context.clip(to: area)
        context.interpolationQuality = .high
        // MKOverlayRenderer uses downward map Y. Flip the CoreGraphics image
        // once so the PNG's top row stays at the broadcast northern edge.
        context.translateBy(x: destination.minX, y: destination.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image.image, in: CGRect(origin: .zero, size: destination.size))
        context.restoreGState()
        // A clear radio tile still has a meaningful received footprint.
        context.saveGState()
        context.setStrokeColor(CGColor(red: 0.1, green: 0.55, blue: 0.75, alpha: 0.6))
        context.setLineWidth(1 / max(zoomScale, 0.000001))
        context.stroke(area)
        context.restoreGState()
    }
}
