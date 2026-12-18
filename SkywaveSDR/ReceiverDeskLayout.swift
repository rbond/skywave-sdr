import SwiftUI

/// A local Mac preference. A layout change must never select a receiver or change its settings.
enum ReceiverDeskLayout: String, CaseIterable {
    static let preferenceKey = "ReceiverDeskLayout"
    case classic, studio

    var title: String {
        switch self {
        case .classic: "Classic"
        case .studio: "Studio"
        }
    }
}

/// The View menu and Settings observe the same preference as the open desk.
struct ReceiverDeskLayoutPicker: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic

    var body: some View {
        Picker("Receiver Layout", selection: $layout) {
            ForEach(ReceiverDeskLayout.allCases, id: \.self) { choice in
                Text(choice.title).tag(choice)
            }
        }
    }
}

private struct ReceiverLayoutKey: EnvironmentKey {
    static let defaultValue = ReceiverDeskLayout.classic
}

extension EnvironmentValues {
    var receiverDeskLayout: ReceiverDeskLayout {
        get { self[ReceiverLayoutKey.self] }
        set { self[ReceiverLayoutKey.self] = newValue }
    }
}

enum StudioAppearance: String, CaseIterable {
    static let preferenceKey = "StudioAppearance"
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum StudioDock: String, CaseIterable {
    static let preferenceKey = "StudioSignalControlsDock"
    case automatic, right, bottom

    func isBelow(width: CGFloat) -> Bool {
        switch self {
        case .bottom: true
        case .right: width < 816
        case .automatic: width < 870
        }
    }
}

enum StudioPreference {
    static let sidebar = "StudioSidebarVisible"
    static let width = "StudioSidebarWidth"
    static let controls = "StudioSignalControlsVisible"
    static let activity = "StudioActivityVisible"
    static let pins = "StudioPinsVisible"
}

struct StudioAppearanceSettings: View {
    @AppStorage(StudioAppearance.preferenceKey) private var appearance = StudioAppearance.system
    @AppStorage(StudioDock.preferenceKey) private var dock = StudioDock.automatic
    @AppStorage(StudioPreference.width) private var width = 212.0

    var body: some View {
        HStack {
            Picker("Studio appearance", selection: $appearance) {
                ForEach(StudioAppearance.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            Picker("Inspector", selection: $dock) {
                ForEach(StudioDock.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
        }
        HStack {
            Slider(value: $width, in: 192...242, step: 1) { Text("Studio sidebar width") }
            Text("\(Int(width)) pt").monospacedDigit().foregroundStyle(.secondary)
            Button("Reset") { width = 212 }.disabled(width == 212)
        }
    }
}

struct ReceiverDeskCommands: Commands {
    @AppStorage(StudioPreference.sidebar) private var sidebar = true
    @AppStorage(StudioPreference.controls) private var controls = true
    @AppStorage(StudioPreference.activity) private var activity = true
    @AppStorage(StudioPreference.pins) private var pins = true

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Menu("Receiver Layout") {
                ReceiverDeskLayoutPicker().pickerStyle(.inline).labelsHidden()
            }
            Menu("Studio Panels") {
                Toggle("Apps Sidebar", isOn: $sidebar).keyboardShortcut("s", modifiers: [.command, .control])
                Toggle("Pinned Stations", isOn: $pins)
                Toggle("Signal Controls", isOn: $controls)
                Toggle("Receiver Activity", isOn: $activity)
            }
        }
    }
}
