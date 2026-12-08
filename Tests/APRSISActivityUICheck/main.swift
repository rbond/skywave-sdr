import AppKit
import Foundation
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class ActivityUIWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var opens = 0, updates = 0
    private var call = ""
    func start(host: String, port: UInt16) { opens += 1 }
    func login(configuration: APRSISConfiguration, version: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        call = configuration.callsign; completion(nil)
    }
    func updateSubscription(_ subscription: APRSISSubscription, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        updates += 1; completion(nil)
    }
    func cancel() {}
    func connect() {
        onEvent?(.ready)
        onEvent?(.bytes(Data("# javAPRSSrvr UI-QA\r\n".utf8)))
        onEvent?(.bytes(Data("# logresp \(call) unverified, server UI-QA\r\n".utf8)))
    }
}

@_cdecl("aprs_is_activity_ui_check_main") func aprsISActivityUICheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = 0
                @MainActor func check(_ value: @autoclosure () -> Bool, _ message: String) {
                    precondition(value(), message); checks += 1
                }
                let output = URL(fileURLWithPath: ".build/aprs-is-activity-ui-check", isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                let suite = "APRSISActivityUIQA.\(UUID())", preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                var permissions = 0, notifications = 0, draftActions = 0
                let watch = APRSISWatchlist(preferences: preferences, preferenceKey: "internet.ui.watch",
                    notify: { _ in notifications += 1 }, requestPermission: { permissions += 1; return true })

                @MainActor func render<V: View>(_ view: V, name: String, width: CGFloat = 650, height: CGFloat = 1_200,
                                     dark: Bool = false, largeText: Bool = false) async throws {
                    let host = NSHostingView(rootView: view
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .environment(\.dynamicTypeSize, largeText ? .accessibility3 : .large)
                        .frame(width: width, height: height, alignment: .topLeading)
                        .background(dark ? Color.black : Color.white))
                    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height),
                        styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    window.alphaValue = 0; window.orderFront(nil)
                    try await Task.sleep(for: .milliseconds(450))
                    window.setContentSize(.init(width: width, height: height)); host.layoutSubtreeIfNeeded()
                    check(host.bounds.size == CGSize(width: width, height: height), "\(name) has the intended native viewport")
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = bitmap.representation(using: .png, properties: [:])!
                    try png.write(to: output.appendingPathComponent(name + ".png"))
                    check(png.count > 4_000, "\(name) contains settled native controls")
                    window.contentView = nil; window.close()
                }

                try await render(APRSISWatchlistView(watchlist: watch, addWatchedToFeed: { draftActions += 1 }),
                    name: "watchlist-empty-light", height: 1_400)
                check(permissions == 0 && notifications == 0 && draftActions == 0 && !watch.settings.enabled,
                      "Opening the manager never grants permission, posts an alert or stages a feed")
                try watch.add("N0PEER-IS"); try watch.add("N0OTHER-7")
                let internetPacket = APRSPacket(tnc2: "N0PEER-IS>APRS:>native Internet watch UI", time: .now)!
                    .received(on: .init(kind: .aprsIS))
                watch.receive(internetPacket)
                try await render(APRSISWatchlistView(watchlist: watch, addWatchedToFeed: { draftActions += 1 }),
                    name: "watchlist-observed-alerts-off", height: 1_400)
                check(watch.lastSeen["N0PEER-IS"] != nil && permissions == 0 && notifications == 0,
                      "Last-seen UI can display a live Internet sighting with alerts still off")
                await watch.setEnabled(true)
                watch.receive(internetPacket)
                try await render(APRSISWatchlistView(watchlist: watch, addWatchedToFeed: { draftActions += 1 }),
                    name: "watchlist-alerts-on-dark", height: 1_500, dark: true)
                check(permissions == 1 && notifications == 1 && draftActions == 0,
                      "Explicit fake permission enables activity; displaying it never requests another action")

                try await render(InternetStationActions(watchlist: watch), name: "station-actions-320", width: 320, height: 380)
                try await render(InternetStationActions(watchlist: watch), name: "station-actions-320-dark-large",
                    width: 320, height: 500, dark: true, largeText: true)
                for index in 0..<98 { try watch.add("W\(index)QA") }
                try await render(APRSISWatchlistView(watchlist: watch), name: "watchlist-100-stations", height: 1_100)
                check(watch.settings.callsigns.count == 100 && draftActions == 0,
                      "A full manager retains every saved station without automatically altering a feed")

                let damagedData = Data("unreadable Internet watchlist".utf8)
                preferences.set(damagedData, forKey: "internet.ui.damaged")
                let damaged = APRSISWatchlist(preferences: preferences, preferenceKey: "internet.ui.damaged",
                    notify: { _ in notifications += 1 }, requestPermission: { permissions += 1; return true })
                try await render(APRSISWatchlistView(watchlist: damaged), name: "watchlist-unreadable-dark", dark: true)
                check(!damaged.writable && preferences.data(forKey: "internet.ui.damaged") == damagedData && permissions == 1,
                      "Displaying damaged data preserves it without requesting permission or resetting it")

                let presets = APRSISFeedPresetStore(preferences: preferences, key: "internet.ui.presets")
                let presetID = try presets.save(name: "Traveling", subscription: .init(
                    range: .init(center: .init(latitude: 39.75, longitude: -105), radiusKM: 100), callsigns: ["N0PEER-IS"]))
                try await render(ConnectedPresetPreview(store: presets, selectedID: presetID, load: { _ in draftActions += 1 }),
                    name: "connected-preset-320", width: 320, height: 850)
                check(draftActions == 0, "Opening a connected preset editor never loads or applies its feed automatically")

                let wire = ActivityUIWire()
                let client = APRSISSession(transportFactory: { wire }, automaticMonitoring: false)
                let service = MacAPRSISService(client: client, preferences: preferences,
                    observesLifecycle: false, internetWatchlist: watch)
                service.settings.callsign = "N0DEMO-IS"
                service.settings.latitude = "39.75"; service.settings.longitude = "-105"
                try service.connect(); wire.connect()
                check(client.connected && wire.opens == 1 && wire.updates == 0,
                      "The explicitly requested fake connection completes before displaying its controls")
                service.settings.radiusKM = 200
                try await render(APRSISMapView(service: service), name: "connected-feed-pending", width: 1_100, height: 1_400)
                check(client.connected && service.hasPendingFeedChanges && wire.opens == 1 && wire.updates == 0,
                      "Displaying actual Mac pending-feed controls preserves the connected socket and sends no filter")
                service.settings.latitude = "invalid"
                try await render(APRSISMapView(service: service), name: "connected-feed-invalid", width: 1_100, height: 1_300, dark: true)
                check(service.liveFeedProblem != nil && wire.updates == 0 && permissions == 1,
                      "Displaying an invalid feed leaves transport and notification access untouched")
                service.stop()
                print("PASS: \(checks) native APRS-IS activity UI assertions; empty/active/full/damaged managers, 320-point station/preset controls, actual Mac pending/invalid feed screens and no automatic permission/feed actions. Native iPhone behavior remains a device check.")
            } catch { preconditionFailure("APRS-IS activity UI validation failed: \(error)") }
            finished = true
        }
        while !finished { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        return 0
    }
}

@MainActor private struct InternetStationActions: View {
    @ObservedObject var watchlist: APRSISWatchlist
    var body: some View {
        Form {
            APRSISWatchStationButton(watchlist: watchlist, callsign: "N0PEER-IS")
            APRSISWatchlistButton(watchlist: watchlist)
        }.formStyle(.grouped)
    }
}

@MainActor private struct ConnectedPresetPreview: View {
    @ObservedObject var store: APRSISFeedPresetStore
    let selectedID: UUID
    let load: (UUID) throws -> Void
    @State private var settings = APRSISSettings()
    var body: some View {
        Form {
            APRSISFeedPresetView(store: store, settings: $settings, loadDisabled: false,
                load: load, isConnected: true, initiallyExpanded: true, initialSelection: selectedID)
        }.formStyle(.grouped)
    }
}
