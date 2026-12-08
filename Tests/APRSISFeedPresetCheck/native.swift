import AppKit
import CoreLocation
import Foundation
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class PresetWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var opens = 0, closes = 0
    var controls: [String] = []
    var call = ""
    func start(host: String, port: UInt16) { opens += 1 }
    func login(configuration: APRSISConfiguration, version: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        call = configuration.callsign; controls.append(try! configuration.loginLine(version: version)); completion(nil)
    }
    func updateSubscription(_ subscription: APRSISSubscription, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        controls.append(try! subscription.controlLine()); completion(nil)
    }
    func cancel() { closes += 1 }
    func line(_ text: String) { onEvent?(.bytes(Data((text + "\r\n").utf8))) }
    func connect() { onEvent?(.ready); line("# javAPRSSrvr presets-QA"); line("# logresp \(call) unverified, server PRESETS-QA") }
}

@_cdecl("aprs_feed_presets_check_main") func aprsFeedPresetsCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        do { try runChecks(); return 0 }
        catch { preconditionFailure("Feed preset check failed: \(error)") }
    }
}

@MainActor private func runChecks() throws {
    var count = 0
    func check(_ value: @autoclosure () -> Bool, _ message: String) { count += 1; precondition(value(), message) }
    func rejects(_ message: String, _ body: () throws -> Void) {
        do { try body(); preconditionFailure(message) } catch { count += 1 }
    }
    let suite = "APRSFeedPresetsQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    func encoded<T: Encodable>(_ item: T) -> Data { try! encoder.encode(item) }
    let area = APRSISSubscription(range: .init(center: .init(latitude: -0.0000123456789, longitude: -104.9876543210987), radiusKM: 73), callsigns: ["n0peer", "N0PEER", "N0OTHER"])
    let canonical = try area.validated()
    let follows = APRSISSubscription(callsigns: ["N0FOL-7"])
    let store = APRSISFeedPresetStore(preferences: prefs, key: "test.presets")
    check(store.presets.isEmpty && store.writable && prefs.object(forKey: "test.presets") == nil, "Initialization does not create presets or invent a location")
    let home = try store.save(name: "  Home  ", subscription: area)
    check(store.presets[0].name == "Home" && store.presets[0].subscription == canonical && store.presets[0].valid, "Saved subscriptions and names are validated and canonicalized")
    let original = prefs.data(forKey: "test.presets")!
    rejects("Duplicate names cannot silently replace another preset") { _ = try store.save(name: "HOME", subscription: follows) }
    rejects("Empty name") { _ = try store.save(name: " \n ", subscription: area) }
    rejects("Internal control characters") { _ = try store.save(name: "Bad\nName", subscription: area) }
    rejects("Overlong name") { _ = try store.save(name: String(repeating: "x", count: 41), subscription: area) }
    rejects("Invalid subscription") { _ = try store.save(name: "Empty feed", subscription: .init()) }
    check(prefs.data(forKey: "test.presets") == original && store.presets.count == 1, "Rejected saves preserve the exact archive")
    let travel = try store.save(name: "Traveling", subscription: follows)
    rejects("Rename conflict") { try store.rename(id: travel, name: "home") }
    try store.rename(id: home, name: "Home area")
    try store.update(id: home, subscription: follows)
    check(store.presets[0].id == home && store.presets[0].name == "Home area" && store.presets[0].subscription == follows, "Rename and update preserve preset identity")
    try store.remove(id: travel)
    let restored = APRSISFeedPresetStore(preferences: prefs, key: "test.presets")
    check(restored.presets == store.presets && restored.writable, "CRUD changes survive a new store instance")
    rejects("Unknown update") { try store.update(id: UUID(), subscription: area) }
    rejects("Unknown removal") { try store.remove(id: UUID()) }
    for index in 1..<APRSISFeedPresetStore.maximumCount { _ = try store.save(name: "Feed \(index)", subscription: area) }
    let full = prefs.data(forKey: "test.presets")
    rejects("Bounded preset count") { _ = try store.save(name: "Overflow", subscription: follows) }
    check(store.presets.count == 20 && prefs.data(forKey: "test.presets") == full, "Capacity failure preserves all saved presets")

    let presetJSON = try JSONSerialization.jsonObject(with: encoded(APRSISFeedPreset.make(name: "Home", subscription: area)))
    let duplicate = try APRSISFeedPreset.make(name: "HOME", subscription: area)
    let duplicateJSON = try JSONSerialization.jsonObject(with: encoded(duplicate))
    let badArchives: [Data] = [Data("broken".utf8), Data(repeating: 32, count: 32_769),
        try JSONSerialization.data(withJSONObject: ["version": 2, "presets": [presetJSON]]),
        try JSONSerialization.data(withJSONObject: ["version": 1, "presets": [presetJSON, presetJSON]]),
        try JSONSerialization.data(withJSONObject: ["version": 1, "presets": [presetJSON, duplicateJSON]])]
    for (index, bytes) in badArchives.enumerated() {
        let key = "bad.\(index)"; prefs.set(bytes, forKey: key)
        let bad = APRSISFeedPresetStore(preferences: prefs, key: key)
        check(!bad.writable && bad.loadIssue != nil && bad.presets.isEmpty, "Unreadable, future, duplicate and oversized archives are protected")
        rejects("Write-protected archive") { _ = try bad.save(name: "New", subscription: follows) }
        check(prefs.data(forKey: key) == bytes, "Unreadable archive bytes remain intact until explicit reset")
        try bad.resetUnreadable()
        check(bad.writable && bad.presets.isEmpty && prefs.data(forKey: key) != bytes, "Explicit reset replaces only damaged preset data")
    }

    var settings = APRSISSettings()
    settings.callsign = ""; settings.useCustomServer = true; settings.host = "Invalid server draft"; settings.port = "bad"
    let loaded = try settings.applying(subscription: area)
    check((try? loaded.subscription) == canonical, "Applying a preset retains exact coordinate precision and normalized filters")
    check(loaded.callsign == settings.callsign && loaded.host == settings.host && loaded.port == settings.port && loaded.useCustomServer,
        "Loading a feed cannot change login identity or custom server drafts")
    check(loaded.problem != nil && (try? loaded.subscription) != nil, "Saving and loading filters works before login/server setup is valid")
    let onlyCalls = try loaded.applying(subscription: follows)
    check(!onlyCalls.useArea && onlyCalls.latitude.isEmpty && onlyCalls.longitude.isEmpty && (try? onlyCalls.subscription) == follows,
        "Callsign-only presets do not retain a hidden previous area")

    prefs.set("N0RF-3", forKey: "aprsStationCallsign"); prefs.set("WIDE1-1", forKey: "aprsTransmitPath")
    var macWires: [PresetWire] = [], phoneWires: [PresetWire] = []
    let macClient = APRSISSession(transportFactory: { let w = PresetWire(); macWires.append(w); return w }, automaticMonitoring: false)
    let phoneClient = APRSISSession(transportFactory: { let w = PresetWire(); phoneWires.append(w); return w }, automaticMonitoring: false)
    let mac = MacAPRSISService(client: macClient, preferences: prefs, observesLifecycle: false)
    let phone = PhoneAPRSISService(client: phoneClient, preferences: prefs)
    let macID = try mac.feedPresets.save(name: "Home", subscription: canonical)
    let phoneID = try phone.feedPresets.save(name: "Following", subscription: follows)
    check(mac.feedPresets.presets.count == 1 && phone.feedPresets.presets.count == 1 && macID != phoneID && macWires.isEmpty && phoneWires.isEmpty,
        "Mac and phone preset namespaces are independent and never create a connection")
    mac.settings = settings; phone.settings = settings
    try mac.loadFeedPreset(id: macID); try phone.loadFeedPreset(id: phoneID)
    check((try? mac.settings.subscription) == canonical && (try? phone.settings.subscription) == follows, "Actual service load methods apply only their own preset")
    check(mac.settings.callsign.isEmpty && phone.settings.callsign.isEmpty && mac.settings.host == settings.host && phone.settings.port == settings.port,
        "Both service entry points preserve independent identity/server drafts")
    rejects("Missing Mac preset") { try mac.loadFeedPreset(id: UUID()) }
    rejects("Mac cannot load phone preset") { try mac.loadFeedPreset(id: phoneID) }
    rejects("Phone cannot load Mac preset") { try phone.loadFeedPreset(id: macID) }
    mac.settings.callsign = "N0MAC-IS"; mac.settings.useCustomServer = false
    phone.settings.callsign = "N0PHN-IP"; phone.settings.useCustomServer = false
    try mac.connect(); try phone.connect()
    let macDraft = encoded(mac.settings), phoneDraft = encoded(phone.settings)
    try mac.loadFeedPreset(id: macID)
    check(encoded(mac.settings) == macDraft && macWires[0].controls.isEmpty, "A startup preset load stages only the Mac draft without protocol writes")
    try phone.loadFeedPreset(id: phoneID)
    check(encoded(phone.settings) == phoneDraft && phoneWires[0].controls.isEmpty, "A startup preset load stages only the phone draft without protocol writes")
    macWires[0].connect(); phoneWires[0].connect()
    macWires[0].line("N0PEER>APRS,TCPIP*,qAC,SERVER:!4000.00N/07500.00W>Mac history")
    phoneWires[0].line("N0PEER>APRS,TCPIP*,qAC,SERVER:!4000.00N/07500.00W>Phone history")
    let macHistory = encoded(mac.tools.history), phoneHistory = encoded(phone.tools.history)
    try mac.loadFeedPreset(id: macID)
    check(mac.activeConfiguration?.subscription == canonical && macWires[0].controls.count == 1, "A Mac live preset load leaves the active request unchanged until Apply Feed")
    try phone.loadFeedPreset(id: phoneID)
    check(phone.activeConfiguration?.subscription == follows && phoneWires[0].controls.count == 1, "A phone live preset load leaves the active request unchanged until Apply Feed")
    try mac.feedPresets.update(id: macID, subscription: follows)
    try phone.feedPresets.rename(id: phoneID, name: "Active follow list")
    check(encoded(mac.settings) == macDraft && encoded(phone.settings) == phoneDraft && macWires[0].controls.count == 1 && phoneWires[0].controls.count == 1,
        "Editing saved presets while receiving never changes drafts, active filters or protocol writes")
    macWires[0].onEvent?(.closed("fake failure")); phoneWires[0].onEvent?(.closed("fake failure"))
    try mac.loadFeedPreset(id: macID)
    check(mac.activeConfiguration?.subscription == canonical && macWires[0].controls.count == 1, "Staging during Mac backoff cannot change the reconnect request")
    try phone.loadFeedPreset(id: phoneID)
    check(phone.activeConfiguration?.subscription == follows && phoneWires[0].controls.count == 1, "Staging during phone backoff cannot change the reconnect request")
    check(macWires.count == 1 && phoneWires.count == 1 && (try? mac.settings.subscription) == follows && encoded(phone.settings) == phoneDraft,
        "Backoff staging changes only the chosen draft and never opens another connection")
    mac.stop(); phone.stop()
    try mac.loadFeedPreset(id: macID); try phone.loadFeedPreset(id: phoneID)
    check(!macClient.running && !phoneClient.running && macWires.count == 1 && phoneWires.count == 1,
        "Disconnected loading never resumes either Internet connection")
    check(encoded(mac.tools.history) == macHistory && encoded(phone.tools.history) == phoneHistory
        && prefs.string(forKey: "aprsStationCallsign") == "N0RF-3" && prefs.string(forKey: "aprsTransmitPath") == "WIDE1-1",
        "Loading and preset maintenance preserve saved reception and radio settings")
    let freshMac = MacAPRSISService(client: APRSISSession(transportFactory: { preconditionFailure("Restoration connected") }, automaticMonitoring: false), preferences: prefs, observesLifecycle: false)
    let freshPhone = PhoneAPRSISService(client: APRSISSession(transportFactory: { preconditionFailure("Restoration connected") }, automaticMonitoring: false), preferences: prefs)
    check(freshMac.feedPresets.presets == mac.feedPresets.presets && freshPhone.feedPresets.presets == phone.feedPresets.presets
        && !freshMac.client.running && !freshPhone.client.running, "Service reconstruction restores presets without connecting or replaying")
    let observer = APRSObserverLocation(); observer.cancel()
    observer.locationManager(CLLocationManager(), didUpdateLocations: [CLLocation(latitude: 40, longitude: -75)])
    check(!observer.locating && observer.fix == nil, "A late location callback after cancellation cannot overwrite a loaded preset")
    if CommandLine.arguments.contains("--render") { try renderPresets(preferences: prefs, subscription: canonical) }
    print("PASS: \(count) APRS-IS feed preset persistence/settings/production-service checks; fake transports, isolated preferences and no APRS server or RF.")
}

@MainActor private func renderPresets(preferences: UserDefaults, subscription: APRSISSubscription) throws {
    _ = NSApplication.shared
    let store = APRSISFeedPresetStore(preferences: preferences, key: "preview.presets")
    let id = try store.save(name: "Home", subscription: subscription)
    let settings = try APRSISSettings().applying(subscription: subscription)
    for scheme in [ColorScheme.light, .dark] {
        let presetView = APRSISFeedPresetView(store: store, settings: .constant(settings), loadDisabled: false,
            load: { _ in }, initiallyExpanded: true, initialSelection: id)
        let content = VStack(alignment: .leading) { presetView }.padding(16).frame(width: 320)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme)
        let hosting = NSHostingView(rootView: content)
        hosting.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 500)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 320, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        hosting.setFrameSize(hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { preconditionFailure("No preset bitmap") }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { preconditionFailure("No preset render") }
        try data.write(to: URL(fileURLWithPath: ".build/aprs-feed-presets/\(scheme == .dark ? "dark" : "light").png"))
        window.close()
    }
}
