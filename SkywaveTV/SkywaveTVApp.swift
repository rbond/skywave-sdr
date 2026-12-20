import SwiftUI
import UIKit

@main
struct SkywaveTVApp: App {
    @StateObject private var client = TVClient()
    @Environment(\.scenePhase) private var phase
    @AppStorage("SkywaveTV.keepAwake") private var keepAwake = true

    var body: some Scene {
        WindowGroup {
            TVRoot(client: client, keepAwake: $keepAwake)
                .preferredColorScheme(.dark)
                .onChange(of: phase == .active && keepAwake, initial: true) { _, enabled in
                    UIApplication.shared.isIdleTimerDisabled = enabled
                }
                .onChange(of: phase, initial: true) { _, next in
                    if next == .active { client.activate() }
                    if next == .background { client.suspend() }
                }
        }
    }
}

extension Color {
    static let tvMint = Color(red: 0.37, green: 0.98, blue: 0.82)
    static let tvSky = Color(red: 0.36, green: 0.76, blue: 1)
    static let tvPanel = Color(red: 0.055, green: 0.107, blue: 0.17)
    static let tvInk = Color(red: 0.014, green: 0.036, blue: 0.071)
}

struct TVButtonStyle: ButtonStyle {
    var selected = false
    var choice = false
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, selected: selected, choice: choice, compact: compact)
    }

    private struct Surface: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        let choice: Bool
        let compact: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 23 : 25, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.82)
                .padding(.horizontal, compact ? 14 : 19).frame(height: 58)
                .foregroundStyle(focused ? Color.tvInk : selected ? Color.tvMint : .white)
                .background(focused ? selected ? Color.tvMint : .white :
                    selected ? Color.tvMint.opacity(0.13) : choice ? Color.tvSky.opacity(0.19) : Color.white.opacity(0.085), in: Capsule())
                .overlay(Capsule().stroke(selected ? Color.tvMint.opacity(0.7) : choice ? Color.tvSky.opacity(0.7) : .white.opacity(0.12), lineWidth: 1.5))
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 15, y: 8)
                .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.96 : focused ? 1.045 : 1)
                .opacity(enabled ? 1 : 0.62)
                .animation(.easeOut(duration: 0.16), value: focused)
        }
    }
}

struct TVBackground: View {
    var body: some View {
        ZStack {
            Color.tvInk
            RadialGradient(colors: [Color.tvSky.opacity(0.17), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 1200)
            RadialGradient(colors: [Color.tvMint.opacity(0.07), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 1000)
        }.ignoresSafeArea()
    }
}

struct TVBrand: View {
    var compact = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(Color.tvMint)
            HStack(spacing: 0) {
                Text("Skywave").tracking(-1)
                Text(" TV").foregroundStyle(Color.tvSky)
            }
        }.font(.system(size: compact ? 33 : 38, weight: .bold, design: .rounded))
            .fixedSize().accessibilityElement(children: .combine)
    }
}

private enum TVPage: String, CaseIterable {
    case globe = "Radio Globe", spectrum = "Live Spectrum", aprs = "APRS Map", aircraft = "Aircraft", satellites = "Satellite Tracker"
    var icon: String {
        switch self {
        case .globe: "globe.americas.fill"
        case .spectrum: "waveform"
        case .aprs: "map.fill"
        case .aircraft: "airplane"
        case .satellites: "moon.stars.fill"
        }
    }
    var feed: TVFeed {
        switch self {
        case .globe: .globe
        case .spectrum: .spectrum
        case .aprs: .aprs
        case .aircraft: .aircraft
        case .satellites: .satellites
        }
    }
}

struct TVRoot: View {
    @ObservedObject var client: TVClient
    @Binding var keepAwake: Bool
    @State private var page = TVPage.globe
    @State private var connection = false
    @FocusState private var tab: TVPage?
    @Namespace private var navigation
    var body: some View {
        ZStack {
            if !client.connected || connection {
                TVPairing(client: client, showConnection: $connection, keepAwake: $keepAwake)
            } else {
                VStack(spacing: 26) {
                    HStack(spacing: 12) {
                        TVBrand(compact: true).layoutPriority(1)
                        Spacer(minLength: 5)
                        ForEach(TVPage.allCases, id: \.self) { item in
                            Button {
                                page = item
                            } label: {
                                Label(item == .satellites ? "Satellites" : item.rawValue, systemImage: item.icon)
                            }
                            .buttonStyle(TVButtonStyle(selected: page == item, compact: true))
                            .focused($tab, equals: item)
                            .accessibilityLabel(item.rawValue)
                            .accessibilityAddTraits(page == item ? .isSelected : [])
                            .prefersDefaultFocus(page == item, in: navigation)
                        }
                        Spacer(minLength: 5)
                        if page == .aprs || page == .aircraft || page == .satellites {
                            TVListeningPicker(client: client, compact: true)
                        }
                        Button { connection = true } label: {
                            Label("Mac", systemImage: "desktopcomputer")
                        }.buttonStyle(TVButtonStyle()).accessibilityLabel(client.connectionStatus)
                        if client.listening && page != .spectrum {
                            Button { client.setListening(false) } label: {
                                Image(systemName: "speaker.wave.2.fill")
                            }.buttonStyle(TVButtonStyle(selected: true)).accessibilityLabel("Mute TV")
                        }
                    }.focusSection()
                    Rectangle().fill(.white.opacity(0.13)).frame(height: 1)
                    Group {
                        switch page {
                        case .globe: TVGlobeView(client: client)
                        case .spectrum: TVSpectrumView(client: client)
                        case .aprs: TVAPRSView(client: client)
                        case .aircraft: TVAircraftView(client: client)
                        case .satellites:
                            TVSatelliteView(library: client.library, downloading: client.satelliteDownloading,
                                            status: client.satelliteMessage, download: client.downloadSatellites)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onExitCommand { tab = page }
                }
                .focusScope(navigation)
                .onPlayPauseCommand { client.setListening(!client.listening) }
            }
        }
        .padding(.horizontal, 96).padding(.vertical, 64)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TVBackground()).ignoresSafeArea()
        .onChange(of: client.connected) { _, connected in if connected { connection = false } }
        .onChange(of: page, initial: true) { _, value in client.watch(value.feed) }
        .alert("Skywave TV", isPresented: Binding(get: { client.problem != nil },
                                                  set: { if !$0 { client.problem = nil } })) {
            Button("OK") { client.problem = nil }
        } message: { Text(client.problem ?? "") }
    }
}

private struct TVPairing: View {
    @ObservedObject var client: TVClient
    @Binding var showConnection: Bool
    @Binding var keepAwake: Bool
    @State private var selected: TVMac?
    @State private var key = ""
    @State private var forget: TVMac?
    var body: some View {
        HStack(spacing: 100) {
            VStack(alignment: .leading, spacing: 32) {
                TVBrand()
                Text(client.connected ? "Your connection" : "Connect to your Mac")
                    .font(.system(size: 66, weight: .bold)).minimumScaleFactor(0.8)
                if client.connected {
                    Text("The TV shares your Mac’s receivers. Tuning a shared receiver changes it for everyone listening.")
                    Text("Play/Pause controls TV sound. Disconnecting stops decoding and aircraft tracking started on this TV.")
                } else {
                    Text("1   Open Skywave SDR on your Mac. In Workspace, choose iPhone Remote and turn it on.")
                    Text("2   Select Show pairing key. Keep the Mac awake and on the same network as this TV.")
                    Text("3   Choose the Mac here and enter its key. You can use the Apple TV keyboard on your iPhone.")
                }
                Label("Encrypted local connection", systemImage: "lock.fill")
                    .font(.system(size: 25, weight: .medium)).foregroundStyle(Color.tvMint)
            }
            .font(.system(size: 32)).lineSpacing(5).frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 27) {
                Label(client.connectionStatus, systemImage: client.connected ? "checkmark.circle.fill" : "desktopcomputer")
                    .foregroundStyle(Color.tvSky).font(.system(size: 31, weight: .semibold)).lineLimit(3)
                if client.connected, let mac = client.selectedMac {
                    Button("Back to Skywave TV") { showConnection = false }
                    Button { keepAwake.toggle() } label: {
                        Label("Keep screen awake", systemImage: keepAwake ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(TVButtonStyle(selected: keepAwake))
                    .accessibilityValue(keepAwake ? "On" : "Off")
                    .accessibilityHint("Prevents the Apple TV screen saver while Skywave TV is active.")
                    Button("Disconnect") { client.disconnect() }
                    Button("Forget Mac") { forget = mac }
                } else if client.connecting {
                    ProgressView()
                    Button("Cancel") { client.disconnect() }
                } else if let mac = selected, client.macs.contains(where: { $0.id == mac.id }) {
                    Text(mac.name).font(.system(size: 42, weight: .bold)).lineLimit(1)
                    let saved = client.hasKey(for: mac)
                    SecureField(saved ? "Leave blank to use saved key" : "32-character pairing key", text: $key)
                        .autocorrectionDisabled()
                    Text("Saved in Keychain on this Apple TV after pairing.")
                        .font(.system(size: 24)).foregroundStyle(.secondary)
                    HStack(spacing: 22) {
                        Button("Connect") {
                            if let current = client.macs.first(where: { $0.id == mac.id }) {
                                client.connect(to: current, key: key)
                                key = ""
                            }
                        }.disabled(key.isEmpty && !saved)
                        Button("Change Mac") { selected = nil; key = "" }
                        if saved { Button("Forget") { forget = mac } }
                    }
                } else {
                    if client.macs.isEmpty {
                        Text("No Macs found yet. Allow Local Network access on both devices and check iPhone Remote on the Mac.")
                            .font(.system(size: 27)).foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            VStack(spacing: 20) {
                                ForEach(client.macs) { mac in
                                    Button {
                                        selected = mac
                                        key = ""
                                    } label: {
                                        HStack {
                                            Text(mac.name); Spacer()
                                            Image(systemName: client.hasKey(for: mac) ? "key.fill" : "chevron.right")
                                        }
                                    }
                                }
                            }.padding(16)
                        }.frame(height: min(CGFloat(client.macs.count) * 80 + 32, 344))
                    }
                    Button("Search again") { client.refreshDiscovery() }
                }
            }.buttonStyle(TVButtonStyle()).padding(48).frame(width: 790, alignment: .leading)
                .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 38))
        }
        .onDisappear { key = "" }
        .alert("Forget this Mac?", isPresented: Binding(get: { forget != nil }, set: { if !$0 { forget = nil } })) {
            Button("Forget", role: .destructive) { if let mac = forget { client.forget(mac) }; key = "" }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the pairing key from this Apple TV and disconnects the Mac.") }
    }
}
