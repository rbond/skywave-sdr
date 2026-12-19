import SwiftUI

/// The same app-owned sessions appear in Setup and Desk. Creating or closing a
/// view never opens/stops a radio. Connect, Scan and Stop are explicit actions.
@MainActor struct FerriteRadioPanel: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var hub: FerriteRadioHub = .shared
    var radioID: UUID? = nil
    var refreshUSB: (() -> Void)? = nil
    var allowsSetup = true
    var allowsTuning = false
    var openSetup: (() -> Void)? = nil
    var openAPRS: ((UUID) -> Void)? = nil
    @State private var diagnostics = false
    @State private var showSavedConnections = false
    @State private var aprsSetupRadio: PhysicalRadio?
    private var radios: [PhysicalRadio] { hub.radios.filter { radioID == nil || $0.id == radioID } }
    private var unverified: [RadioEndpoint] { hub.candidates.filter { hub.radio(for: $0.id) == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                #if os(macOS)
                if studio {
                    StudioToolHeading(title: "Radtel · Ferrite", symbol: "radio",
                                      subtitle: allowsTuning ? "Live radio state · Reviewed tuning" : "Live radio state · Connection setup")
                } else {
                    Label("Radtel · Ferrite", systemImage: "antenna.radiowaves.left.and.right").font(.headline)
                }
                #elseif os(iOS)
                if studio {
                    PhoneStudio.heading("Radtel · Ferrite", symbol: "radio",
                                        subtitle: allowsTuning ? "Live radio state · Reviewed tuning" : "Live radio state · Connection setup")
                } else {
                    Label("Radtel · Ferrite", systemImage: "antenna.radiowaves.left.and.right").font(.headline)
                }
                #else
                Label("Radtel · Ferrite", systemImage: "antenna.radiowaves.left.and.right").font(.headline)
                #endif
                Spacer()
                if let openSetup { Button("Open Receiver Setup", action: openSetup) }
                Button("Diagnostics", systemImage: "stethoscope") { diagnostics = true }
            }
            if !studio {
                Text(allowsTuning ? "Live radio state · Reviewed tuning" : "Live radio state · Connection setup").font(.subheadline).foregroundStyle(.secondary)
            }
            if hub.inventoryProblem {
                Text("The saved radio inventory could not be read. It has been preserved; connections are disabled until it is recovered.").foregroundStyle(.orange)
            }
            if hub.connectionChoices(radios.flatMap(\.endpoints)).contains(where: \.savedOnly) {
                Toggle("Show saved connections", isOn: $showSavedConnections)
            }
            ForEach(radios) { radio in
                let choices = hub.connectionChoices(radio.endpoints)
                let visible = choices.filter { showSavedConnections || !$0.savedOnly }
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("\(radio.name) · \(radio.hardwareIdentity.suffix(6).uppercased())").font(.headline)
                            Spacer(minLength: 4)
                            Button("APRS Setup…") { aprsSetupRadio = radio }.controlSize(.small)
                        }
                        Text("\(radio.firmware) · Verified radio identity").font(.caption).foregroundStyle(.secondary)
                        ForEach(visible) { choice in
                            FerriteEndpointRow(hub: hub, choice: choice, allowsSetup: allowsSetup, openAPRS: aprsAction(for: radio.id))
                        }
                        if visible.isEmpty {
                            Text("No cable detected. Reconnect it and choose Check USB in Receiver Setup.").foregroundStyle(.secondary)
                        }
                        if allowsSetup, choices.count > 1, !visible.isEmpty {
                            let preference = radio.preferredEndpointID ?? radio.endpoints.first?.id
                            let hidden = !visible.contains { $0.id == preference }
                            Picker("Preferred connection", selection: Binding(
                                get: { hidden ? "" : preference ?? "" },
                                set: { id in if let endpoint = radio.endpoints.first(where: { $0.id == id }) { hub.prefer(endpoint, radioID: radio.id) } })) {
                                if hidden { Text("Saved preference unavailable").tag("").disabled(true) }
                                ForEach(visible) { Text($0.title).tag($0.id) }
                            }
                            Text("Preference only. Switching or reconnecting is manual.").font(.caption).foregroundStyle(.secondary)
                        }
                        let ordered = visible.map(\.endpoint).sorted { a, b in
                            if a.id == radio.preferredEndpointID { return true }
                            if b.id == radio.preferredEndpointID { return false }
                            return a.id < b.id
                        }
                        if let session = ordered.compactMap({ hub.sessions[$0.id] }).first(where: { $0.phase == .live })
                            ?? ordered.compactMap({ hub.sessions[$0.id] }).first(where: { $0.state != nil }) {
                            FerriteStateView(session: session, allowsTuning: allowsTuning)
                        } else if ordered.contains(where: { hub.packetActivities[$0.id] != nil || hub.usbKISSSelected($0) }) {
                            Text("USB KISS supplies packets. Use a separate Bluetooth Link connection for live radio state, or return USB to Link after turning KISS off.").font(.caption).foregroundStyle(.secondary)
                        } else if !visible.isEmpty { Text("Connect an available endpoint to read the radio.").foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if allowsSetup, !unverified.isEmpty {
                GroupBox("Unverified connection candidates") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(hub.connectionChoices(unverified)) { FerriteEndpointRow(hub: hub, choice: $0) }
                        Text("A cable or Bluetooth name does not identify a radio. Connect to verify Ferrite and its hardware identity.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if allowsSetup {
            HStack {
                if let refreshUSB { Button("Check USB", action: refreshUSB) }
                Button(hub.bluetooth.scanning ? "Scanning…" : "Scan Bluetooth") { hub.scanBluetooth() }
                    .disabled(hub.bluetooth.scanning)
                if hub.bluetooth.scanning { Button("Stop Scan") { hub.bluetooth.stop() } }
            }
            Text(hub.bluetooth.status).font(.caption).foregroundStyle(.secondary)
            }
            if radios.isEmpty && unverified.isEmpty {
                Text("Connect the programming cable or enable Bluetooth on the radio, then check for a connection.").foregroundStyle(.secondary)
            }
            Text(allowsTuning ? "Tune a slot through Review and Apply. KISS owns its selected USB or Bluetooth endpoint; use the other transport's Link session for independent state and tuning. Nothing here keys the radio." : "Manage connections here. Reviewed tuning is in Receiver Desk. Mac USB / Bluetooth KISS reception is started in Radtel APRS Map; audio is not enabled here.")
                .font(.caption).foregroundStyle(.secondary)
            #if os(iOS)
            Text("Direct Radtel state and Bluetooth APRS work without a Mac or B.B. Link. Select Radtel in the APRS tab for packet tools. This live-state session stops in the background; an explicitly started APRS receiver can continue through Bluetooth notifications.")
                .font(.caption).foregroundStyle(.secondary)
            #endif
        }
        .groupBoxStyle(FerriteRadioCardStyle(studio: studio))
        .sheet(isPresented: $diagnostics) { RadioDiagnosticsView(targets: hub.diagnosticTargets, showsDone: true, refresh: refreshUSB) }
        .sheet(item: $aprsSetupRadio) { radio in FerriteAPRSSetupView(hub: hub, radioID: radio.id, openAPRS: openAPRS) }
    }
    private func aprsAction(for radioID: UUID) -> (() -> Void)? {
        guard let openAPRS else { return nil }
        return { openAPRS(radioID) }
    }
}

private struct FerriteRadioCardStyle: GroupBoxStyle {
    let studio: Bool
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            configuration.label.font(.headline)
            configuration.content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(studio ? 0 : 0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(studio ? 0 : 0.18)) }
        .studioDetailPanel(studio, padding: 0)
    }
}

@MainActor private struct FerriteEndpointRow: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var hub: FerriteRadioHub
    let choice: FerriteConnectionChoice
    private var endpoint: RadioEndpoint { choice.endpoint }
    var allowsSetup = true
    var openAPRS: (() -> Void)? = nil
    @State private var pin = ""
    @State private var confirmsUSBLink = false

    private var endpointActions: AnyLayout {
        #if os(iOS)
        if studio { return AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) }
        #endif
        return AnyLayout(HStackLayout(alignment: .firstTextBaseline))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let session = hub.sessions[endpoint.id]
            let packets = hub.packetActivities[endpoint.id]
            let kissSelected = hub.kissSelected(endpoint)
            let transport = endpoint.kind == .usbSerial ? "USB" : "Bluetooth"
            let present = hub.candidates.contains(where: { $0.id == endpoint.id })
            endpointActions {
                Label(choice.title, systemImage: endpoint.kind == .usbSerial ? "cable.connector" : "antenna.radiowaves.left.and.right")
                #if os(iOS)
                if !studio { Spacer() }
                #else
                Spacer()
                #endif
                #if os(macOS)
                if studio, packets != nil || session?.phase == .live {
                    StudioStatus(label: packets != nil ? "KISS" : "Link",
                                 color: packets?.connected == true || session?.phase == .live ? .green : .secondary)
                }
                #endif
                if packets != nil {
                    if let openAPRS { Button("Open APRS Map", action: openAPRS) }
                } else if session?.active == true {
                    Button(session?.phase == .stopping ? "Stopping…" : "Stop") { hub.stop(endpoint.id) }.disabled(session?.phase == .stopping)
                } else if kissSelected {
                    if let openAPRS { Button("Open APRS Map", action: openAPRS) }
                    Button("Connect \(transport) Link…") { confirmsUSBLink = true }.disabled(!present || hub.inventoryProblem)
                } else {
                    Button("Connect & Read") { hub.connect(endpoint) }.disabled(!present || hub.inventoryProblem || packets != nil)
                }
            }
            if let packets {
                Label(packets.stopping ? "Closing \(transport) KISS APRS" : "\(transport) in use for KISS APRS", systemImage: "dot.radiowaves.left.and.right")
                    .font(.callout.weight(.semibold)).foregroundStyle(packets.connected ? Color.green : .orange)
                Text("\(packets.status) · \(packets.packetCount) packets this session").font(.caption).foregroundStyle(.secondary)
                Text("Connect & Read uses Ferrite Link and is unavailable while APRS owns \(transport). Stop reception in the APRS Map, then turn KISS off on this endpoint before using Link. The other transport remains independent.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if kissSelected, session?.active != true {
                Label("Last selected: KISS / \(endpoint.kind == .usbSerial ? "Cable" : "Bluetooth")", systemImage: "info.circle").font(.callout.weight(.semibold))
                Text("APRS reception is stopped. Stopping the app’s receiver does not turn KISS off on the radio. Current radio mode is unconfirmed; use Open APRS Map for packets, or Connect \(transport) Link after changing the handheld's routing.")
                    .font(.caption).foregroundStyle(.secondary)
                if let failure = session?.failure {
                    Label("Last Link attempt: \(failure.localizedDescription)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text(session?.status ?? (present ? "Available candidate · Not connected" : "Not in current discovery · Check again or scan"))
                    .font(.caption).foregroundStyle(session?.failure == nil ? Color.secondary : .orange)
                if endpoint.kind == .usbSerial, session?.active != true {
                    Text("Connect & Read needs KISS off and Cable Port → Link on the radio. A manually changed mode is not known until confirmed or observed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if hub.radio(for: endpoint.id) == nil { Text(endpoint.label).font(.caption).foregroundStyle(.secondary) }
            if session?.phase == .pin, !allowsSetup {
                Text("Complete Bluetooth authentication in Receiver Setup.").font(.caption).foregroundStyle(.secondary)
            }
            if session?.phase == .pin, allowsSetup {
                HStack {
                    SecureField("Radio Bluetooth PIN", text: $pin).frame(maxWidth: 200)
                    Button("Unlock") { let value = pin; pin = ""; session?.authenticate(value) }
                        .disabled(!(4...6).contains(pin.count) || !pin.utf8.allSatisfy { (48...57).contains($0) })
                }
                Text("PIN attempts are never retried automatically or saved.").font(.caption).foregroundStyle(.secondary)
            }
        }
        #if os(macOS)
        .padding(studio ? 9 : 0)
        .background {
            if studio { RoundedRectangle(cornerRadius: 8).fill(StudioDeskColors.workArea) }
        }
        #endif
        .onDisappear { pin = "" }
        .confirmationDialog("Confirm \(endpoint.kind == .usbSerial ? "USB" : "Bluetooth") Is Ready for Link", isPresented: $confirmsUSBLink, titleVisibility: .visible) {
            Button("Port Is Ready · Connect & Read") { hub.connectLinkAfterModeChange(endpoint) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(endpoint.kind == .usbSerial
                 ? "Stop USB APRS reception. KISS must be off the USB port; it may remain assigned to Bluetooth. Select Cable Port → Link (0 9 2 3) on the handheld, then connect. This button connects and reads; it does not change radio routing."
                 : "Stop Bluetooth APRS reception and close other Bluetooth clients. Turn KISS off Bluetooth on the handheld (0 5 3), or assign it to Cable (0 5 8), then connect. This button connects and reads; it does not change radio routing.")
        }
    }
}

@MainActor private struct FerriteStateView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var session: FerriteRadioSession
    var allowsTuning = false
    @State private var showsTuning = false
    var body: some View {
        if let state = session.state {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let fresh = session.phase == .live && state.isFresh(at: context.date)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("\(fresh ? "Live" : "Last read · Not current") · \(session.endpoint.kind == .usbSerial ? "USB" : "Bluetooth") · \(state.readAt.formatted(date: .omitted, time: .standard))")
                            .font(.caption).foregroundStyle(fresh ? Color.green : .orange)
                        if allowsTuning {
                            Spacer(minLength: 4)
                            Button("Tune…") { showsTuning = true }.controlSize(.mini).disabled(!fresh)
                        }
                    }
                    HStack {
                        Label("\(state.batteryPercent)% · \(String(format: "%.2f", Double(state.batteryMillivolts) / 1000)) V", systemImage: "battery.100percent")
                        Spacer()
                        Text("GPS \(["off", "searching", "fix"][Int(state.gps)]) · \(state.satellites) satellites")
                    }.font(.callout)
                    ForEach(state.slots) { slot in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(slot.label).font(.headline).frame(width: studio ? 26 : 20)
                                #if os(macOS)
                                .padding(.vertical, studio ? 5 : 0)
                                .background {
                                    if studio {
                                        RoundedRectangle(cornerRadius: 6).fill(StudioDeskColors.accent.opacity(
                                            state.activeSlot == slot.id ? 0.24 : 0.08))
                                    }
                                }
                                #elseif os(iOS)
                                .padding(.vertical, studio ? 5 : 0)
                                .background {
                                    if studio {
                                        RoundedRectangle(cornerRadius: 6).fill(PhoneStudio.accent.opacity(
                                            state.activeSlot == slot.id ? 0.22 : 0.08))
                                    }
                                }
                                #endif
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(format: "%.6f MHz", Double(slot.frequencyHz) / 1_000_000)).font(.system(.title3, design: .monospaced))
                                    #if os(iOS)
                                    .lineLimit(studio ? 1 : nil).minimumScaleFactor(studio ? 0.7 : 1)
                                    #endif
                                Text([slot.source, slot.modeLabel, slot.name].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(slot.flags & 128 != 0 ? "Off" : state.activeSlot == slot.id ? "Active" : "Other slot")
                                if slot.flags & 4 != 0 { Text("Squelch open") }
                                if slot.flags & 2 != 0 { Text("Scanning") }
                                if slot.flags & 8 != 0 { Text("Radio transmitting").foregroundStyle(.orange) }
                                if slot.flags & 64 != 0 { Text("Muted") }
                                if let signal = slot.signalDBm { Text("\(signal) dBm") }
                            }.font(.caption)
                        }.padding(.vertical, 5)
                        #if os(macOS)
                        .padding(.horizontal, studio ? 7 : 0)
                        .background {
                            if studio && slot.id == state.activeSlot {
                                RoundedRectangle(cornerRadius: 8).fill(StudioDeskColors.accent.opacity(0.09))
                            }
                        }
                        #endif
                    }
                    Text(session.cableAudioActive ? "Radio-reported slot state · USB cable audio active · RF I/Q unavailable." : "Radio-reported slot state. This panel does not capture audio or RF spectrum.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .opacity(fresh ? 1 : 0.65)
            }
            .sheet(isPresented: $showsTuning) { FerriteTuningView(session: session) }
        }
    }
}
