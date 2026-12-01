import SwiftUI

/// The same app-owned sessions appear in Setup and Desk. Creating or closing a
/// view never opens/stops a radio. Connect, Scan and Stop are explicit actions.
@MainActor struct FerriteRadioPanel: View {
    @ObservedObject var hub: FerriteRadioHub = .shared
    var radioID: UUID? = nil
    var refreshUSB: (() -> Void)? = nil
    var allowsSetup = true
    var allowsTuning = false
    var openSetup: (() -> Void)? = nil
    @State private var diagnostics = false
    private var radios: [PhysicalRadio] { hub.radios.filter { radioID == nil || $0.id == radioID } }
    private var unverified: [RadioEndpoint] { hub.candidates.filter { hub.radio(for: $0.id) == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Radtel · Ferrite", systemImage: "antenna.radiowaves.left.and.right").font(.headline)
                Spacer()
                if let openSetup { Button("Open Receiver Setup", action: openSetup) }
                Button("Diagnostics", systemImage: "stethoscope") { diagnostics = true }
            }
            Text(allowsTuning ? "Live radio state · Reviewed tuning" : "Live radio state · Connection setup").font(.subheadline).foregroundStyle(.secondary)
            if hub.inventoryProblem {
                Text("The saved radio inventory could not be read. It has been preserved; connections are disabled until it is recovered.").foregroundStyle(.orange)
            }
            ForEach(radios) { radio in
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("\(radio.name) · \(radio.hardwareIdentity.suffix(6).uppercased())").font(.headline)
                        Text("\(radio.firmware) · Verified radio identity").font(.caption).foregroundStyle(.secondary)
                        ForEach(radio.endpoints) { endpoint in
                            FerriteEndpointRow(hub: hub, endpoint: endpoint, allowsSetup: allowsSetup)
                        }
                        if allowsSetup, radio.endpoints.count > 1 {
                            Picker("Preferred connection", selection: Binding(
                                get: { radio.preferredEndpointID.flatMap { id in radio.endpoints.contains(where: { $0.id == id }) ? id : nil } ?? radio.endpoints[0].id },
                                set: { id in if let endpoint = radio.endpoints.first(where: { $0.id == id }) { hub.prefer(endpoint, radioID: radio.id) } })) {
                                ForEach(radio.endpoints) { Text($0.kind == .usbSerial ? "USB programming cable" : "Bluetooth LE").tag($0.id) }
                            }
                            Text("Preference only. Switching or reconnecting is manual.").font(.caption).foregroundStyle(.secondary)
                        }
                        let ordered = radio.endpoints.sorted { a, b in
                            if a.id == radio.preferredEndpointID { return true }
                            if b.id == radio.preferredEndpointID { return false }
                            return a.id < b.id
                        }
                        if let session = ordered.compactMap({ hub.sessions[$0.id] }).first(where: { $0.phase == .live })
                            ?? ordered.compactMap({ hub.sessions[$0.id] }).first(where: { $0.state != nil }) {
                            FerriteStateView(session: session, allowsTuning: allowsTuning)
                        } else { Text("Connect an available endpoint to read the radio.").foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if allowsSetup, !unverified.isEmpty {
                GroupBox("Unverified connection candidates") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(unverified) { FerriteEndpointRow(hub: hub, endpoint: $0) }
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
            Text(allowsTuning ? "Tune a slot through Review and Apply. APRS controls and audio are not enabled. Nothing here keys the radio." : "Manage connections here. Reviewed tuning is in Receiver Desk. APRS controls and audio are not enabled.")
                .font(.caption).foregroundStyle(.secondary)
            #if os(iOS)
            Text("Direct Radtel state works without a Mac or B.B. Link. This initial live-state session stops when the app enters the background.")
                .font(.caption).foregroundStyle(.secondary)
            #endif
        }
        .groupBoxStyle(FerriteRadioCardStyle())
        .sheet(isPresented: $diagnostics) { RadioDiagnosticsView(targets: hub.diagnosticTargets, showsDone: true, refresh: refreshUSB) }
    }
}

private struct FerriteRadioCardStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            configuration.label.font(.headline)
            configuration.content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.18)) }
    }
}

@MainActor private struct FerriteEndpointRow: View {
    @ObservedObject var hub: FerriteRadioHub
    let endpoint: RadioEndpoint
    var allowsSetup = true
    @State private var pin = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let session = hub.sessions[endpoint.id]
            let present = hub.candidates.contains(where: { $0.id == endpoint.id })
            HStack(alignment: .firstTextBaseline) {
                Label(endpoint.kind == .usbSerial ? "USB programming cable" : "Bluetooth LE", systemImage: endpoint.kind == .usbSerial ? "cable.connector" : "antenna.radiowaves.left.and.right")
                Spacer()
                if session?.active == true {
                    Button(session?.phase == .stopping ? "Stopping…" : "Stop") { hub.stop(endpoint.id) }.disabled(session?.phase == .stopping)
                } else {
                    Button("Connect & Read") { hub.connect(endpoint) }.disabled(!present || hub.inventoryProblem)
                }
            }
            Text(session?.status ?? (present ? "Available candidate · Not connected" : "Not in current discovery · Check again or scan"))
                .font(.caption).foregroundStyle(session?.failure == nil ? Color.secondary : .orange)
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
        .onDisappear { pin = "" }
    }
}

@MainActor private struct FerriteStateView: View {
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
                            Text(slot.label).font(.headline).frame(width: 20)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(format: "%.6f MHz", Double(slot.frequencyHz) / 1_000_000)).font(.system(.title3, design: .monospaced))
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
                    }
                    Text("Radio-reported slot state. No audio or RF spectrum is being captured.").font(.caption).foregroundStyle(.secondary)
                }
                .opacity(fresh ? 1 : 0.65)
            }
            .sheet(isPresented: $showsTuning) { FerriteTuningView(session: session) }
        }
    }
}
