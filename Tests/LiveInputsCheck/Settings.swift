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
}
