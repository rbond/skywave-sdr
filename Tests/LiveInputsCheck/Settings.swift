import SwiftUI
@testable import SkywaveSDR

private final class MemoryCredential: LiveCredentialStore {
    private var value: String?
    func exists() throws -> Bool { value != nil }
    func load() throws -> String {
        guard let value else { throw LiveCredentialError.missing }
        return value
    }
    func save(_ token: String) throws { value = try LivePublisherCredential.validate(token) }
    func remove() throws { value = nil }
}

@MainActor func checkSettings(_ session: RadioSession, _ rtl: RadioDevice, _ rsp: RadioDevice, _ prefs: UserDefaults) async throws {
    let local = MemoryCredential(), remote = MemoryCredential()
    let controller = SkywaveLiveController(session: session) { $0 == .local ? local : remote }
    precondition(!controller.sharing && controller.destination == .local && controller.audio.isEmpty)
    controller.select(rsp, for: .rtl)
    precondition(controller.selected.isEmpty)
    controller.select(rtl, for: .rtl)
    controller.start(.rtl)
    precondition(!controller.sharing && controller.error != nil)
    controller.saveToken(UUID().uuidString)
    precondition(controller.hasToken && !controller.sharing && controller.audio.isEmpty)
    controller.shareAudio(true, for: .rtl)
    precondition(controller.audio.isEmpty)
    controller.changeDestination(.production)
    precondition(!controller.hasToken && controller.selected.isEmpty && controller.audio.isEmpty)
    controller.changeDestination(.local)
    controller.select(rtl, for: .rtl)
    controller.select(rsp, for: .rsp)
    precondition(!controller.contributions.sharing && controller.contributions.receipts.isEmpty)
    let id = PinnedStation.ID(frequency: 6100000, mode: .shortwaveAM)
    let start = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970 / 3600) * 3600 - 3600)
    let channel = ActivityHistoryChannel(frequency: id.frequency, mode: id.mode, source: .background,
                                         receiverID: rsp.discoveryKey, receiverName: "Private receiver")
    session.channelActivity.note(id, period: DateInterval(start: start, duration: 18), active: false,
                                 source: .background, receiverID: rsp.discoveryKey, receiverName: channel.receiverName)
    await session.channelActivity.drain()
    let calendar = LiveSelection.calendar([.init(channel: channel, publicLabel: "Test profile")])
    let visible = try await calendar.snapshot(for: .init(slot: .rsp, module: .calendar), in: session, device: rsp)
    let other = try await calendar.snapshot(for: .init(slot: .rtl, module: .calendar), in: session, device: rtl)
    precondition(other.items.isEmpty && visible.items.count == 1 && visible.items.first?.label == "Test profile")
    precondition(visible.items.first?.active == 0 && visible.items.first?.checks == 18 && visible.items.first?.unit == "seconds")
    for module in [LiveModule.aircraft, .aprs, .digital] {
        let data = try await LiveSelection.decoder(module).snapshot(for: .init(slot: .rtl, module: module), in: session, device: rtl)
        precondition(data.items.isEmpty && session.receiverActivities.isEmpty)
    }
    print("PASS calendar quiet coverage, isolation, no automatic consent or decoder start")
    if ProcessInfo.processInfo.environment["SKYWAVE_RENDER_LIVE_SETTINGS"] == "1" {
        try await renderLiveSettings(controller, prefs)
    }
    controller.start(.rtl)
    controller.start(.rsp)
    controller.shareAudio(true, for: .rtl)
    controller.changeDestination(.production)
    precondition(controller.sharing && controller.status.count == 2 && controller.audio == [.rtl] && controller.destination == .local)
    controller.stop(.rtl)
    precondition(controller.audio.isEmpty && controller.status[.rtl] == nil && controller.status[.rsp] != nil)
    controller.removeToken()
    precondition(!controller.sharing && controller.status.isEmpty && !controller.hasToken)
    print("PASS sharing defaults, credential separation, device selection, per-receiver stop and credential removal")
}

// Optional local preview using only fixture receivers and a memory credential.
@MainActor private func renderLiveSettings(_ controller: SkywaveLiveController, _ prefs: UserDefaults) async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    NSApp.finishLaunching()
    let size = NSSize(width: 590, height: 620)
    let host = NSHostingView(rootView: SkywaveLiveSettings(live: controller)
        .background(Color(nsColor: .windowBackgroundColor)).defaultAppStorage(prefs))
    host.frame = .init(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.alphaValue = 0
    window.appearance = NSAppearance(named: .darkAqua)
    window.orderFront(nil)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(300))
    window.setContentSize(size)
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "settings.png"))
    print("PASS rendered Skywave Live settings")
    let station = NSHostingView(rootView: LiveStationSheet(live: controller)
        .background(Color(nsColor: .windowBackgroundColor)).defaultAppStorage(prefs))
    station.frame = NSRect(x: 0, y: 0, width: 575, height: 580)
    window.contentView = station
    window.setContentSize(station.frame.size)
    try await Task.sleep(for: .milliseconds(300))
    station.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    let stationImage = station.bitmapImageRepForCachingDisplay(in: station.bounds)!
    station.cacheDisplay(in: station.bounds, to: stationImage)
    try stationImage.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "station-sharing.png"))
    print("PASS rendered station sharing")
}
