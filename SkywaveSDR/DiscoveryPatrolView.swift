import SwiftUI

struct DiscoveryPatrolEditor: View {
    @ObservedObject var hunt: SignalHunt
    @State var bands: [PatrolBand]
    @State private var testDuration: Bool?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Band patrol", systemImage: "repeat").font(.title2.bold())
            Text(hunt.discoverySource.label).foregroundStyle(.secondary)
            Text("Cycle through ranges in the current mode. Shortwave AM enables hunting. Each range must fit one capture. Leave Dial blank for automatic centering. Windows use local 24-hour time and can cross midnight.").fixedSize(horizontal: false, vertical: true)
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
            HStack {
                Button("Add range") { bands.append(PatrolBand(low: "", high: "")) }.disabled(bands.count >= 24)
                Button("Five shortwave bands") { bands = PatrolBand.shortwave; testDuration = false }
                Button("Two-minute test") {
                    testDuration = true
                    bands = [PatrolBand(low: "9.3", high: "9.49", minutes: 1),
                             PatrolBand(low: "5.90", high: "6.20", minutes: 1)]
                }
            }
            Text("Discovery pauses outside scheduled windows. Manual tuning or a receiver handoff ends the patrol. A normal finish restores the original dial and Explorer range.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(testDuration == true ? "Use 2-minute test" : "Use plan") {
                    if let testDuration {
                        hunt.overnight.until = !testDuration
                        if testDuration { hunt.overnight.minutes = 2 }
                    }
                    hunt.options.patrolBands = bands
                    hunt.overnight.patrolEnabled = true
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(hunt.overnight.running || bands.isEmpty || bands.contains { $0.range == nil || !$0.validTime || !(1...1440).contains($0.minutes) })
            }
        }.frame(width: 684).padding(20)
    }
}

struct PatrolReportView: View {
    let run: OvernightSession
    let select: (OvernightSignal) -> Void
    var body: some View {
        if let bands = run.patrol {
            DisclosureGroup("Band patrol · \(bands.count) ranges · \(OvernightSession.duration(run.waitingSeconds ?? 0)) outside schedule") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(bands) { band in Text(band.label).font(.caption.monospacedDigit()) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if let count = run.trainingCount { Text("\(count) local training samples saved").font(.caption) }
        if let highlights = run.highlights, !highlights.isEmpty {
            Text("Morning highlights").font(.headline)
            ForEach(highlights) { item in
                Button(item.label) { if let signal = run.signals[item.frequency] { select(signal) } }.buttonStyle(.link)
            }
            Text("Compared with available history on this receiver and setup. Only frequencies with at least five seconds of activity qualify.")
                .foregroundStyle(.secondary).font(.caption)
        }
    }
}
