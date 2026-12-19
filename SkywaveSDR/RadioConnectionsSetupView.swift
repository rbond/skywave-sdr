import SwiftUI

enum MacRadioConnectionDiscovery {
    static func register(ports: [SerialPacketPort], audio: [KenwoodAudioDevice], bluetooth: [KenwoodBluetoothPeer], registry: RadioRegistry) {
        for port in ports where port.supportsKenwoodSetup {
            var endpoint = RadioConnectionIdentity.kenwoodPort(port.id)
            endpoint.identityKey = "kenwood-usb-device:\(port.physicalUSBIdentity ?? port.id)"
            endpoint.label = "\(port.name) · \(port.path)"
            _ = try? registry.registerKenwood(endpoint)
        }
        for peer in bluetooth {
            var endpoint = RadioConnectionIdentity.kenwoodPort("kenwood-bluetooth:\(peer.id)")
            endpoint.label = "\(peer.name) · \(peer.address.map { String(format: "%02X", $0) }.joined(separator: ":"))"
            _ = try? registry.registerKenwood(endpoint)
        }
        for device in audio {
            _ = try? registry.registerKenwood(.init(id: "kenwood-audio:\(device.id)", kind: .usbAudio,
                label: "\(device.name) · \(device.id)", capabilities: [.receiveAudio]))
        }
    }
}

/// Connection association belongs in Setup. The Desk remains a receiver/status
/// surface and retains the established USB/audio selectors and saved settings.
@MainActor struct RadioConnectionsSetupView: View {
    @Environment(\.studioMapDetail) private var studio
    @StateObject private var model: RadioRegistryObserver
    @ObservedObject private var ferrite: FerriteRadioHub
    @State private var expanded = false
    @State private var showSavedConnections = false
    @State private var primary = ""
    @State private var secondary = ""
    @State private var confirming = false
    @State private var problem: String?
    init(registry: RadioRegistry, ferrite: FerriteRadioHub? = nil, expanded: Bool = false) {
        self.ferrite = ferrite ?? .shared
        _model = StateObject(wrappedValue: .init(registry: registry))
        _expanded = State(initialValue: expanded)
    }
    private var usbRadios: [PhysicalRadio] { model.radios.filter { $0.driver == PhysicalRadioDriver.kenwood.rawValue && $0.endpoints.contains { $0.kind == .usbSerial } } }
    private var choices: [PhysicalRadio] { model.radios.filter { $0.driver == PhysicalRadioDriver.kenwood.rawValue && $0.id.uuidString != primary && !$0.endpoints.contains { $0.kind == .usbSerial } } }
    var body: some View {
        DisclosureGroup("Radio identities & connections", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                Text("One physical radio can have several connections. Ferrite hardware IDs match automatically. Kenwood USB, audio and Bluetooth need your explicit association; names alone are not evidence.")
                    .font(.callout).foregroundStyle(.secondary)
                let radios = model.radios
                let radtel = Dictionary(uniqueKeysWithValues: radios
                    .filter { $0.driver == PhysicalRadioDriver.ferrite.rawValue }
                    .map { ($0.id, ferrite.connectionChoices($0.endpoints)) })
                if radtel.values.joined().contains(where: \.savedOnly) {
                    Toggle("Show saved connections", isOn: $showSavedConnections)
                }
                ForEach(radios) { radio in
                    let choices = radtel[radio.id]?.filter { showSavedConnections || !$0.savedOnly }
                    let endpoints = choices?.map(\.endpoint) ?? radio.endpoints
                    GroupBox {
                        VStack(alignment: .leading, spacing: 6) {
                            if studio {
                                StudioSectionHeader(title: title(radio), symbol: "point.3.connected.trianglepath.dotted")
                            } else { Text(title(radio)).font(.headline) }
                            Text(radio.evidence == .explicitAssociation ? "Connections explicitly associated" : radio.evidence == .connectionIdentity ? "Connection identity · Physical association unverified" : "Reported hardware identity")
                                .font(.caption).foregroundStyle(.secondary)
                            if endpoints.isEmpty {
                                Text("No connections detected").font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(endpoints) { endpoint in
                                HStack {
                                    if studio {
                                        Image(systemName: endpoint.kind == .usbAudio ? "waveform" :
                                            endpoint.kind == .usbSerial || endpoint.kind == .usbIQ ? "cable.connector" : "dot.radiowaves.left.and.right")
                                            .foregroundStyle(StudioDeskColors.highlight).frame(width: 26)
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(choices?.first { $0.id == endpoint.id }?.title ?? label(endpoint))
                                        Text(endpoint.label).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                    Spacer()
                                    if radio.driver == PhysicalRadioDriver.kenwood.rawValue, radio.endpoints.count > 1, endpoint.kind != .usbSerial {
                                        Button("Separate") {
                                            do { try model.registry.separateKenwoodEndpoint(endpoint.id); problem = nil }
                                            catch { problem = error.localizedDescription }
                                        }.disabled(model.registry.leases.contains { $0.radioID == radio.id })
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !usbRadios.isEmpty {
                    Picker("USB control radio", selection: $primary) {
                        Text("Select USB radio").tag("")
                        ForEach(usbRadios) { Text(title($0)).tag($0.id.uuidString) }
                    }
                    Picker("Connection from the same handheld", selection: $secondary) {
                        Text("Select its Bluetooth or audio connection").tag("")
                        ForEach(choices) { radio in Text("\(title(radio)) · \(radio.endpoints.map(\.label).joined(separator: ", "))").tag(radio.id.uuidString) }
                    }
                    Button("Associate Connections…") { confirming = true }
                        .disabled(primary.isEmpty || secondary.isEmpty || model.registry.leases.contains { $0.radioID?.uuidString == primary || $0.radioID?.uuidString == secondary })
                    Text("Stop both sessions first. Confirm against the physical handheld; association changes local routing metadata only. Unassociated interfaces retain conservative Kenwood exclusion. The existing D-STAR USB-control recovery reminder remains in force.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let problem { Text(problem).foregroundStyle(.orange) }
                if model.registry.storageProblem { Text(RadioRegistryError.inventory.localizedDescription).foregroundStyle(.orange) }
            }.padding(.top, 10)
        }
        .studioToolPanel(studio, padding: 12)
        .confirmationDialog("Do these connections belong to the same physical Kenwood?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Associate This Handheld's Connections") {
                guard let a = UUID(uuidString: primary), let b = UUID(uuidString: secondary) else { return }
                do { try model.registry.associateKenwood(a, b); secondary = ""; problem = nil }
                catch { problem = error.localizedDescription }
            }
        } message: { Text("This does not change or query the radio. Two different handhelds must remain separate. You can separate the connection later while stopped.") }
        .onChange(of: primary) { _, _ in secondary = "" }
    }
    private func title(_ radio: PhysicalRadio) -> String { "\(radio.name) · \(radio.id.uuidString.prefix(6))" }
    private func label(_ endpoint: RadioEndpoint) -> String {
        switch endpoint.kind {
        case .usbSerial: "USB control / packet port"
        case .usbAudio: "USB receive audio"
        case .bluetoothClassic: endpoint.id.hasPrefix("kenwood-alias:") ? "Bluetooth serial alias" : "Bluetooth Classic"
        case .bbLink: "B.B. Link BLE bridge"
        case .bluetoothLE: "Bluetooth LE"
        case .usbIQ: "USB I/Q receiver"
        }
    }
}
