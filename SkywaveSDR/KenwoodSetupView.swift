import SwiftUI

@MainActor
struct KenwoodSetupView: View {
    @ObservedObject var model: KenwoodSetupModel
    let port: SerialPacketPort
    let operationInProgress: Bool
    let read: () async -> Void
    let apply: () async -> Void
    var guidedMode: KenwoodTNCMode? = nil
    var pausesReception = true
    @State private var manual = false
    @Environment(\.dismiss) private var dismiss

    private var busy: Bool { operationInProgress || model.isBusy }
    private var guided: Bool { guidedMode != nil && !manual }
    private var title: String {
        if guided, let guidedMode { return "Configure Radio for \(guidedMode.label)" }
        return "Kenwood Setup"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: "radio").font(.title2.bold())
            HStack {
                Text("\(port.name) · \(URL(fileURLWithPath: port.path).lastPathComponent)").font(.callout).foregroundStyle(.secondary)
                KenwoodBatteryIndicator(portID: port.id)
            }
            Text(pausesReception
                 ? "Setup briefly pauses this Kenwood’s packet reception. SDR receivers continue independently. Reception resumes with Skywave’s KISS transmit toggle off."
                 : "Stop other Kenwood sessions before reading or applying settings. SDR receivers continue independently. Changes are applied only when you choose Apply to Radio.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if let current = model.settings {
                        Text("\(current.model) · Firmware \(current.firmware ?? "not reported")").font(.headline)
                        Text("Current: \(current.mode.label) · \(current.band.label) · \(current.speed?.label ?? "packet speed not reported")")
                            .font(.callout).foregroundStyle(.secondary)
                        if guided {
                            Text("North American APRS: \(current.band.label) · 144.390 MHz · 1200 bps · FM")
                                .font(.callout)
                            Text("Review the changes below, then apply them to the radio. You can adjust settings manually afterward.")
                                .font(.callout).foregroundStyle(.secondary)
                            Button("Adjust Manually") { manual = true; model.useManualSetup() }
                        } else {
                            Picker("TNC mode", selection: $model.draft.mode) {
                                ForEach(KenwoodTNCMode.allCases) { Text($0.label).tag($0) }
                            }
                            Picker("Data band", selection: Binding(get: { model.draft.band }, set: { model.selectBand($0) })) {
                                ForEach(KenwoodBand.allCases) { Text($0.label).tag($0) }
                            }
                            Picker("Packet speed", selection: $model.draft.speed) {
                                ForEach(KenwoodPacketSpeed.allCases) { Text($0.label).tag($0) }
                            }
                            .disabled(current.speed == nil)
                            LabeledContent("Frequency (MHz)") {
                                TextField("144.390000", text: $model.draft.frequencyMHz).textFieldStyle(.roundedBorder)
                            }
                            .disabled(current.bands[model.draft.band]?.frequency == nil || current.bands[model.draft.band]?.memoryMode != 0)
                            Picker("\(model.draft.band.label) squelch", selection: $model.draft.squelch) {
                                if current.bands[model.draft.band]?.squelch == nil {
                                    Text("Not reported").tag(nil as Int?)
                                }
                                ForEach(0...5, id: \.self) { level in
                                    Text(level == 0 ? "0 — Open" : "\(level)").tag(Optional(level))
                                }
                            }
                            .disabled(current.bands[model.draft.band]?.squelch == nil)
                            Text("Raise squelch just enough to silence background noise if a KISS beacon waits in STA. Higher levels can exclude weak packets. Applies to the selected data band after Apply to Radio.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if current.bands[model.draft.band]?.memoryMode != 0 {
                            Text("Select VFO on the handheld to allow frequency changes. Memory channels are left intact.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("APRS/KISS uses FM on the data band. Entering APRS sets radio beacon control to Manual; setup does not send a beacon.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let problem = model.problem { Text(problem).font(.callout).foregroundStyle(.orange) }
                        if !model.changes.isEmpty {
                            GroupBox("Changes to apply") {
                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(model.changes, id: \.self) { Text($0).font(.callout) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else if model.problem == nil {
                            Text("The radio already matches these settings.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    GroupBox("USB routing on the handheld") {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("980: COM + AF/IF Output")
                            Text("982: PC Output APRS → USB")
                            Text("983: KISS TNC → USB")
                            Text("580: PC Output → Raw Packets (for Kenwood APRS output)")
                            Text("These routing menus do not have a verified remote command and must be set on the handheld.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .disabled(busy)
                .padding(.trailing, 4)
            }
            HStack(alignment: .top, spacing: 10) {
                if busy { ProgressView().controlSize(.small) }
                Text(model.status).font(.callout).foregroundStyle(model.failed ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Read Current Settings") { Task { await readSettings() } }.disabled(busy)
                Spacer()
                Button("Done") { dismiss() }.disabled(busy)
                Button("Apply to Radio") { Task { await apply() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || model.settings == nil || model.problem != nil || model.changes.isEmpty)
            }
        }
        .padding(20).frame(width: 560, height: 650)
        .interactiveDismissDisabled(busy)
        .task { if guided { await readSettings() } }
    }

    private func readSettings() async {
        await read()
        if guided, let guidedMode { model.prepare(for: guidedMode) }
    }
}
