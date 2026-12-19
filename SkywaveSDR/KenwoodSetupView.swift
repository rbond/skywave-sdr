import SwiftUI

@MainActor
struct KenwoodSetupView: View {
    @ObservedObject var model: KenwoodSetupModel
    @ObservedObject private var ownership = KenwoodUseMonitor.shared
    let port: SerialPacketPort
    let operationInProgress: Bool
    let read: () async -> Void
    let apply: () async -> Void
    var guidedMode: KenwoodTNCMode? = nil
    var pausesReception = true
    @State private var manual = false
    @State private var showConfigurations = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioMapDetail) private var studio

    private var busy: Bool { operationInProgress || model.isBusy }
    private var guided: Bool { guidedMode != nil && !manual }
    private var title: String {
        if guided, let guidedMode { return "Configure Radio for \(guidedMode.label)" }
        return "Kenwood Setup"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 14) {
            let subtitle = "\(port.name) · \(URL(fileURLWithPath: port.path).lastPathComponent)"
            if studio {
                HStack {
                    StudioToolHeading(title: title, symbol: "radio", subtitle: subtitle)
                    Spacer()
                    KenwoodBatteryIndicator(portID: port.id)
                }
            } else {
                Label(title, systemImage: "radio").font(.title2.bold())
                HStack {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                    KenwoodBatteryIndicator(portID: port.id)
                }
            }
            KenwoodControlRecoveryView()
            Text(pausesReception
                 ? "Setup briefly pauses this Kenwood’s packet reception. SDR receivers continue independently. Reception resumes with Skywave’s KISS transmit toggle off."
                 : "Stop other Kenwood sessions before reading or applying settings. SDR receivers continue independently. Changes are applied only when you choose Apply to Radio.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if let current = model.settings {
                        if studio {
                            VStack(alignment: .leading, spacing: 6) {
                                StudioSectionHeader(title: "Last read · \(current.model)", symbol: "clock")
                                Text("\(current.mode.label) · \(current.band.label) · \(current.speed?.label ?? "packet speed not reported")")
                                    .font(.body.monospacedDigit()).foregroundStyle(StudioDeskColors.highlight)
                                Text("Firmware \(current.firmware ?? "not reported") · \(current.readAt.formatted(date: .abbreviated, time: .standard))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .studioToolPanel(true)
                        } else {
                            Text("\(current.model) · Firmware \(current.firmware ?? "not reported")").font(.headline)
                            Text("Current: \(current.mode.label) · \(current.band.label) · \(current.speed?.label ?? "packet speed not reported")")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        KenwoodBandStatusView(portID: port.id, expanded: true)
                        if studio { StudioSectionHeader(title: "Transmit power", symbol: "bolt") }
                        ForEach(KenwoodBand.allCases) { band in
                            Picker("\(band.label) transmit power", selection: Binding(
                                get: { model.draft.powers[band] },
                                set: { model.draft.powers[band] = $0 })) {
                                if current.bands[band]?.power == nil { Text("Not reported").tag(nil as KenwoodTransmitPower?) }
                                ForEach(KenwoodTransmitPower.allCases, id: \.rawValue) { power in Text(power.label).tag(Optional(power)) }
                            }.disabled(current.bands[band]?.power == nil)
                        }
                        if let issue = current.configurationProblem {
                            Text("Recovery coverage: " + issue).font(.caption).foregroundStyle(.orange)
                        }
                        Text("A recovery snapshot is saved before applying changes. Power is a configured level, not measured wattage.")
                            .font(.caption).foregroundStyle(.secondary)
                        if studio {
                            Divider()
                            StudioSectionHeader(title: guided ? "Guided packet setup" : "Packet settings", symbol: "slider.horizontal.3")
                        }
                        if guided {
                            Picker("Packet data band", selection: Binding(get: { model.draft.band }, set: { model.selectBand($0) })) {
                                ForEach(KenwoodBand.allCases) { Text($0.label).tag($0) }
                            }
                            Text("The selected band handles APRS/KISS. In single-band mode, Apply also makes it active and keeps single-band display. The other band's tuning is preserved. Stop reception before choosing another band.")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("North American APRS: \(model.draft.band.label) · 144.390 MHz · 1200 bps · FM")
                                .font(.callout)
                            Text("Review the changes below, then apply them to the radio. You can adjust settings manually afterward.")
                                .font(.callout).foregroundStyle(.secondary)
                            Text("If tuning or FM requires leaving Call or memory, Apply switches the selected band to VFO after saving recovery. Saved channel contents stay intact; restore the saved configuration to return to the previous selection.")
                                .font(.caption).foregroundStyle(.secondary)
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
                        if !guided, current.bands[model.draft.band]?.memoryMode != 0 {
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
                .groupBoxStyle(StudioRadioSectionStyle(studio: studio))
                .disabled(busy)
                .padding(.trailing, 4)
            }
            HStack(alignment: .top, spacing: 10) {
                if busy { ProgressView().controlSize(.small) }
                Text(model.statusForDisplay(ownershipBlocker: ownership.startBlocker(for: port.id)))
                    .font(.callout).foregroundStyle(model.failed ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if studio { Divider() }
            HStack {
                Button("Read Current Settings") { Task { await readSettings() } }.disabled(busy)
                Spacer()
                Button("Radio Configurations…") { showConfigurations = true }.disabled(busy)
                Button("Done") { dismiss() }.disabled(busy)
                Button("Apply to Radio") { Task { await apply() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || model.settings == nil || model.problem != nil || model.changes.isEmpty)
            }
        }
        .padding(20).frame(width: 560, height: 650)
        .studioDetailCanvas(studio)
        .interactiveDismissDisabled(busy)
        .task { if guided { await readSettings() } }
        .sheet(isPresented: $showConfigurations) { RadioConfigurationsView(port: port) }
    }

    private func readSettings() async {
        await read()
        if guided, let guidedMode { model.prepare(for: guidedMode) }
    }
}
