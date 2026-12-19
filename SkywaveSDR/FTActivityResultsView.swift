import MapKit
import SwiftUI

/// A completed decode slot changes results; live graph/receiver updates do not.
struct FTActivityResultsView: View, Equatable {
    @Environment(\.studioMapDetail) private var studio
    let messages: [FTDecode]
    let markers: [FTActivityMapMarker]
    let receiverGrid: String
    private let cameraPosition: MapCameraPosition
    private let selectedID: String?
    @Binding private var camera: MapCameraPosition
    @Binding private var selection: String?
    private static let utcClock = WSPRSpot.utcFormatter("HH:mm:ss 'UTC'")

    init(messages: [FTDecode], markers: [FTActivityMapMarker], receiverGrid: String,
         camera: Binding<MapCameraPosition>, selection: Binding<String?>) {
        self.messages = messages; self.markers = markers; self.receiverGrid = receiverGrid
        self.cameraPosition = camera.wrappedValue; self._camera = camera
        self.selectedID = selection.wrappedValue; self._selection = selection
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.messages == rhs.messages && lhs.markers == rhs.markers && lhs.receiverGrid == rhs.receiverGrid
            && lhs.cameraPosition == rhs.cameraPosition && lhs.selectedID == rhs.selectedID
    }

    var body: some View {
        HSplitView {
            map.frame(minWidth: 430).studioMapCanvas(studio)
            decodePane.frame(minWidth: 315, idealWidth: 350)
        }
    }

    private var map: some View {
        FTActivityMapView(markers: markers, camera: $camera, selection: $selection)
            .equatable()
    }

    private var decodePane: some View {
        let selected = messages.first { $0.id == selection }
        return ZStack {
            recentDecodes
                .opacity(selected == nil ? 1 : 0)
                .disabled(selected != nil)
                .accessibilityHidden(selected != nil)
            if let selected {
                FTDecodeDetailsView(decode: selected, receiverGrid: receiverGrid) { selection = nil }
            }
        }
    }

    private var recentDecodes: some View {
        VStack(alignment: .leading, spacing: 8) {
            if studio {
                StudioMapListHeader(title: "Recent Decodes", count: messages.count, symbol: "waveform.path")
            } else {
                Text("Recent Decodes · \(messages.count)").font(.headline)
            }
            List(messages, selection: $selection) { spot in
                VStack(alignment: .leading, spacing: 3) {
                    Text(spot.message).font(.callout.monospaced()).fontWeight(studio ? .medium : nil)
                        .textSelection(.enabled)
                    Text("\(Self.utcClock.string(from: spot.time)) · \(spot.mode.rawValue) · \(spot.snr) dB · \(spot.audioOffset.formatted(.number.sign(strategy: .always(includingZero: false)))) Hz")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
                .tag(spot.id)
            }
            .scrollContentBackground(studio ? .hidden : .automatic)
            .overlay {
                if messages.isEmpty {
                    ContentUnavailableView("No Decodes Yet", systemImage: "waveform.path",
                                           description: Text("Start listening and wait for a full UTC slot."))
                }
            }
        }
        .studioToolPanel(studio)
    }

}

struct FTActivityMapMarker: Identifiable, Equatable {
    let id: String
    let station: String
    let latitude: Double
    let longitude: Double
    let mode: FTDigitalMode
}

/// Graph/audio polling must not rebuild MapKit annotations when its inputs haven't changed.
struct FTActivityMapView: View, Equatable {
    let markers: [FTActivityMapMarker]
    private let cameraPosition: MapCameraPosition
    private let selectedID: String?
    @Binding private var camera: MapCameraPosition
    @Binding private var selection: String?

    init(markers: [FTActivityMapMarker], camera: Binding<MapCameraPosition>, selection: Binding<String?>) {
        self.markers = markers
        self.cameraPosition = camera.wrappedValue; self._camera = camera
        self.selectedID = selection.wrappedValue; self._selection = selection
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        // Capture values at construction: comparing two live Bindings would read
        // the same latest value and miss camera/selection changes from outside the map.
        lhs.markers == rhs.markers && lhs.cameraPosition == rhs.cameraPosition && lhs.selectedID == rhs.selectedID
    }

    var body: some View {
        Map(position: $camera, selection: $selection) {
            ForEach(markers) { spot in
                Marker(spot.station, coordinate: CLLocationCoordinate2D(latitude: spot.latitude, longitude: spot.longitude))
                    .tint(spot.mode == .ft8 ? .teal : .indigo)
                    .tag(spot.id)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
