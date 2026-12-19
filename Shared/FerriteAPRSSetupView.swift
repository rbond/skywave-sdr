import SwiftUI

/// One shared sheet: existing Link sessions supply all reads and writes. Opening
/// this view never connects, switches a port, stops a receiver or sends RF.
@MainActor struct FerriteAPRSSetupView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var hub: FerriteRadioHub
    let radioID: UUID
    var openAPRS: ((UUID) -> Void)? = nil
    @ObservedObject var packets: RadtelAPRSManager = .shared
    @State private var control = ""
    @State private var showSavedConnections = false
    @Environment(\.dismiss) private var dismiss
    private var radio: PhysicalRadio? { hub.radios.first { $0.id == radioID } }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                if let radio {
                    let choices = hub.connectionChoices(radio.endpoints)
                    let visible = choices.filter { showSavedConnections || !$0.savedOnly }
                    let links = choices.filter { hub.sessions[$0.id]?.phase == .live }
                    Text("\(radio.name) · \(radio.hardwareIdentity.suffix(6).uppercased())").font(.headline)
                    if choices.contains(where: \.savedOnly) {
                        Toggle("Show saved connections", isOn: $showSavedConnections)
                    }
                    ForEach(visible) { choice in
                        let endpoint = choice.endpoint
                        HStack {
                            Text(choice.title).bold()
                            Spacer()
                            Text(hub.packetActivities[endpoint.id] != nil ? "KISS packet owner" : hub.sessions[endpoint.id]?.status ?? (hub.kissSelected(endpoint) ? "Last selected KISS · not current" : "Not connected"))
                                .foregroundStyle(.secondary).lineLimit(2)
                            if let session = hub.sessions[endpoint.id], session.active {
                                Button("Stop Link") { session.stop() }.controlSize(.small)
                            }
                        }.font(.caption).studioDetailPanel(studio, padding: 8)
                    }
                    Picker("Control Link", selection: Binding(get: { links.contains { $0.id == control } ? control : "" },
                                                               set: { control = $0 })) {
                        Text("Select an existing Link session").tag("")
                        ForEach(links) {
                            Text($0.title).tag($0.id)
                        }
                    }
                    if let session = hub.sessions[control], session.phase == .live {
                        FerriteAPRSEditor(session: session, hub: hub, radioID: radioID).id(session.id)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("APRS settings need Link, not KISS.").font(.headline)
                                Text("Connect & Read in Receiver Setup with KISS off on that endpoint, or keep a separate Link endpoint while the other port carries KISS. No automatic probe is sent here.")
                                Text("A KISS-owned endpoint cannot switch itself back to Link. Reviewed switching through a separate Link additionally requires firmware command support; standard user builds omit it. With only the iPhone's Bluetooth KISS connection, change KISS on the handheld before reading Link again.")
                                ForEach(visible.filter { !$0.savedOnly }) { choice in
                                    let endpoint = choice.endpoint
                                    Button("Connect Link · \(choice.title)") { hub.connect(endpoint); control = endpoint.id }
                                        .disabled(hub.kissSelected(endpoint) || hub.packetActivities[endpoint.id] != nil || hub.sessions[endpoint.id]?.active == true || !hub.candidates.contains { $0.id == endpoint.id })
                                }
                                Text("For USB Link, use Cable Port → Link explicitly. Bluetooth Link needs KISS off Bluetooth and other clients closed. Complete any PIN request in Receiver Setup.").font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if let receiver = packets.receivers[radioID], receiver.active {
                        Button("Stop This Radio's APRS Receiver", role: .destructive) { receiver.stop() }
                        Text("Stops this app's packets and cancels its queued transmissions. Stop packet clients on other devices yourself.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let openAPRS { Button("Open APRS Map") { openAPRS(radioID); dismiss() } }
                } else { Text("The verified physical radio is no longer available.") }
            }.padding()
            .studioDetailPage("Reviewed APRS Setup", symbol: "antenna.radiowaves.left.and.right",
                              subtitle: "Choose a verified Link to read settings and review changes.")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { control = radio?.endpoints.first { hub.sessions[$0.id]?.phase == .live }?.id ?? "" }
            .onChange(of: hub.revision) { _, _ in
                if hub.sessions[control]?.phase != .live, let id = radio?.endpoints.first(where: { hub.sessions[$0.id]?.phase == .live })?.id { control = id }
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 690, minHeight: 700)
        #endif
    }
}

@MainActor private struct FerriteAPRSEditor: View {
    @ObservedObject var session: FerriteRadioSession
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var hub: FerriteRadioHub
    let radioID: UUID
    @ObservedObject private var model: FerriteAPRSSetupModel
    @State private var mhz = ""
    @State private var power = 0
    @State private var disableBeacons = false
    @State private var target = FerriteAPRSHandoff.bluetoothKISS
    init(session: FerriteRadioSession, hub: FerriteRadioHub, radioID: UUID) {
        self.session = session; self.hub = hub; self.radioID = radioID; model = session.aprsSetup
    }
    private var input: FerriteAPRSInput? { try? .init(mhz: mhz, power: power, disableNativeBeacons: disableBeacons) }
    var body: some View {
        Form {
            Section("Read current radio settings") {
                Button(model.busy ? "Working…" : "Read APRS Settings") { model.read() }.disabled(model.busy)
                if session.hello?.supportsLineCommands != true {
                    Text("APRS record reads are available. This firmware build omits the line commands needed by this setup path to verify routing and apply changes. Use the handheld for Link/KISS switching.").foregroundStyle(.orange)
                }
                if let value = model.recordReadback {
                    Text("Read at \(value.readAt.formatted()) · \(session.endpoint.kind == .usbSerial ? "USB" : "Bluetooth") Link").font(.caption).foregroundStyle(.secondary)
                    if let routing = model.snapshot {
                        LabeledContent("APRS / KISS mode", value: routing.mode.rawValue)
                        LabeledContent("KISS port", value: routing.kissPort?.rawValue ?? "Off · remembered \(routing.port.rawValue)")
                        LabeledContent("Cable port", value: routing.cable.rawValue)
                    } else {
                        LabeledContent("Current KISS / cable routing", value: "Not read · command support unavailable")
                    }
                    if let frequency = model.snapshot?.frequencyHz ?? value.record.frequencyHz {
                        LabeledContent("Radio APRS frequency", value: String(format: "%.3f MHz", Double(frequency) / 1_000_000))
                    } else {
                        LabeledContent("Radio APRS frequency", value: "Region default · not resolved by this record")
                    }
                    if model.snapshot == nil, value.state.slots[2].flags & 16 != 0 {
                        LabeledContent("APRS slot C at this read", value: String(format: "%.3f MHz", Double(value.state.slots[2].frequencyHz) / 1_000_000))
                    }
                    LabeledContent("Radio APRS power", value: ["Low", "Mid", "High"][value.record.power])
                    LabeledContent("Radio callsign / SSID", value: "\(value.identity.callsign.isEmpty ? "Not set" : value.identity.callsign) · SSID \(value.record.ssid)")
                    LabeledContent("Radio packet path", value: value.record.path)
                    LabeledContent("Native beacon mode", value: value.record.nativeAutomaticBeacons ? "Automatic · mode \(value.record.beaconMode)" : value.record.beaconMode == 1 ? "Manual" : "Off")
                    DisclosureGroup("Radio-native packet fields") {
                        Text(value.record.comment.isEmpty ? "No radio comment" : value.record.comment)
                        if let delay = value.record.nativeTXDelay { LabeledContent("Native TX delay", value: "\(delay) ms") }
                        if let fx = value.record.nativeFX25 { LabeledContent("Native FX.25 check bytes", value: "\(fx)") }
                        Text("Skywave builds KISS packet callsign, SSID, path and comment from its own draft. Radio-native TX delay/FX.25/level settings do not configure host KISS frames in this firmware. This sheet changes only the reviewed radio RF settings/routing; it does not copy or replace your app draft.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let routing = model.snapshot {
                        Button("Load Read Frequency & Power") { load(routing) }.disabled(model.busy)
                        if !routing.writable { Text("This firmware/record is read-only here. Reviewed writes currently require v0.9.8, its documented 129-byte APRS record and advertised command support.").font(.caption).foregroundStyle(.orange) }
                    }
                }
            }
            if let before = model.snapshot {
                Section("Review focused RF setup") {
                    TextField("APRS frequency · MHz", text: $mhz)
                    Picker("APRS power", selection: $power) { Text("Low").tag(0); Text("Mid").tag(1); Text("High").tag(2) }
                    Toggle("Disable radio automatic beacons", isOn: $disableBeacons)
                    Text("64–300 MHz, 5 kHz steps. Frequency/power affect the radio's APRS slot, including KISS. RF changes require KISS off and stopped packet clients. All other APRS record bytes are preserved; disabling native beacons is included only when selected.").font(.caption).foregroundStyle(.secondary)
                    Button("Review RF Changes…") { if let input { model.prepare(.settings(input)) } }
                        .disabled(model.busy || input == nil || !before.writable || hub.aprsWriteBlocker(radioID: radioID) != nil)
                }
                Section("Reviewed connection handoff") {
                    Picker("Radio port routing", selection: $target) { ForEach(FerriteAPRSHandoff.allCases) { Text($0.rawValue).tag($0) } }
                    Text("The selected radio's other port changes; this control Link stays available for readback. To move KISS between USB and Bluetooth: return the old packet port to Link, connect that freed Link in Setup, then review KISS on the other port. Start packet reception explicitly afterward, with transmit off.").font(.caption).foregroundStyle(.secondary)
                    if target.kind == session.endpoint.kind { Text("This would change the control endpoint itself. Use the other Link connection, or the handheld if only one connection is available.").font(.caption).foregroundStyle(.orange) }
                    Button("Review Routing Change…") { model.prepare(.handoff(target)) }
                        .disabled(model.busy || !before.writable || target.kind == session.endpoint.kind || hub.aprsWriteBlocker(radioID: radioID) != nil)
                }
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                if let blocker = hub.aprsWriteBlocker(radioID: radioID) { Text(blocker).font(.caption).foregroundStyle(.orange) }
            }
            if let result = model.result { Section("Result") { Text(result).textSelection(.enabled) } }
        }
        .formStyle(.grouped)
        .studioDetailList(studio)
        .onAppear { target = session.endpoint.kind == .usbSerial ? .bluetoothKISS : .usbKISS; if let value = model.snapshot { load(value) } }
        .onChange(of: mhz) { _, _ in if !model.applying { model.cancelReview() } }
        .onChange(of: power) { _, _ in if !model.applying { model.cancelReview() } }
        .onChange(of: disableBeacons) { _, _ in if !model.applying { model.cancelReview() } }
        .onChange(of: target) { _, _ in if !model.applying { model.cancelReview() } }
        .onDisappear { model.interrupt() }
        .sheet(item: Binding(get: { model.review }, set: { if $0 == nil { model.cancelReview() } })) { value in
            FerriteAPRSReviewView(model: model, review: value)
        }
    }
    private func load(_ value: FerriteAPRSSnapshot) { mhz = String(format: "%.3f", Double(value.frequencyHz) / 1_000_000); power = value.record.power; disableBeacons = false }
}

@MainActor struct FerriteAPRSReviewView: View {
    @ObservedObject var model: FerriteAPRSSetupModel
    let review: FerriteAPRSReview
    @State private var confirmed = false
    var body: some View {
        NavigationStack {
            Form {
                Section("Frozen radio change") {
                    Text("Radtel · \(review.before.identity.hardwareIdentity?.suffix(6).uppercased() ?? "") · \(review.before.identity.firmware)").font(.headline)
                    Text("Control endpoint: \(review.endpointID.hasPrefix("usb:") ? "USB Link" : "Bluetooth Link")").font(.caption)
                    switch review.change {
                    case .settings(let input):
                        Text(String(format: "APRS frequency: %.3f → %@ MHz", Double(review.before.frequencyHz) / 1_000_000, input.frequencyText))
                        Text("APRS power: \(["Low", "Mid", "High"][review.before.record.power]) → \(["Low", "Mid", "High"][input.power])")
                        if input.disableNativeBeacons { Text("Radio-native automatic beacons → Off") }
                        Text("Other APRS fields, memory channels, tones and connection routing are preserved.").font(.caption)
                    case .handoff(let target):
                        Text(target.rawValue).font(.headline)
                        Text("Current: \(review.before.mode.rawValue) · KISS port \(review.before.port.rawValue) · cable \(review.before.cable.rawValue)")
                        Text("The control Link remains unchanged. No packet receiver or transmitter is started, and no saved channel is edited.").font(.caption)
                    }
                    Toggle("I stopped packet clients on all devices and checked the radio is idle", isOn: $confirmed)
                    Text("Apply rechecks identity and the full baseline, sends only these constrained changes, then independently reads the result. External devices/front-panel actions can still change the radio. An uncertain or partial result is never retried or rolled back automatically.").font(.caption).foregroundStyle(.secondary)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let expired = ContinuousClock.now >= review.deadline || Date.now >= review.expiresAt
                        Button("Apply Reviewed Change") { model.apply(review) }.disabled(!confirmed || expired || model.busy || model.review?.id != review.id)
                        Text(expired ? "Review expired. Read/review again." : "Single-use review · expires in 60 seconds.").font(.caption)
                    }
                }
            }.formStyle(.grouped)
                .studioDetailPage("APRS Setup Review", symbol: "checklist",
                                  subtitle: "Check the proposed change and confirm the radio is idle.")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancelReview() } } }
        }
        #if os(macOS)
        .frame(minWidth: 550, minHeight: 520)
        #endif
    }
}
