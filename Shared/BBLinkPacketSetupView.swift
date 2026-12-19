import SwiftUI

@MainActor struct BBLinkPacketSetupView: View {
    @ObservedObject var session: BBLinkAPRSSession
    @ObservedObject var model: BBLinkPacketSetupModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = "Local APRS"
    @State private var band = 1
    @State private var frequency = "144.390000"
    @State private var speed = 1200
    @State private var selectedID: UUID?
    init(session: BBLinkAPRSSession) {
        self.session = session; model = session.packetSetup
    }
    private var draft: PacketRadioPreset? {
        guard let hz = try? PacketRadioSettings.frequency(frequency) else { return nil }
        let value = PacketRadioPreset(id: selectedID ?? UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            band: band, frequency: hz, bitsPerSecond: speed)
        return value.valid ? value : nil
    }
    private var canControl: Bool { session.running && session.radioConnected && session.foreground && !session.sending && !model.busy }
    var body: some View {
        NavigationStack {
            Form {
                #if os(macOS)
                Section("Skywave APRS station") {
                    TextField("My callsign / SSID", text: $session.callsign)
                    TextField("Digipeater path (blank = direct RF)", text: $session.path)
                    Text("Used by Skywave’s beacons, messages and acknowledgements. These are separate from the radio’s native APRS settings.")
                        .font(.caption).foregroundStyle(.secondary)
                }.disabled(model.busy || session.sending || session.stopping || session.inbox.hasPending)
                #endif
                Section("Read connected radio") {
                    Text("Reading briefly pauses APRS, leaves KISS for the radio's command interface, then resumes KISS. Setup sends no RF packet and turns reviewed beacons off.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(session.usesAdapterStatus ? "B.B. Link may restore its previous TNC mode/band on disconnect. Apply a preset again after reconnecting if needed; Skywave never applies one automatically." : "The Mac connects directly to the radio over Bluetooth. Menu 983 (KISS) must use Bluetooth. Setup leaves the radio in KISS; presets are never applied automatically on reconnect.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(model.busy ? "Working with radio…" : "Read Packet Settings") { Task { await model.read() } }
                        .disabled(!canControl)
                    if let settings = session.packetSettings {
                        LabeledContent("Radio", value: settings.model + " · " + settings.firmware)
                        LabeledContent("Data band", value: settings.band == 0 ? "A" : "B")
                        LabeledContent("Frequency", value: PacketRadioSettings.mhz(settings.selected.frequency) + " MHz")
                        LabeledContent("Packet speed", value: "\(settings.bitsPerSecond) bps")
                        Text("Read \(settings.readAt.formatted(date: .abbreviated, time: .standard)). Historical read on this connection; the radio is not polled for tuning during packet reception.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Copy Last Read into Preset") {
                            band = settings.band; frequency = PacketRadioSettings.mhz(settings.selected.frequency); speed = settings.bitsPerSecond
                            selectedID = nil
                        }.disabled(model.busy)
                    }
                    Text(model.status).font(.callout).textSelection(.enabled)
                }
                if model.needsManualRecovery, !model.busy {
                    Section("Check handheld packet mode") {
                        Text("Setup did not complete. Check the saved recovery values, restore the intended data band and KISS mode on the handheld, and keep Menu 983 on Bluetooth. Complete a fresh read or acknowledge manual recovery before enabling beacons.")
                            .font(.callout).foregroundStyle(.orange)
                        Button("I Restored Packet Mode on the Handheld") { model.acknowledgeManualRecovery() }
                    }
                }
                Section("Packet preset · desired settings") {
                    TextField("Preset name", text: $name)
                    Picker("Data band", selection: $band) { Text("A").tag(0); Text("B").tag(1) }
                    TextField("Frequency in MHz", text: $frequency)
                        #if os(iOS)
                        .keyboardType(.numbersAndPunctuation)
                        #endif
                    Picker("Packet speed", selection: $speed) { Text("1200 bps").tag(1200); Text("9600 bps").tag(9600) }
                    Text("Presets use FM VFO. If the target band is in Call or memory mode, review includes switching it to VFO. Read first to enable changes. In single-band display, changing the data band also activates it. Saved channels and USB routing are not changed.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Save Preset") { if let draft { model.save(draft) } }.disabled(draft == nil)
                    Button("Read Fresh Settings & Review Changes") { if let draft { Task { await model.review(draft) } } }
                        .disabled(draft == nil || !canControl || session.packetSettings == nil)
                }.disabled(model.busy)
                if !model.presets.isEmpty {
                    Section("Saved on this device") {
                        ForEach(model.presets) { preset in
                            HStack {
                                Button {
                                    selectedID = preset.id; name = preset.name; band = preset.band
                                    frequency = PacketRadioSettings.mhz(preset.frequency); speed = preset.bitsPerSecond
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(preset.name).font(.headline)
                                        Text(preset.summary).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button(role: .destructive) { model.delete(preset.id); if selectedID == preset.id { selectedID = nil } } label: {
                                    Image(systemName: "trash")
                                }.buttonStyle(.borderless).accessibilityLabel("Delete \(preset.name)")
                            }
                        }
                        Text("Loading or saving a preset changes this form only. The radio changes only after a fresh review and Apply.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.disabled(model.busy)
                }
                if let recovery = model.recovery {
                    Section {
                        DisclosureGroup("Last saved packet recovery") {
                            Text("\(recovery.settings.model) · \(recovery.settings.firmware) · \(recovery.savedAt.formatted())").font(.caption)
                            Text("Data band \(recovery.settings.band == 0 ? "A" : "B") · \(recovery.settings.bitsPerSecond) bps · active band \(recovery.settings.activeBand == 0 ? "A" : "B")")
                            ForEach(recovery.settings.bands, id: \.band) { value in
                                Text("\(value.band == 0 ? "A" : "B"): \(PacketRadioSettings.mhz(value.frequency)) MHz · mode \(value.mode) · \(value.sourceDescription)")
                                    .font(.system(.caption, design: .monospaced))
                                if value.source != 0, let frequency = value.vfoFrequency, let mode = value.vfoMode {
                                    Text("Underlying VFO: \(PacketRadioSettings.mhz(frequency)) MHz · mode \(mode)")
                                        .font(.system(.caption, design: .monospaced))
                                }
                            }
                            Text("Recovery is bound to the paired radio's Bluetooth address, model and firmware. Broader saved configurations remain on Mac USB.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .studioDetailPage("Packet Setup", symbol: "slider.horizontal.3",
                              subtitle: "Kenwood · Bluetooth KISS · Station and packet presets")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(model.busy) } }
            .interactiveDismissDisabled(model.busy)
            .sheet(item: Binding(get: { model.preview }, set: { if $0 == nil { model.cancelPreview() } })) { preview in
                BBLinkPacketSetupReview(session: session, model: model, preview: preview)
            }
            .onDisappear { model.cancelPreview() }
        }
        #if os(macOS)
        .frame(width: 620, height: 680)
        #endif
    }
}

@MainActor struct BBLinkPacketSetupReview: View {
    @ObservedObject var session: BBLinkAPRSSession
    @ObservedObject var model: BBLinkPacketSetupModel
    let preview: PacketRadioSetupPreview

    var body: some View {
        NavigationStack {
            Form {
                Section(preview.preset.name) {
                    Text(preview.preset.summary).font(.headline)
                    ForEach(preview.changes, id: \.self) { Text($0) }
                    Text("Reception pauses during Apply. Starting packet settings are saved first, changes are read back, and KISS resumes in receive-only mode. No RF packet is sent by setup.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    Section {
                        Button("Apply Reviewed Packet Setup") { Task { await model.applyReviewed() } }
                            .disabled(model.busy || preview.changes.isEmpty || timeline.date >= preview.expiresAt || !session.foreground)
                        Text(timeline.date < preview.expiresAt ? "Review expires in \(max(0, Int(preview.expiresAt.timeIntervalSince(timeline.date)))) seconds." : "Review expired. Cancel and read again.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .studioDetailPage("Review Packet Setup", symbol: "doc.text.magnifyingglass",
                              subtitle: preview.baseline.model + " · " + preview.baseline.firmware)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancelPreview() } } }
        }
        #if os(macOS)
        .frame(width: 580, height: 460)
        #endif
    }
}
