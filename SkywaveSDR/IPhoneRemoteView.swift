import SwiftUI

@MainActor protocol RemoteSetupStatus: ObservableObject {
    var enabled: Bool { get }
    var status: String { get }
    var pairingKey: String { get }
    var connectedPhones: [IPhoneRemoteServer.ConnectedPhone] { get }
    func setEnabled(_ value: Bool)
    func resetPairing()
}

extension IPhoneRemoteServer: RemoteSetupStatus {}

struct IPhoneRemoteView<Remote: RemoteSetupStatus>: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var remote: Remote
    @State private var showingKey = false
    var body: some View {
        VStack(spacing: 0) {
            if studio {
                HStack {
                    StudioToolHeading(title: "iPhone Remote", symbol: "iphone",
                                      subtitle: "Pairing and local network access")
                    Spacer()
                    StudioStatus(label: remote.enabled ? "\(remote.connectedPhones.count) connected" : "Off",
                                 color: remote.enabled ? .green : .secondary)
                }
                .studioToolPanel(true, padding: 12)
                .padding([.horizontal, .top], 16)
            }
            controls
        }
        .frame(minWidth: 520, minHeight: 520)
        .studioToolWindow()
    }

    private var controls: some View {
        Form {
            Section {
                Toggle("Enable iPhone Remote", isOn: Binding(get: { remote.enabled }, set: remote.setEnabled))
                Label(remote.status, systemImage: remote.enabled ? "wifi" : "wifi.slash")
                    .foregroundStyle(.secondary)
            }
            Section("Pair your iPhone") {
                Text("Open Skywave Remote on the same Wi-Fi network, select this Mac, and enter its pairing key. The phone remembers the key in Keychain.")
                if remote.enabled {
                    Toggle("Show pairing key", isOn: $showingKey)
                    if showingKey {
                        Text(remote.pairingKey).font(.system(.body, design: .monospaced)).textSelection(.enabled).privacySensitive()
                        ShareLink("Share Pairing Key", item: remote.pairingKey)
                    }
                    Button("Reset Pairing Key", role: .destructive) { remote.resetPairing() }
                    Text("Reset disconnects every phone and requires pairing again.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Connected phones") {
                if remote.connectedPhones.isEmpty { Text("No phones connected").foregroundStyle(.secondary) }
                ForEach(remote.connectedPhones) { phone in
                    HStack {
                        Label(phone.name, systemImage: "iphone")
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Label(phone.throughputLabel, systemImage: "arrow.up")
                                .monospacedDigit()
                            Text("To iPhone").font(.caption).foregroundStyle(.secondary)
                        }
                        .fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("To \(phone.name): \(phone.throughputLabel)")
                    }
                }
                if !remote.connectedPhones.isEmpty {
                    Text("Recent outbound app data, averaged over about 2 seconds. Includes audio, spectrum and other messages; excludes network overhead and retransmissions.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Text("The iPhone selects an available receiver for independent listening and tuning. SDR choices include RF spectrum and waterfall; a free Kenwood supplies native Band B USB voice audio. Receiver Desk identifies the selected phone by name. Its APRS tab shares the Kenwood USB connection from Kenwood APRS Map, with stations, packets and received messages. To send a reviewed phone beacon, configure your callsign/path on the Mac, then choose Enable reviewed beacons when starting the service on the phone. After one-time KISS setup, the phone can start and stop the Kenwood APRS service with the Mac APRS window closed. Keep Skywave running and the Mac awake.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .studioDetailList(studio)
        .padding(studio ? 0 : 12)
    }
}
