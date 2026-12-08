import AppKit
import MapKit
import SwiftUI
@testable import SkywaveSDR

private actor NoMapDownload: APRSOfflineHTTPTransport {
    private(set) var calls = 0
    func data(from url: URL, maximumBytes: Int) async throws -> Data {
        calls += 1
        throw APRSOfflineMapError.invalid("The view check never requests a download.")
    }
}

@_cdecl("aprs_offline_ui_views_check_main") func aprsOfflineUIViewsCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = 0
                @MainActor func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); checks += 1 }
                let folder = URL(fileURLWithPath: ".build/aprs-offline-ui-check", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let dataFolder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: dataFolder) }
                let suite = "APRSOfflineViewQA.\(UUID())", preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                let transport = NoMapDownload()
                let region = MKCoordinateRegion(center: .init(latitude: 39.75, longitude: -104.99),
                    span: .init(latitudeDelta: 0.02, longitudeDelta: 0.03))
                let empty = APRSOfflineMapStore(directory: dataFolder, preferences: preferences, transport: transport)
                check(empty.packages.isEmpty && !empty.useOfflineMaps, "Opening an empty manager does not enable offline display")

                @MainActor func render<V: View>(_ view: V, name: String, width: CGFloat = 620, height: CGFloat = 850,
                                     scheme: ColorScheme = .light) async throws {
                    let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme)
                        .frame(width: width, height: height, alignment: .topLeading)
                        .background(scheme == .light ? Color.white : Color.black))
                    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height),
                        styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host
                    window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
                    window.alphaValue = 0; window.orderFront(nil)
                    try await Task.sleep(for: .milliseconds(450))
                    window.setContentSize(.init(width: width, height: height)); host.layoutSubtreeIfNeeded()
                    check(host.bounds.width == width && host.bounds.height == height, "\(name) fits the intended viewport")
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = bitmap.representation(using: .png, properties: [:])!
                    try png.write(to: folder.appendingPathComponent(name + ".png"))
                    check(png.count > 4_000, "\(name) contains settled native UI")
                    window.contentView = nil; window.close()
                }
                try await render(APRSOfflineMapsView(store: empty, initialRegion: region, showArea: { _ in }), name: "manager-empty", height: 1_200)

                let id = UUID(), invalidID = UUID()
                let package = APRSOfflineMapPackage(id: id, name: "Denver QA", bounds: .init(south: 39.74, north: 39.76, west: -105.005, east: -104.975),
                    minZoom: 0, maxZoom: 12, tileCount: 1, byteCount: 1_024, downloadedAt: .now,
                    sourceTemplate: "https://tiles.openfreemap.org/planet/20261122_124456_pt/{z}/{x}/{y}.pbf")
                let packageFolder = dataFolder.appendingPathComponent(id.uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: packageFolder, withIntermediateDirectories: true)
                try JSONEncoder().encode(package).write(to: packageFolder.appendingPathComponent("package.json"))
                let invalidFolder = dataFolder.appendingPathComponent(invalidID.uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: invalidFolder, withIntermediateDirectories: true)
                try Data("unreadable".utf8).write(to: invalidFolder.appendingPathComponent("package.json"))
                let loaded = APRSOfflineMapStore(directory: dataFolder, preferences: preferences, transport: transport)
                check(loaded.packages.count == 1 && loaded.unreadablePackageIDs == [invalidID], "The manager can distinguish ready and unreadable saved areas")
                try await render(APRSOfflineMapsView(store: loaded, initialRegion: region, showArea: { _ in }), name: "manager-saved-dark", height: 1_400, scheme: .dark)
                try await render(OfflineNavigationPreview(), name: "navigation-320", width: 320, height: 540)
                try await render(OfflineNavigationPreview().environment(\.dynamicTypeSize, .accessibility3),
                    name: "navigation-320-accessibility", width: 320, height: 660, scheme: .dark)
                let requestCount = await transport.calls
                check(requestCount == 0, "Opening/rendering download controls never starts a tile request")
                check(!loaded.useOfflineMaps && loaded.packages.first?.id == id,
                    "Browsing manager leaves map mode and saved data unchanged")
                print("PASS: \(checks) native offline-map UI assertions; empty/saved/unreadable manager, 320-point navigation, no automatic requests or mode changes. Native iPhone interaction remains a device check.")
                finished = true
            } catch { preconditionFailure("Offline-map UI check failed: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return 0
    }
}

private struct OfflineNavigationPreview: View {
    @State private var camera = MapCameraPosition.automatic
    @State private var selected: String? = "N0DEMO-9"
    @State private var navigation = APRSMapNavigation()
    var body: some View {
        APRSMapNavigationControls(navigation: $navigation, camera: $camera, selection: $selected,
            targets: [.init(id: "N0DEMO-9", position: .init(latitude: 39.75, longitude: -104.99))])
            .padding(12)
    }
}
