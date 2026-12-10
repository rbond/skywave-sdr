import AppKit
import Foundation
import MapKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class FixturePosition: APRSDevicePositionTracking {
    var callback: (@MainActor (Result<APRSPositionFix, Error>) -> Void)?
    var immediateResult: Result<APRSPositionFix, Error>?
    private(set) var starts = 0
    private(set) var stops = 0
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix, Error>) -> Void) {
        starts += 1; callback = update
        if let immediateResult { update(immediateResult) }
    }
    func stop() { stops += 1; callback = nil }
}

@MainActor private final class FixtureState: ObservableObject {
    @Published var camera: MapCameraPosition
    @Published var navigation: APRSMapNavigation
    @Published var visibleRegion: MKCoordinateRegion?
    @Published var showsControls = true
    @Published var controlsFrame = CGRect.zero
    var selection: String?
    var gestures = 0

    init(region: MKCoordinateRegion) {
        camera = .region(region); visibleRegion = region
        navigation = .init(); navigation.followingID = "N0DEMO-9"
        navigation.trackedIDs = ["N0DEMO-9"]
    }
}

private struct ControlsFrame: PreferenceKey {
    static var defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue(); if next.width > 0 { value = next }
    }
}

@MainActor private struct ControlTarget {
    let frame: CGRect
    let performPress: @MainActor () -> Bool
}

@MainActor private struct ControlsFixture: View {
    @ObservedObject var state: FixtureState
    let location: APRSMacMapLocation
    let scheme: ColorScheme
    var body: some View {
        ZStack {
            Rectangle().fill(scheme == .dark ? Color(red: 0.09, green: 0.16, blue: 0.19)
                : Color(red: 0.82, green: 0.90, blue: 0.89))
            VStack(alignment: .leading, spacing: 8) {
                Text("APRS map controls").font(.headline)
                Label("N0DEMO-9", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption)
                Text("Synthetic map viewport").font(.caption2).foregroundStyle(.secondary)
                Spacer()
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .bottomTrailing) {
            if state.showsControls {
                APRSMacMapControls(camera: $state.camera, navigation: $state.navigation,
                    visibleRegion: state.visibleRegion, location: location)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: ControlsFrame.self,
                            value: proxy.frame(in: .named("map-controls-fixture")))
                    })
            }
        }
        .frame(width: 360, height: 260)
        .coordinateSpace(name: "map-controls-fixture")
        .onPreferenceChange(ControlsFrame.self) { frame in
            Task { @MainActor in if frame.width > 0 && state.controlsFrame != frame { state.controlsFrame = frame } }
        }
        .environment(\.colorScheme, scheme)
    }
}

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

@_cdecl("aprs_mac_map_controls_check_main") func aprsMacMapControlsCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory); NSApp.finishLaunching()
        var finished = false, result: Int32 = 1
        Task { @MainActor in
            defer { finished = true }
            do {
                var checks = 0
                @MainActor func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
                    guard try condition() else { throw CheckFailure(description: message) }
                    checks += 1
                }
                func near(_ a: Double, _ b: Double, tolerance: Double = 0.000001) -> Bool {
                    abs(a - b) < tolerance
                }
                let output = URL(fileURLWithPath: ".build/aprs-mac-map-controls", isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                var date = Date(timeIntervalSince1970: 1_797_596_400)
                var clock = ContinuousClock.now
                @MainActor func fix(_ latitude: Double = 39.79, _ longitude: Double = -104.93) throws -> APRSPositionFix {
                    try .init(source: .device, provider: "this-device", latitude: latitude, longitude: longitude,
                        timestamp: date, receivedAt: date, accuracy: 15, speed: nil, course: nil)
                }
                let original = MKCoordinateRegion(center: .init(latitude: 39.75, longitude: -104.99),
                    span: .init(latitudeDelta: 0.08, longitudeDelta: 0.12))
                let state = FixtureState(region: original), other = FixtureState(region: original)
                let provider = FixturePosition(), otherProvider = FixturePosition()
                let location = APRSMacMapLocation(provider: provider, now: { date }, clock: { clock })
                let otherLocation = APRSMacMapLocation(provider: otherProvider, now: { date }, clock: { clock })
                let host = NSHostingView(rootView: ControlsFixture(state: state, location: location, scheme: .light))
                let otherHost = NSHostingView(rootView: ControlsFixture(state: other, location: otherLocation, scheme: .dark))
                var fixtureStates = [ObjectIdentifier(host): state, ObjectIdentifier(otherHost): other]
                var mouseSequence = 0
                @MainActor func window(_ view: NSView, dark: Bool) -> NSWindow {
                    let value = NSWindow(contentRect: .init(x: 0, y: 0, width: 360, height: 260),
                        styleMask: [.titled], backing: .buffered, defer: false)
                    value.isReleasedWhenClosed = false; value.contentView = view
                    value.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    value.alphaValue = 0.01; value.makeKeyAndOrderFront(nil)
                    return value
                }
                let firstWindow = window(host, dark: false), secondWindow = window(otherHost, dark: true)
                defer {
                    location.cancel(); otherLocation.cancel()
                    firstWindow.contentView = nil; firstWindow.close()
                    secondWindow.contentView = nil; secondWindow.close()
                }
                @MainActor func settle() async throws {
                    try await Task.sleep(for: .milliseconds(120))
                    host.layoutSubtreeIfNeeded(); otherHost.layoutSubtreeIfNeeded()
                }
                @MainActor func awaitLayout(_ view: NSView, state: FixtureState) async throws {
                    let end = ContinuousClock.now.advanced(by: .milliseconds(400))
                    while state.controlsFrame.width <= 0, ContinuousClock.now < end {
                        view.window?.setContentSize(.init(width: 360, height: 260))
                        view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
                        try await Task.sleep(for: .milliseconds(40))
                    }
                    // Geometry preference publication can be suppressed in an
                    // inactive standalone host. Measure the same production
                    // view's intrinsic size and place it at its declared corner.
                    if state.controlsFrame.width <= 0, let fixtureHost = view as? NSHostingView<ControlsFixture> {
                        let value = fixtureHost.rootView
                        let controls = NSHostingView(rootView: APRSMacMapControls(
                            camera: Binding(get: { state.camera }, set: { state.camera = $0 }),
                            navigation: Binding(get: { state.navigation }, set: { state.navigation = $0 }),
                            visibleRegion: state.visibleRegion, location: value.location))
                        let size = controls.fittingSize
                        state.controlsFrame = .init(x: view.bounds.width - size.width,
                            y: view.bounds.height - size.height, width: size.width, height: size.height)
                    }
                    guard state.controlsFrame.width > 0 else {
                        throw CheckFailure(description: "Production control geometry did not arrive; host bounds \(view.bounds), fitting \(view.fittingSize)")
                    }
                }
                @MainActor func target(_ frame: CGRect, in view: NSView) throws -> ControlTarget {
                    guard let window = view.window else { throw CheckFailure(description: "Control has no native window") }
                    return ControlTarget(frame: frame) {
                        window.makeKeyAndOrderFront(nil)
                        let point = NSPoint(x: frame.midX, y: view.isFlipped ? frame.midY : view.bounds.height - frame.midY)
                        let location = view.convert(point, to: nil)
                        mouseSequence += 1
                        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            guard let event = NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                context: nil, eventNumber: mouseSequence, clickCount: 1, pressure: 1) else { return false }
                            window.sendEvent(event)
                        }
                        return true
                    }
                }
                @MainActor func button(_ id: String, in requestedView: NSView? = nil) throws -> ControlTarget {
                    let view = requestedView ?? host
                    guard let fixture = fixtureStates[ObjectIdentifier(view)], fixture.controlsFrame.width > 0 else {
                        throw CheckFailure(description: "The production controls have not reported rendered bounds")
                    }
                    let index: CGFloat
                    switch id {
                    case "aprs.map.centerLocation": index = 0
                    case "aprs.map.zoomIn": index = 1
                    case "aprs.map.zoomOut": index = 2
                    default: throw CheckFailure(description: "Unexpected control \(id)")
                    }
                    // The test wrapper measures the real production stack. The
                    // three visible icons occupy equal rows inside its padding.
                    let content = fixture.controlsFrame.insetBy(dx: 10, dy: 10)
                    let row = content.height / 3
                    return try target(.init(x: content.minX, y: content.minY + row * index,
                        width: content.width, height: row), in: view)
                }
                @MainActor func press(_ id: String, in requestedView: NSView? = nil) throws {
                    try check(try button(id, in: requestedView).performPress(), "Local mouse events reach the rendered \(id) button")
                }
                @MainActor func region(_ requestedState: FixtureState? = nil) throws -> MKCoordinateRegion {
                    let fixture = requestedState ?? state
                    guard let value = fixture.camera.region else { throw CheckFailure(description: "A control did not produce a camera region") }
                    return value
                }
                @MainActor func capture(_ view: NSView, _ name: String) throws {
                    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let data = bitmap.representation(using: .png, properties: [:])!
                    try data.write(to: output.appendingPathComponent(name + ".png"))
                    try check(data.count > 2_000, "\(name) contains rendered native map controls")
                }

                try await settle()
                try await awaitLayout(host, state: state)
                try await awaitLayout(otherHost, state: other)
                try check(provider.starts == 0 && otherProvider.starts == 0 && !location.requesting,
                    "Showing either map starts no location provider or permission request")
                for identifier in ["aprs.map.centerLocation", "aprs.map.zoomIn", "aprs.map.zoomOut"] {
                    let element = try button(identifier)
                    let local = element.frame
                    try check(local.width >= 30 && local.height >= 30 && host.bounds.insetBy(dx: -1, dy: -1).contains(local),
                        "\(identifier) has a usable, unclipped pointer target in a 360-point map")
                }
                try capture(host, "controls-light")
                try capture(otherHost, "controls-dark")

                let zoomIn = try button("aprs.map.zoomIn")
                try check(zoomIn.performPress() && zoomIn.performPress(),
                    "Two zoom presses can arrive before the viewport reports a change")
                var current = try region()
                try check(near(current.span.latitudeDelta, original.span.latitudeDelta / 4)
                    && near(current.span.longitudeDelta, original.span.longitudeDelta / 4),
                    "Rapid zoom compounds from the latest command rather than a lagging visibleRegion")
                try check(near(current.center.latitude, original.center.latitude) && near(current.center.longitude, original.center.longitude),
                    "Zoom retains the current center")
                try check(state.navigation.followingID == "N0DEMO-9" && state.navigation.trackedIDs == ["N0DEMO-9"],
                    "Zoom preserves following and the tracked station list")
                try await settle()
                try press("aprs.map.zoomOut")
                try check(near(try region().span.latitudeDelta, original.span.latitudeDelta / 2), "Zoom Out reverses one zoom step")
                let firstSpan = try region().span.latitudeDelta
                try press("aprs.map.zoomOut", in: otherHost)
                try check(near(try region(other).span.latitudeDelta, original.span.latitudeDelta * 2)
                    && near(try region().span.latitudeDelta, firstSpan), "A second window changes only its own camera")
                try check(other.navigation.followingID == "N0DEMO-9" && otherProvider.starts == 0,
                    "Zoom in another map leaves its following and location permissions independent")

                try await settle()
                try press("aprs.map.centerLocation")
                try check(provider.starts == 1 && location.requesting && state.navigation.followingID == nil,
                    "Center requests location only after the explicit action and stops station following")
                let delayed = provider.callback
                try press("aprs.map.zoomIn")
                let afterCancelledZoom = try region()
                try check(!location.requesting && provider.stops == 1, "A zoom action cancels a pending location request")
                delayed?(.success(try fix()))
                try check(near(try region().center.latitude, afterCancelledZoom.center.latitude),
                    "A late cancelled location callback cannot recenter the map")

                try await settle()
                try press("aprs.map.centerLocation")
                try check(provider.starts == 2 && location.requesting, "A new explicit action can retry cancelled location")
                provider.callback?(.success(try fix()))
                current = try region()
                try check(near(current.center.latitude, 39.79) && near(current.center.longitude, -104.93),
                    "A fresh fake Mac location centers the actual control's camera binding")
                try check(near(current.span.latitudeDelta, afterCancelledZoom.span.latitudeDelta)
                    && near(current.span.longitudeDelta, afterCancelledZoom.span.longitudeDelta), "Location centering preserves the zoom scale")
                try check(!location.requesting && location.hasFreshFix && provider.stops == 2,
                    "Successful one-shot location stops its provider and retains a fresh fix")
                try await settle()
                try press("aprs.map.centerLocation")
                try check(provider.starts == 2, "A fresh known location recenters without starting another observation")
                date.addTimeInterval(121); clock = clock.advanced(by: .seconds(121))
                try await settle()
                try press("aprs.map.centerLocation")
                let beforeDenied = try region()
                provider.callback?(.failure(APRSPositionAccessError.denied))
                try check(!location.requesting && location.problem != nil && provider.stops == 3,
                    "Unavailable authorization finishes the request and reports the problem")
                try check(near(try region().center.latitude, beforeDenied.center.latitude),
                    "Unavailable location leaves the map centered where the user left it")

                // Remove and recreate the controls so a pending request follows the
                // actual SwiftUI disappearance lifecycle rather than a test-only cancel.
                state.showsControls = false
                try await settle()
                state.showsControls = true
                try await settle()
                try press("aprs.map.centerLocation")
                let afterDisappearance = provider.callback
                try check(location.requesting, "The recreated controls can start an explicit request")
                state.showsControls = false
                try await settle()
                try check(!location.requesting && provider.stops == 4,
                    "Removing the map controls cancels their pending location observation")
                afterDisappearance?(.success(try fix(40.2, -105.2)))
                try check(near(try region().center.latitude, beforeDenied.center.latitude),
                    "A location callback after disappearance cannot move the map")
                try check(otherProvider.starts == 0 && other.navigation.followingID == "N0DEMO-9",
                    "Location attempts in one window do not request or clear following in another")

                let raceState = FixtureState(region: original), raceProvider = FixturePosition()
                let raceLocation = APRSMacMapLocation(provider: raceProvider, now: { date }, clock: { clock })
                let raceHost = NSHostingView(rootView: ControlsFixture(state: raceState, location: raceLocation, scheme: .light))
                fixtureStates[ObjectIdentifier(raceHost)] = raceState
                let raceWindow = window(raceHost, dark: false)
                defer { raceLocation.cancel(); raceWindow.contentView = nil; raceWindow.close() }
                try await awaitLayout(raceHost, state: raceState)
                try press("aprs.map.centerLocation", in: raceHost)
                let duringCameraChange = raceProvider.callback
                raceState.camera = .region(.init(center: .init(latitude: 41.2, longitude: -103.2), span: original.span))
                duringCameraChange?(.success(try fix()))
                try check(near(try region(raceState).center.latitude, 41.2)
                    && near(try region(raceState).center.longitude, -103.2),
                    "A newer camera command wins over a location callback arriving before SwiftUI redraw")

                let retryState = FixtureState(region: original), retryProvider = FixturePosition()
                retryProvider.immediateResult = .failure(APRSPositionAccessError.denied)
                let retryLocation = APRSMacMapLocation(provider: retryProvider, now: { date }, clock: { clock })
                let retryHost = NSHostingView(rootView: ControlsFixture(state: retryState, location: retryLocation, scheme: .light))
                fixtureStates[ObjectIdentifier(retryHost)] = retryState
                let retryWindow = window(retryHost, dark: false)
                defer { retryLocation.cancel(); retryWindow.contentView = nil; retryWindow.close() }
                @MainActor func popoverView() -> NSView? {
                    let fixtureWindows = [firstWindow, secondWindow, raceWindow, retryWindow]
                    return NSApp.windows.first { candidate in
                        candidate.isVisible && !fixtureWindows.contains(where: { $0 === candidate })
                            && candidate.contentView != nil && (250...340).contains(candidate.frame.width)
                    }?.contentView
                }
                @MainActor func awaitPopoverView() async throws -> NSView {
                    let end = ContinuousClock.now.advanced(by: .seconds(2))
                    while ContinuousClock.now < end {
                        if let view = popoverView() { return view }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    throw CheckFailure(description: "The native location problem popover did not open")
                }
                try await awaitLayout(retryHost, state: retryState)
                try press("aprs.map.centerLocation", in: retryHost)
                let deniedPopover = try await awaitPopoverView()
                try capture(deniedPopover, "location-denied")
                try check(retryProvider.starts == 1 && retryLocation.problem != nil,
                    "A synchronous denied response presents the native unavailable-location popover")
                retryState.showsControls = false
                try await Task.sleep(for: .milliseconds(150))
                try check(popoverView() == nil,
                    "Removing the controls dismisses their native unavailable-location popover")

                let offlineState = FixtureState(region: original)
                let offlineProvider = FixturePosition()
                let offlineLocation = APRSMacMapLocation(provider: offlineProvider, now: { date }, clock: { clock })
                let offlineHost = NSHostingView(rootView: ControlsFixture(state: offlineState, location: offlineLocation, scheme: .light))
                fixtureStates[ObjectIdentifier(offlineHost)] = offlineState
                let offlineWindow = window(offlineHost, dark: false)
                @MainActor func presentation() -> APRSOfflineMap {
                    .init(camera: Binding(get: { offlineState.camera }, set: { offlineState.camera = $0 }),
                        selection: Binding(get: { offlineState.selection }, set: { offlineState.selection = $0 }),
                        items: [], sources: [], onUserGesture: {
                            offlineState.gestures += 1; offlineState.navigation.followingID = nil; offlineLocation.cancel()
                        },
                        onVisibleRegionChange: { offlineState.visibleRegion = $0 })
                }
                let coordinator = APRSOfflineMapCoordinator(parent: presentation())
                let nativeMap = coordinator.makeMap(); nativeMap.frame = .init(x: 0, y: 0, width: 400, height: 300)
                defer {
                    coordinator.dismantle(nativeMap); offlineLocation.cancel()
                    offlineWindow.contentView = nil; offlineWindow.close()
                }
                try await awaitLayout(offlineHost, state: offlineState)
                let originalNativeSpan = nativeMap.region.span.latitudeDelta
                try press("aprs.map.zoomIn", in: offlineHost)
                coordinator.update(nativeMap, parent: presentation())
                try await Task.sleep(for: .milliseconds(180))
                try check(nativeMap.region.span.latitudeDelta < originalNativeSpan,
                    "The same Zoom In command reaches the native downloaded-map coordinator")
                try check(!nativeMap.showsUserLocation && offlineProvider.starts == 0,
                    "The offline renderer does not enable location observation while zooming")
                try press("aprs.map.centerLocation", in: offlineHost)
                offlineProvider.callback?(.success(try fix(40.0, -105.1)))
                coordinator.update(nativeMap, parent: presentation())
                try await Task.sleep(for: .milliseconds(180))
                try check(near(nativeMap.region.center.latitude, 40.0, tolerance: 0.001)
                    && near(nativeMap.region.center.longitude, -105.1, tolerance: 0.001),
                    "The location-center command reaches the downloaded-map camera")
                try check(offlineState.navigation.followingID == nil && offlineState.gestures == 0,
                    "Explicit camera commands clear following deliberately rather than fabricating native user gestures")
                try check(offlineState.visibleRegion != nil && offlineState.selection == nil,
                    "Offline camera writeback retains a viewport without selecting a station")
                date.addTimeInterval(121); clock = clock.advanced(by: .seconds(121))
                try press("aprs.map.centerLocation", in: offlineHost)
                let duringOfflinePan = offlineProvider.callback
                try check(offlineLocation.requesting, "An expired offline-map fix requires another explicit acquisition")
                coordinator.beginUserGesture()
                let beforeOfflinePanFix = try region(offlineState)
                duringOfflinePan?(.success(try fix(41.0, -104.0)))
                try check(!offlineLocation.requesting && offlineProvider.stops == 2
                    && near(try region(offlineState).center.latitude, beforeOfflinePanFix.center.latitude),
                    "The first offline pan event cancels location before any later viewport callback or fix")
                print("PASS: \(checks) native Mac APRS map-control assertions; actual mouse button actions, rapid zoom, window independence, fake location lifecycle and downloaded-map camera delivery. No CoreLocation, radio, APRS feed or tile-download request was made. Native location authorization and VoiceOver remain device checks.")
                result = 0
            } catch { print("FAIL: Mac APRS map controls: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
