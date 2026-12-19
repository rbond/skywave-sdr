import SwiftUI

struct RemoteRadtelStartReview: Identifiable {
    let id = UUID()
    let context: UUID
    let receiver: String
    let control: RemoteRadtelControlState
}

@MainActor struct RemoteRadtelStartView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var model: RemoteAPRSModel
    let review: RemoteRadtelStartReview
    let start: (RemoteRadtelServiceRequest) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var endpointID: String
    @State private var showSaved = false
    @State private var confirmsKISS = false
    @State private var allowBeacons = false
    @State private var allowMessages = false
    init(model: RemoteAPRSModel, review: RemoteRadtelStartReview, start: @escaping (RemoteRadtelServiceRequest) -> Void) {
        self.model = model; self.review = review; self.start = start
        _endpointID = State(initialValue: review.control.preferredEndpointID ?? "")
    }
    // Plugging or unplugging a cable can change availability without changing
    // the radio context. Follow current choices, never a frozen review list.
    private var control: RemoteRadtelControlState? {
        guard let current = model.state?.radtel, current.context == review.context,
              let control = current.control, !control.running else { return nil }
        return control
    }
    private var endpoint: RemoteRadtelEndpoint? {
        control?.endpoints.first { $0.id == endpointID && $0.selectable }
    }
    private var selection: Binding<String> {
        Binding(get: { endpoint?.id ?? "" }, set: { endpointID = $0 })
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Start Radtel KISS APRS") {
                    if studio {
                        // A long USB name can be truncated in the native menu.
                        PhoneStudio.heading(review.receiver, symbol: "desktopcomputer",
                                            subtitle: endpoint.map { "\($0.transport.rawValue) · \($0.label)" } ?? "")
                    } else { Text(review.receiver).font(.headline) }
                    Picker("Mac connection", selection: selection) {
                        Text("Select a verified connection").tag("")
                        ForEach(control?.visibleEndpoints(showSaved: showSaved) ?? []) { endpoint in
                            Text("\(endpoint.transport.rawValue) · \(endpoint.label)").tag(endpoint.id)
                                .disabled(!endpoint.selectable)
                        }
                    }
                    if control?.endpoints.contains(where: { $0.savedOnly == true }) == true {
                        Toggle("Show saved connections", isOn: $showSaved)
                    }
                    if let endpoint {
                        Text("On the handheld, set APRS mode to KISS and KISS port to \(endpoint.transport == .bluetooth ? "Bluetooth" : "Cable"). Check its APRS frequency, modem, power and antenna. Stop other clients of this endpoint first. Start opens the connection on the Mac without changing radio settings.").font(.callout)
                    } else if let control, !control.canStart {
                        Text(control.endpoints.first?.blocker ?? "No verified connection is available on the Mac.").foregroundStyle(.orange)
                    }
                    Toggle("I confirmed this radio and its KISS port", isOn: $confirmsKISS)
                        .disabled(endpoint == nil)
                    Toggle("Enable reviewed beacons", isOn: $allowBeacons).disabled(endpoint == nil || control?.transmitBlocker != nil)
                    Toggle("Enable message sending", isOn: $allowMessages).disabled(endpoint == nil || control?.transmitBlocker != nil)
                    if let blocker = control?.transmitBlocker { Text(blocker).font(.caption).foregroundStyle(.orange) }
                    Text("Transmit starts off. Each beacon/message needs its existing review and confirmation. Automatic message ACKs and movement beaconing start off. An interrupted packet write must be recovered on the Mac.").font(.caption).foregroundStyle(.secondary)
                    if control == nil { Text("The Mac's radio or connection changed. Cancel and open a fresh Start review.").foregroundStyle(.orange) }
                }
                .listRowBackground(studio ? PhoneStudio.surface : nil)
                Section {
                    Button("Start APRS") {
                        guard let endpoint, confirmsKISS, !model.serviceBusy else { return }
                        start(.init(id: UUID(), context: review.context, running: true, endpointID: endpoint.id,
                            confirmsKISS: confirmsKISS, allowBeacons: allowBeacons, allowMessages: allowMessages))
                        dismiss()
                    }.disabled(endpoint == nil || !confirmsKISS || model.serviceBusy)
                }
            }
                .onChange(of: endpoint?.id, initial: true) { _, id in
                    if id == nil { endpointID = "" }
                    confirmsKISS = false; allowBeacons = false; allowMessages = false
                }
                .onChange(of: control?.transmitBlocker) { _, _ in allowBeacons = false; allowMessages = false }
                .studioDetailPage("Start APRS", symbol: "radio", subtitle: "Radtel KISS through your Mac")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
