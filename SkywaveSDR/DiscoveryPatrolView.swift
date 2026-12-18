import SwiftUI

struct DiscoveryPatrolEditor: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var hunt: SignalHunt
    @State var bands: [PatrolBand]
    @State private var testDuration: Bool?
    @State private var shortwave: Bool
    @Environment(\.dismiss) private var dismiss

    init(hunt: SignalHunt, bands: [PatrolBand]) {
        self.hunt = hunt
        _bands = State(initialValue: bands)
        _shortwave = State(initialValue: hunt.options.usesShortwavePatrol)
    }

    private var planIssue: String? {
        if hunt.overnight.running { return "Finish the current monitoring session before changing the plan." }
        if bands.isEmpty { return "Choose a preset or add at least one range." }
        for (index, band) in bands.enumerated() {
            let row = "Row \(index + 1) · "
            if band.range == nil { return row + "Enter increasing From and To frequencies in MHz." }
            if !band.validTime { return row + "Enter different start and end times using local 24-hour time." }
            if !(1...1440).contains(band.minutes) { return row + "Use 1 to 1,440 minutes per visit." }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Band patrol", symbol: "repeat", subtitle: hunt.discoverySource.label)
                } else {
                    Label("Band patrol", systemImage: "repeat").font(.title2.bold())
                }
                Spacer()
                SkywaveHelpButton(.patrol, status: planIssue ?? (shortwave
                    ? "This plan switches to Shortwave AM with hunting when started. Turn off the switch for a custom plan in the current mode."
                    : "This plan keeps the current mode while retuning the dial. The receiver checks each range when you start."))
            }
            if !studio { Text(hunt.discoverySource.label).foregroundStyle(.secondary) }
            Toggle("Switch to Shortwave AM and enable hunting when patrol starts", isOn: $shortwave)
                .help("Turn off to keep the current receiver mode for a custom plan.")
            Text("Each range must fit one capture. Leave Dial blank for automatic centering. Windows use local 24-hour time and can cross midnight.").fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("From MHz").frame(width: 88)
                Text("To MHz").frame(width: 88)
                Text("Dial MHz").frame(width: 88)
                Text("Minutes").frame(width: 88)
                Text("Local window").frame(width: 210)
            }.font(.caption).foregroundStyle(.secondary)
            ScrollView {
                ForEach($bands) { $band in
                    HStack {
                        TextField("Low", text: $band.low).frame(width: 88)
                        TextField("High", text: $band.high).frame(width: 88)
                        TextField("Auto", text: Binding(get: { band.listen ?? "" }, set: { band.listen = $0 })).frame(width: 88)
                        HStack {
                            TextField("Min", value: $band.minutes, format: .number.grouping(.never)).frame(width: 50)
                            Stepper("Minutes", value: $band.minutes, in: 1...1440).labelsHidden()
                        }.frame(width: 88)
                        Toggle("Set", isOn: $band.scheduled)
                        HStack {
                            TextField("HH:mm", text: $band.from).frame(width: 62)
                            Text("–")
                            TextField("HH:mm", text: $band.until).frame(width: 62)
                        }.disabled(!band.scheduled)
                        Spacer()
                        Button("Remove", systemImage: "minus.circle") {
                            let removed = band.id
                            bands.removeAll { $0.id == removed }
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }.padding(.vertical, 3)
                }
            }.frame(height: 205)
                .background(studio ? StudioDeskColors.surface : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Add range") { bands.append(PatrolBand(low: "", high: "")) }.disabled(bands.count >= 24)
                Button("Five shortwave bands") { bands = PatrolBand.shortwave; testDuration = false; shortwave = true }
                Button("Two-minute test") {
                    testDuration = true
                    bands = PatrolBand.test
                    shortwave = true
                }
            }
            Text("Discovery pauses outside scheduled windows. A normal finish restores the original mode, dial and Explorer range. Manual tuning or a receiver handoff ends patrol and leaves the new settings in place.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(testDuration == true ? "Use 2-minute test" : "Use plan") {
                    if let testDuration {
                        hunt.overnight.until = !testDuration
                        if testDuration { hunt.overnight.minutes = 2 }
                    }
                    hunt.options.patrolBands = bands
                    hunt.options.patrolShortwave = shortwave
                    hunt.overnight.patrolEnabled = true
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(planIssue != nil)
            }
        }.frame(width: 684).padding(20).studioDetailCanvas(studio)
    }
}

struct PatrolReportView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let run: OvernightSession
    let notebook: DiscoveryNotebook
    let training: TrainingStore
    let select: (OvernightSignal) -> Void
    var body: some View {
        if run.completion != nil, run.patrol != nil || !run.signals.isEmpty {
            ReceptionReviewButton(run: run, notebook: notebook, training: training)
        }
        if let bands = run.patrol {
            DisclosureGroup("Band patrol · \(bands.count) ranges · \(OvernightSession.duration(run.waitingSeconds ?? 0)) outside schedule") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(bands) { band in Text(band.label).font(.caption.monospacedDigit()) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if let highlights = run.highlights, !highlights.isEmpty {
            if studio { StudioSectionHeader(title: "Morning highlights", symbol: "sunrise") }
            else { Text("Morning highlights").font(.headline) }
            ForEach(highlights) { item in
                Button(item.label) { if let signal = run.signals[item.frequency] { select(signal) } }.buttonStyle(.link)
            }
            Text("Compared with available history on this receiver and setup. Only frequencies with at least five seconds of activity qualify.")
                .foregroundStyle(.secondary).font(.caption)
        }
    }
}
