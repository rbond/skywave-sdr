import AppKit
import MapKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class MapState: ObservableObject {
    @Published var pulse = 0
    @Published var camera = MapCameraPosition.region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 38, longitude: -90), span: MKCoordinateSpan(latitudeDelta: 50, longitudeDelta: 90)))
    @Published var selection: String?
    @Published var markers = [
        FTActivityMapMarker(id: "a", station: "QA1", latitude: 34, longitude: -84, mode: .ft8),
        FTActivityMapMarker(id: "b", station: "QA2", latitude: 45, longitude: -75, mode: .ft4)
    ]
    var messages: [FTDecode] {
        markers.enumerated().map { index, marker in
            FTDecode(time: Date(timeIntervalSince1970: Double(index)), mode: marker.mode, frequency: 14_074_000,
                     snr: -10, audioOffset: 1000, timingOffset: 0.1, message: marker.station,
                     details: .init(kind: .cq, station: marker.station, locator: "EM73"))
        }
    }
    var resultMarkers: [FTActivityMapMarker] {
        zip(markers, messages).map { marker, decode in
            FTActivityMapMarker(id: decode.id, station: marker.station, latitude: marker.latitude, longitude: marker.longitude, mode: marker.mode)
        }
    }
}

private struct MapHost: View {
    @ObservedObject var state: MapState
    var body: some View {
        VStack {
            Text("Graph frame \(state.pulse)")
            FTActivityResultsView(messages: state.messages, markers: state.resultMarkers, receiverGrid: "EM73",
                                  camera: $state.camera, selection: $state.selection).equatable()
        }
    }
}

@MainActor private func mapView(in view: NSView) -> MKMapView? {
    if let map = view as? MKMapView { return map }
    return view.subviews.lazy.compactMap { mapView(in: $0) }.first
}

@_cdecl("ft_activity_map_check_main")
func ftActivityMapCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var done = false
        Task { @MainActor in
            let state = MapState()
            let host = NSHostingView(rootView: MapHost(state: state))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 500),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            host.layoutSubtreeIfNeeded()
            @MainActor func settle() async { try? await Task.sleep(for: .milliseconds(400)); host.layoutSubtreeIfNeeded() }
            await settle()
            let map = mapView(in: host)!
            precondition(map.annotations.count == 2, "Initial digital stations did not appear")
            let center = map.centerCoordinate
            for _ in 0..<8 { state.pulse += 1; try? await Task.sleep(for: .milliseconds(100)) }
            precondition(map.annotations.count == 2 && abs(map.centerCoordinate.latitude - center.latitude) < 0.01,
                         "Graph-only refresh changed the map")
            state.selection = state.messages[1].id; await settle()
            precondition(map.selectedAnnotations.count == 1, "Decode-list selection did not select its map marker")
            state.selection = nil; await settle()
            precondition(map.selectedAnnotations.isEmpty, "Clearing decode selection left a selected marker")
            state.markers.append(.init(id: "c", station: "QA3", latitude: 51, longitude: 0, mode: .ft8))
            await settle()
            precondition(map.annotations.count == 3, "New decodes did not update the isolated map")
            state.camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 0, longitude: 30),
                span: MKCoordinateSpan(latitudeDelta: 8, longitudeDelta: 8)))
            await settle()
            precondition(abs(map.centerCoordinate.longitude - 30) < 1, "External camera changes were skipped")
            state.camera = .automatic; await settle()
            precondition(abs(map.centerCoordinate.longitude - 30) > 1, "Fit Map did not refit station markers")
            window.contentView = nil; window.close()
            print("PASS: native Digital Modes map retains its camera through graph updates, reflects selection/clearing and new stations, and responds to camera and Fit Map requests")
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
