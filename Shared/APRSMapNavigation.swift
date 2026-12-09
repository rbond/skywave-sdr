import MapKit
import SwiftUI

/// Explicit annotation actions avoid native Map selection applying a second change.
struct APRSMapSelectionButton<Content: View>: View {
    @Binding var selection: String?
    let id: String
    let title: String
    let content: Content

    init(selection: Binding<String?>, id: String, title: String? = nil, @ViewBuilder content: () -> Content) {
        _selection = selection
        self.id = id
        self.title = title ?? id
        self.content = content()
    }

    var body: some View {
        Button {
            selection = APRSMapSelection.toggled(current: selection, selecting: id)
        } label: {
            VStack(spacing: 3) {
                content
                Text(title).font(.caption2.monospaced()).lineLimit(1)
                    .padding(.horizontal, 3)
                    .background(.background, in: RoundedRectangle(cornerRadius: 3))
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == id ? [.isSelected] : [])
        .accessibilityHint(selection == id ? "Activate again to hide station actions." : "Show station actions.")
    }
}

/// Native controls shared by the Mac windows and iPhone source maps. Every
/// instance owns its state; following moves only this map's camera.
struct APRSMapNavigationControls: View {
    @Binding var navigation: APRSMapNavigation
    @Binding var camera: MapCameraPosition
    @Binding var selection: String?
    let targets: [APRSMapTarget]
    var visibleRegion: MKCoordinateRegion? = nil
    var layout: LayoutStyle = .automatic
    @Environment(\.dynamicTypeSize) private var textSize

    enum LayoutStyle { case automatic, compact }
    private var compact: Bool {
        #if os(iOS)
        true
        #else
        layout == .compact
        #endif
    }

    private var selectedTarget: APRSMapTarget? { targets.first { $0.id == selection && $0.position.valid } }
    private var trackedTargets: [APRSMapTarget] { navigation.trackedTargets(in: targets) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if compact {
                // List measures only these visible rows, with explicit labels
                // and content height instead of competing layout candidates.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8),
                    count: textSize.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 8) {
                    fitButton
                    followButton
                    trackingMenu
                    APRSSymbolReferenceButton()
                    offlineMapsButton
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(APRSMapActionButtonStyle())
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { fitButton; followButton; trackingMenu; APRSSymbolReferenceButton(); offlineMapsButton }
                        // Test the full labels before choosing a row. iOS buttons
                        // otherwise fit by wrapping their text a few letters at a time.
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) { fitButton; followButton }
                        HStack(spacing: 10) { trackingMenu; APRSSymbolReferenceButton() }
                        offlineMapsButton
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) {
                        fitButton; followButton; trackingMenu; APRSSymbolReferenceButton(); offlineMapsButton
                    }
                }
            }
            if let id = navigation.followingID {
                if compact {
                    VStack(alignment: .leading, spacing: 6) {
                        followingLabel(id)
                        Button("Stop Following") { navigation.followingID = nil }
                            .buttonStyle(.borderless)
                            .frame(minHeight: 44, alignment: .leading)
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            followingLabel(id)
                            Button("Stop Following") { navigation.followingID = nil }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 6) {
                            followingLabel(id)
                            Button("Stop Following") { navigation.followingID = nil }
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { updateFollowing() }
        .onChange(of: targets) { _, _ in updateFollowing() }
        .onChange(of: navigation.followingID) { _, _ in updateFollowing() }
        .onChange(of: camera.positionedByUser) { _, moved in
            if moved { navigation.followingID = nil }
        }
        .onChange(of: selection) { _, selected in
            if let following = navigation.followingID, following != selected { navigation.followingID = nil }
        }
    }

    private var offlineMapsButton: some View {
        APRSOfflineMapsButton(camera: $camera,
            initialRegion: visibleRegion ?? camera.region ?? APRSMapNavigation.region(fitting: targets),
            onShowArea: { navigation.followingID = nil })
    }

    private func followingLabel(_ id: String) -> some View {
        Label("Following \(id)", systemImage: "location.viewfinder")
            .fixedSize(horizontal: false, vertical: true)
    }

    private var fitButton: some View {
        Button("Fit Stations", systemImage: "arrow.up.left.and.arrow.down.right") {
            navigation.followingID = nil
            if let region = APRSMapNavigation.region(fitting: targets) { camera = .region(region) }
        }.disabled(targets.isEmpty)
        .help("Frame the positions currently displayed by this map")
    }

    private var followButton: some View {
        Button("Follow Selected", systemImage: "location.viewfinder") {
            guard let selectedTarget else { return }
            navigation.followingID = selectedTarget.id
            // Start at a useful local scale. New reports keep this span.
            camera = .region(.init(center: coordinate(selectedTarget.position),
                latitudinalMeters: 15_000, longitudinalMeters: 15_000))
        }.disabled(selectedTarget == nil || navigation.followingID == selection)
        .help("Keep the camera on the selected station's reported position; pan to stop following")
    }

    private var trackingMenu: some View {
        Menu {
            if let selectedTarget {
                Toggle("Track \(selectedTarget.id)", isOn: Binding(
                    get: { navigation.trackedIDs.contains(selectedTarget.id) },
                    set: { navigation.setTracked(selectedTarget.id, enabled: $0) }))
                    .disabled(!navigation.trackedIDs.contains(selectedTarget.id)
                        && navigation.trackedIDs.count >= APRSMapNavigation.maximumTracked)
            }
            Button("Fit Tracked Stations") {
                navigation.followingID = nil
                if let region = APRSMapNavigation.region(fitting: trackedTargets) { camera = .region(region) }
            }.disabled(trackedTargets.isEmpty)
            if !navigation.trackedIDs.isEmpty {
                Divider()
                ForEach(navigation.trackedIDs.sorted(), id: \.self) { id in
                    Toggle(targets.contains { $0.id == id } ? id : "\(id) · not shown", isOn: Binding(
                        get: { navigation.trackedIDs.contains(id) },
                        set: { navigation.setTracked(id, enabled: $0) }))
                }
                Divider()
                Button("Clear Tracked Stations") { navigation.trackedIDs.removeAll() }
            }
        } label: {
            Label("Tracked (\(navigation.trackedIDs.count))", systemImage: "scope")
        }
        .accessibilityLabel("Tracked stations, \(navigation.trackedIDs.count)")
        .help("Track up to \(APRSMapNavigation.maximumTracked) stations in this map; filters still apply")
    }

    private func updateFollowing() {
        navigation.reconcile(with: targets, cameraMovedByUser: camera.positionedByUser)
        guard let id = navigation.followingID, let target = targets.first(where: { $0.id == id }) else { return }
        let span = camera.region?.span ?? MKCoordinateSpan(latitudeDelta: 0.12, longitudeDelta: 0.12)
        camera = .region(.init(center: coordinate(target.position), span: span))
    }

    private func coordinate(_ position: APRSPosition) -> CLLocationCoordinate2D {
        .init(latitude: position.latitude, longitude: position.longitude)
    }
}

private struct APRSMapActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 8)
            .background(.quaternary.opacity(configuration.isPressed ? 0.6 : 0.3),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
    }
}
