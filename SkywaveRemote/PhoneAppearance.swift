import SwiftUI
import WidgetKit

enum PhoneLayout: String, CaseIterable {
    static let key = "remoteReceiverLayout"
    case classic, studio
}

enum PhoneAppearance: String, CaseIterable {
    static let key = "remoteStudioAppearance"
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Keep the TabView, NavigationStacks, sheets and their service owners mounted.
/// This preference never flows through the network or a radio command.
struct PhoneStudioWindow: ViewModifier {
    let layout: PhoneLayout
    let appearance: PhoneAppearance

    func body(content: Content) -> some View {
        let studio = layout == .studio
        content
            .environment(\.studioMapDetail, studio)
            .tint(studio ? PhoneStudio.accent : .cyan)
            .preferredColorScheme(studio ? appearance.scheme : nil)
            .onChange(of: studio, initial: true) { _, enabled in
                if PhoneGlanceStyle.publish(enabled) {
                    WidgetCenter.shared.reloadTimelines(ofKind: SatelliteWidgetFile.kind)
                }
            }
    }
}

struct PhoneAppearanceView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var layout: PhoneLayout
    @Binding var appearance: PhoneAppearance

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Layout", selection: $layout) {
                        Text("Classic").tag(PhoneLayout.classic)
                        Text("Studio").tag(PhoneLayout.studio)
                    }.pickerStyle(.segmented)
                } header: {
                    Text("Skywave Remote")
                } footer: {
                    Text("Changes apply immediately on this device. Your Mac keeps its own layout.")
                }
                if layout == .studio {
                    Section("Studio appearance") {
                        Picker("Appearance", selection: $appearance) {
                            Text("System").tag(PhoneAppearance.system)
                            Text("Light").tag(PhoneAppearance.light)
                            Text("Dark").tag(PhoneAppearance.dark)
                        }.pickerStyle(.segmented)
                    }
                }
                Section("Radio preview") {
                    if layout == .studio {
                        PhoneTuningReadout(frequency: 94_900_000, mode: "Broadcast FM", station: "Sample station")
                            .listRowBackground(PhoneStudio.surface)
                    } else {
                        Text("94.900000 MHz").font(.system(.title2, design: .monospaced).bold())
                            .minimumScaleFactor(0.65).lineLimit(1)
                    }
                }
            }
            .studioDetailList(layout == .studio)
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(layout == .studio ? appearance.scheme : nil)
    }
}

struct PhoneTuningReadout: View {
    let frequency: UInt32
    let mode: String
    let station: String?

    // Preserve individual Hz on narrowband modes, without six fixed decimals on FM.
    static func digits(_ hz: UInt32) -> String {
        let places = hz.isMultiple(of: 1_000) ? 3 : 6
        return String(format: "%.*f", places, Double(hz) / 1_000_000)
    }

    static func matchingStation(_ radio: RemoteRadioStatus) -> String? {
        let matches = radio.pins.filter { $0.frequency == radio.frequency && !$0.name.isEmpty }
        if let exact = matches.first(where: { $0.mode == radio.mode }) { return exact.name }
        let fm = ["Broadcast FM", "HD Radio / IBOC"]
        return fm.contains(radio.mode) ? matches.first(where: { fm.contains($0.mode) })?.name : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Self.digits(frequency))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.45)
                Text("MHz").font(.subheadline.weight(.semibold)).foregroundStyle(PhoneStudio.secondary)
                    .fixedSize()
            }
            .accessibilityElement(children: .combine)
            Text(mode).font(.subheadline.weight(.medium)).foregroundStyle(PhoneStudio.accent)
            if let station {
                Label(station, systemImage: "pin.fill").font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 5)
    }
}
