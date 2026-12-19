import SwiftUI

struct DStarReceiveControlsView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var model: DStarListeningModel
    @ObservedObject var controls: DStarReceiveControls
    let portID: String
    @State private var band = KenwoodBand.a
    @State private var frequency = "144.000000"
    @State private var name = ""
    @State private var selection: UUID?
    private var snapshot: KenwoodSettings? { controls.portID == portID ? controls.snapshot : nil }
    private var settings: KenwoodBandSettings? { snapshot?.bands[band] }
    private var blocked: Bool { controls.busy || model.phase == .stopping || portID.isEmpty }
    private var canApply: Bool { !blocked && snapshot?.mode == .off && snapshot?.beaconControl == 0 }

    var body: some View {
        GroupBox("D-STAR receive controls") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Picker("Band", selection: Binding(get: { band }, set: {
                        band = $0
                        if let hz = settings?.frequency { frequency = KenwoodSetupDraft.mhz(hz) }
                    })) { ForEach(KenwoodBand.allCases) { Text($0.label).tag($0) } }
                        .frame(maxWidth: 220).disabled(blocked)
                    Spacer()
                    Button(controls.busy ? "Cancel Control" : "Read Radio") {
                        if controls.busy { controls.cancel() }
                        else { model.receiveControl(.read, portID: portID) }
                    }.disabled(portID.isEmpty || model.phase == .stopping)
                }
                if let snapshot, let settings {
                    Text("Last read: \(settings.frequency.map(KenwoodSetupDraft.mhz) ?? "Unknown") MHz · \(modeLabel(settings.modulation)) · \(sourceLabel(settings.memoryMode))")
                        .font(.callout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                    Text(snapshot.readAt.formatted(date: .abbreviated, time: .standard))
                        .font(.caption).foregroundStyle(.secondary)
                    if snapshot.audioOutput != 0 {
                        Text("USB output is not normal AF. Select Menu 102 → Off (AF) on the radio for speaker audio.").font(.caption).foregroundStyle(.orange)
                    }
                } else {
                    Text("Frequency, DV/DR and source are unknown until Read Radio succeeds.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    TextField("DV frequency in MHz", text: $frequency).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("DV frequency in MHz").disabled(blocked)
                    Text("MHz").foregroundStyle(.secondary)
                    Button("Tune DV") {
                        var draft = KenwoodSetupDraft(); draft.frequencyMHz = frequency
                        if let hz = try? draft.frequency() { model.receiveControl(.tuneDV(band, hz), portID: portID) }
                    }.disabled(!canApply || parsedFrequency == nil)
                }
                if let squelch = settings?.squelch {
                    Picker("Radio squelch", selection: Binding(get: { squelch }, set: { model.receiveControl(.squelch(band, $0), portID: portID) })) {
                        ForEach(0...5, id: \.self) { Text($0 == 0 ? "Open" : "\($0)").tag($0) }
                    }.frame(maxWidth: 260).disabled(!canApply)
                }
                Text(controls.status).font(.caption).foregroundStyle(controls.failed ? Color.orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
                Divider()
                if studio {
                    StudioMapListHeader(title: "Saved DV selections", count: controls.selections.count, symbol: "bookmark")
                }
                Picker("Saved DV listening", selection: $selection) {
                    Text("Choose a saved selection").tag(nil as UUID?)
                    ForEach(controls.selections) { Text("\($0.name) · \($0.band.label) · \(KenwoodSetupDraft.mhz($0.frequency)) MHz").tag(Optional($0.id)) }
                }.disabled(blocked)
                HStack {
                    TextField("Selection name", text: $name).textFieldStyle(.roundedBorder).disabled(blocked)
                    Button("Save Last-Read DV") { controls.save(name: name, band: band) }
                        .disabled(blocked || settings?.modulation != 1 || settings?.memoryMode != 0 || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Remove") { if let selection { controls.remove(selection); self.selection = nil } }
                        .disabled(blocked || selection == nil)
                }
                Text("Read-back is historical. Tune DV uses VFO without editing saved radio channels. Select DR and its repeater on the handheld: firmware 1.10 rejected USB DR mode/source switching in the live check. Explicit changes stay on the radio after Stop. Saved selections live on this Mac and load the draft only.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(8)
        }
        .onChange(of: controls.snapshot?.readAt) { _, _ in
            if let hz = settings?.frequency { frequency = KenwoodSetupDraft.mhz(hz) }
        }
        .onChange(of: selection) { _, id in
            guard let saved = controls.selections.first(where: { $0.id == id }) else { return }
            band = saved.band; frequency = KenwoodSetupDraft.mhz(saved.frequency)
        }
    }

    private var parsedFrequency: UInt32? {
        var draft = KenwoodSetupDraft(); draft.frequencyMHz = frequency
        guard let hz = try? draft.frequency(), (try? DStarMode.validateFrequency(hz, model: snapshot?.model)) != nil else { return nil }
        return hz
    }
    private func modeLabel(_ raw: Int?) -> String {
        raw.flatMap { DStarMode(rawValue: $0)?.label ?? KenwoodReceiveMode(rawValue: $0)?.label } ?? "Unknown mode"
    }
    private func sourceLabel(_ raw: Int?) -> String {
        switch raw { case 0: "VFO"; case 1: "Memory \(settings?.memoryChannel.map(String.init) ?? "?")"; case 2: "Call"; case 3: "DV/DR source · select repeater on radio"; default: "Unknown source" }
    }
}
