#if os(macOS)
import MapKit
import SwiftUI

/// Camera-only actions shared by the Mac APRS maps and both basemap modes.
/// Location belongs to this map; no packet service or station setting is used.
@MainActor struct APRSMacMapControls: View {
    @Environment(\.studioMapDetail) private var studio
    @Binding private var camera: MapCameraPosition
    @Binding private var navigation: APRSMapNavigation
    private let visibleRegion: MKCoordinateRegion?
    @StateObject private var location: APRSMacMapLocation
    @State private var showLocationProblem = false

    init(camera: Binding<MapCameraPosition>, navigation: Binding<APRSMapNavigation>,
         visibleRegion: MKCoordinateRegion? = nil, location: APRSMacMapLocation? = nil) {
        _camera = camera; _navigation = navigation
        self.visibleRegion = visibleRegion
        _location = StateObject(wrappedValue: location ?? APRSMacMapLocation())
    }

    private var currentRegion: MKCoordinateRegion? {
        // A new button command must win over an older onEnd viewport callback.
        // After a native pan, use the actual visible viewport instead.
        let candidates = camera.positionedByUser
            ? [visibleRegion, camera.region] : [camera.region, visibleRegion]
        return candidates.compactMap { $0 }.first(where: APRSMapCameraPolicy.isValid)
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: centerOnLocation) {
                Group {
                    if location.requesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: location.hasFreshFix ? "location.fill" : "location")
                            .foregroundStyle(location.problem == nil ? Color.primary : .orange)
                    }
                }.frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .disabled(location.requesting)
            .accessibilityIdentifier("aprs.map.centerLocation")
            .accessibilityLabel("Center on My Location")
            .accessibilityValue(location.requesting ? "Finding Mac location" : location.problem ?? "")
            .help(location.requesting ? "Finding this Mac’s location…" : "Center on this Mac’s location")
            Divider().frame(width: 24)
            zoomButton("Zoom In", symbol: "plus", factor: 0.5, identifier: "aprs.map.zoomIn")
            Divider().frame(width: 24)
            zoomButton("Zoom Out", symbol: "minus", factor: 2, identifier: "aprs.map.zoomOut")
        }
        .font(.system(size: 14, weight: .medium))
        .buttonStyle(.plain)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor).opacity(0.5)) }
        .accessibilityElement(children: .contain)
        .popover(isPresented: $showLocationProblem) {
            VStack(alignment: .leading, spacing: 12) {
                if studio {
                    StudioSectionHeader(title: "Mac Location Unavailable", symbol: "location.slash")
                } else {
                    Text("Mac Location Unavailable").font(.headline)
                }
                Text(location.problem ?? "A recent Mac location is unavailable. Try again when Location Services is available.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Close") { showLocationProblem = false }
                    Spacer()
                    Button("Try Again", action: centerOnLocation)
                }
            }.padding().frame(width: studio ? 290 : 260).studioDetailCanvas(studio)
        }
        .onChange(of: location.problem) { _, problem in
            if problem != nil { showLocationProblem = true }
        }
        .onChange(of: camera) { _, _ in
            // A pan, selection, fit or other camera action supersedes a pending fix.
            if location.requesting { location.cancel() }
        }
        .onDisappear { location.cancel(); showLocationProblem = false }
        .padding(10)
    }

    private func zoomButton(_ title: String, symbol: String, factor: Double, identifier: String) -> some View {
        let next = currentRegion.flatMap { APRSMapCameraPolicy.zoomed($0, factor: factor) }
        let unchanged = currentRegion.map { current in
            next.map { $0.span.latitudeDelta == current.span.latitudeDelta
                && $0.span.longitudeDelta == current.span.longitudeDelta } ?? true
        } ?? true
        return Button {
            guard let currentRegion,
                  let next = APRSMapCameraPolicy.zoomed(currentRegion, factor: factor) else { return }
            location.cancel(); showLocationProblem = false
            camera = .region(next)
        } label: {
            Image(systemName: symbol).frame(width: 34, height: 34).contentShape(Rectangle())
        }
        .disabled(unchanged)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(title)
        .help(title)
    }

    private func centerOnLocation() {
        showLocationProblem = false
        navigation.followingID = nil
        let requestedCamera = camera
        location.request { position in
            guard camera == requestedCamera,
                  let region = APRSMapCameraPolicy.centered(on: position, preserving: currentRegion) else { return }
            camera = .region(region)
        }
        // Permission refusal can arrive synchronously, including the same
        // error on a retry that SwiftUI would otherwise coalesce in onChange.
        if location.problem != nil { showLocationProblem = true }
    }
}
#endif
