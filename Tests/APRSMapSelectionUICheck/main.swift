import AppKit
import Foundation
import SwiftUI
@testable import SkywaveSDR

private struct SelectionFixtureFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

@MainActor private final class SelectionFixtureModel: ObservableObject {
    @Published var selection: String? {
        didSet { if selection != oldValue { transitions += 1 } }
    }
    private(set) var transitions = 0
    var frames: [String: CGRect] = [:]
}

/// Only the annotation button is production UI. The fixture supplies a fixed
/// viewport and a conditional action card, without constructing a live map.
@MainActor private struct SelectionFixture: View {
    @StateObject private var model: SelectionFixtureModel
    init(model: SelectionFixtureModel) { _model = StateObject(wrappedValue: model) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("APRS selection fixture").font(.headline)
            HStack(alignment: .top, spacing: 40) {
                marker("N0LOCAL-7")
                marker("N0OTHER-9")
            }
            .frame(height: 90, alignment: .top)
            if let selected = model.selection {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Station actions").font(.headline)
                    Text(selected).font(.body.monospaced())
                    Text("Inspect Reception · Favorite").font(.caption)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .background(frameReader("actions"))
            } else {
                Text("No station selected").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(30)
        .frame(width: 520, height: 340, alignment: .topLeading)
        .coordinateSpace(name: "selection-fixture")
        .onPreferenceChange(SelectionFixtureFrames.self) { frames in
            Task { @MainActor in model.frames = frames }
        }
        .environment(\.colorScheme, .light)
        .foregroundStyle(.black)
        .background(.white)
    }

    private func marker(_ id: String) -> some View {
        APRSMapSelectionButton(selection: $model.selection, id: id) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.title2)
                .foregroundStyle(model.selection == id ? Color.blue : .gray)
                .frame(width: 44, height: 44)
                .background(.white, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(model.selection == id ? Color.blue : Color.gray) }
        }
        .background(frameReader(id))
        .frame(width: 180, alignment: .top)
    }

    private func frameReader(_ id: String) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: SelectionFixtureFrames.self,
                value: [id: proxy.frame(in: .named("selection-fixture"))])
        }
    }
}

@_cdecl("aprs_map_selection_ui_check_main") func aprsMapSelectionUICheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory); NSApp.finishLaunching()
        var finished = false
        var result: Int32 = 1
        Task { @MainActor in
            defer { finished = true }
            do {
                var checks = 0
                @MainActor func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
                    guard value() else {
                        throw NSError(domain: "APRSMapSelectionUICheck", code: checks + 1,
                            userInfo: [NSLocalizedDescriptionKey: message])
                    }
                    checks += 1
                }
                let output = URL(fileURLWithPath: ".build/aprs-map-selection-ui-check", isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                let suite = "APRSMapSelectionUIQA.\(UUID())", preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                let inbox = APRSMessageInbox(historyURL: nil, preferences: preferences)
                let tools = APRSLocalToolsStore(origin: .usb, inbox: inbox, preferences: preferences,
                    observesLifecycle: false, notify: { _, _ in }, requestNotifications: { false },
                    storageNamespace: "selection-ui-qa")
                tools.beginSession()
                defer { tools.endSession() }
                let packet = APRSPacket(tnc2: "N0LOCAL-7>APRS:>Offline fixture reception")!
                    .received(on: .init(kind: .kenwoodUSB))
                tools.receive(packet)
                let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
                let originalHistory = try encoder.encode(tools.history)
                let originalCount = tools.sessionPacketCount, originalLastPacket = tools.lastLivePacketAt
                let model = SelectionFixtureModel(), host = NSHostingView(rootView: SelectionFixture(model: model))
                let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 520, height: 340),
                    styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host
                window.appearance = NSAppearance(named: .aqua)
                window.alphaValue = 0.01; window.makeKeyAndOrderFront(nil)
                defer { window.contentView = nil; window.close() }

                @MainActor func settle() async throws {
                    try await Task.sleep(for: .milliseconds(150)); host.layoutSubtreeIfNeeded()
                }
                @MainActor func capture(_ name: String) throws {
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let data = bitmap.representation(using: .png, properties: [:])!
                    try data.write(to: output.appendingPathComponent(name + ".png"))
                    try check(data.count > 2_000, "\(name) contains rendered annotation controls")
                }
                @MainActor func click(_ id: String, label: Bool) async throws {
                    guard let frame = model.frames[id] else {
                        throw NSError(domain: "APRSMapSelectionUICheck", code: 100,
                            userInfo: [NSLocalizedDescriptionKey: "Missing rendered annotation \(id)"])
                    }
                    // Frame comes from the real button's GeometryReader in the
                    // fixed viewport. Its first 44 points are the icon; the title
                    // is at the bottom of the production VStack label.
                    let topY = label ? frame.maxY - 4 : frame.minY + 22
                    let point = NSPoint(x: frame.midX, y: host.isFlipped ? topY : host.bounds.height - topY)
                    let location = host.convert(point, to: nil), before = model.transitions
                    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        let event = NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: before + 1, clickCount: 1, pressure: 1)!
                        window.sendEvent(event)
                    }
                    try await settle()
                    try check(model.transitions == before + 1,
                        "One \(label ? "label" : "icon") click changes station focus exactly once")
                }

                try await settle()
                for _ in 0..<50 where model.frames["N0LOCAL-7"] == nil || model.frames["N0OTHER-9"] == nil {
                    try await Task.sleep(for: .milliseconds(20))
                }
                try check(host.bounds.size == CGSize(width: 520, height: 340), "Fixture retains its fixed native viewport")
                try check(model.selection == nil && model.frames["actions"] == nil, "Action card starts collapsed")
                try await click("N0LOCAL-7", label: false)
                try check(model.selection == "N0LOCAL-7" && model.frames["actions"] != nil,
                    "Clicking the icon selects its station and reveals station actions")
                try capture("selection-selected")
                try await click("N0LOCAL-7", label: false)
                try check(model.selection == nil && model.frames["actions"] == nil,
                    "Clicking the selected icon again clears focus and collapses station actions")
                try capture("selection-deselected")
                try await click("N0LOCAL-7", label: true)
                try check(model.selection == "N0LOCAL-7" && model.frames["actions"] != nil,
                    "The visible callsign label selects the same station")
                try await click("N0LOCAL-7", label: true)
                try check(model.selection == nil && model.frames["actions"] == nil,
                    "Clicking the callsign label again also collapses station actions")
                try await click("N0LOCAL-7", label: false)
                try await click("N0OTHER-9", label: true)
                try check(model.selection == "N0OTHER-9" && model.frames["actions"] != nil,
                    "Selecting a different station replaces focus and keeps its actions visible")
                try await click("N0OTHER-9", label: false)
                try check(model.selection == nil && model.frames["actions"] == nil,
                    "The other station supports the same repeat-to-deselect behavior")
                let finalHistory = try encoder.encode(tools.history)
                try check(finalHistory == originalHistory
                    && tools.sessionPacketCount == originalCount && tools.lastLivePacketAt == originalLastPacket,
                    "Selection does not fabricate packets, alter saved history or refresh reception time")
                try check(tools.origin == .usb && tools.isReceiving && inbox.records.isEmpty,
                    "Selection leaves the receive source/session and message inbox unchanged")
                print("PASS: \(checks) native APRS selection UI assertions; production annotation button icon/label clicks, exactly-once toggles, action-card collapse, different-station focus and unchanged reception/source state. Synthetic views only; no MapKit map, network, location, radio or transmit route was opened. Physical iPhone gestures/VoiceOver remain manual checks.")
                result = 0
            } catch { print("FAIL: APRS selection UI validation: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
