import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class Probe {
    var mounts = 0
    var removals = 0
    var layout: PhoneLayout?
}

private struct Host<Content: View>: View {
    @AppStorage(PhoneLayout.key) private var layout = PhoneLayout.classic
    @AppStorage(PhoneAppearance.key) private var appearance = PhoneAppearance.system
    let content: Content
    let probe: Probe
    var body: some View {
        content
            .formStyle(.grouped)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.verticalSizeClass, .regular)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(layout == .studio ? PhoneStudio.canvas : Color(nsColor: .windowBackgroundColor))
            .environment(\.studioMapDetail, layout == .studio)
            .tint(layout == .studio ? PhoneStudio.accent : .cyan)
            .preferredColorScheme(layout == .studio ? appearance.scheme : nil)
            .onAppear { probe.mounts += 1 }
            .onDisappear { probe.removals += 1 }
            .onChange(of: layout, initial: true) { _, value in probe.layout = value }
    }
}

private struct AppearanceEditor: View {
    @AppStorage(PhoneLayout.key) private var layout = PhoneLayout.classic
    @AppStorage(PhoneAppearance.key) private var appearance = PhoneAppearance.system
    var body: some View {
        PhoneAppearanceView(layout: $layout, appearance: $appearance)
    }
}

@MainActor func capturePhone<V: View>(_ content: V, _ name: String, height: CGFloat = 844) async throws {
    let suite = "com.skywave.check.phone." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let size = NSSize(width: 390, height: height)
    let probe = Probe()
    let host = NSHostingView(rootView: Host(content: content, probe: probe).defaultAppStorage(prefs))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.contentView = host
    window.orderFront(nil)
    defer { window.contentView = nil; window.close() }
    var images = Set<Data>()
    for mode in ["classic", "studio", "light", "return"] {
        let enabled = mode == "studio" || mode == "light"
        if mode != "classic" {
            prefs.set(enabled ? "studio" : "classic", forKey: PhoneLayout.key)
            prefs.set(mode == "light" ? "light" : "dark", forKey: PhoneAppearance.key)
        }
        try await Task.sleep(for: .milliseconds(350))
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        guard host.bounds.size == size, probe.mounts == 1, probe.removals == 0,
              probe.layout == (enabled ? .studio : .classic) else {
            throw RadioError.message("\(name) resized, remounted or did not switch to \(mode)")
        }
        if enabled {
            let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            guard dark == (mode == "studio") else { throw RadioError.message("\(name) lost the appearance") }
        }
        guard mode != "return" else { continue }
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw RadioError.message(name) }
        host.cacheDisplay(in: host.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]), data.count > 4000,
              images.insert(data).inserted else { throw RadioError.message("Blank or repeated \(name) in \(mode)") }
        let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("\(name)-\(mode).png")
        try data.write(to: url)
    }
    print("PASS  \(name)  Classic, Studio dark, Studio light, Classic  \(size)")
}

@MainActor private func runChecks() async throws {
    let output = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
    guard Bundle.main.bundleIdentifier == "com.skywave.check.phone",
          URL.applicationSupportDirectory.resolvingSymlinksInPath().path.hasPrefix(output.path + "/") else {
        throw RadioError.message("An isolated host and storage are required")
    }
    precondition(PhoneAppearance.system.scheme == nil && PhoneAppearance.dark.scheme == .dark &&
                 PhoneAppearance.light.scheme == .light && PhoneLayout(rawValue: "unknown") == nil)
    let group = ProcessInfo.processInfo.environment["SKYWAVE_PHONE_CHECK"]
    if group == nil || group == "radio" {
        try await capturePhone(AppearanceEditor(), "appearance", height: 590)
        try await checkPhoneRadio()
    }
    if group == nil || group == "setup" { try await checkPhoneSetup() }
    if group == nil || group == "media" { try await checkPhoneMedia() }
    if group == nil || group == "aprs" { try await checkPhoneAPRS() }
    if group == nil || group == "satellites" { try await checkPhoneSatellites() }
}

@_cdecl("studio_phone_main")
func studioPhoneMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        var result: Int32?
        Task {
            do {
                try await runChecks()
                result = 0
            } catch {
                print("FAIL  \(error)")
                result = 1
            }
        }
        while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result!
    }
}
