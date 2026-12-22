import SwiftUI

private struct NetTuning: Codable {
    let frequency: UInt32
    let mode: ReceiverMode
}

struct NetScheduleDetail: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var session: RadioSession
    let event: NetOccurrence
    let now: Date
    @AppStorage private var localTuning: Data?
    @State private var editing = false

    init(session: RadioSession, event: NetOccurrence, now: Date) {
        self.session = session
        self.event = event
        self.now = now
        _localTuning = AppStorage("NetSchedule.Tuning." + event.id.series)
    }

    private var tuning: NetTuning? {
        if let localTuning, let saved = try? JSONDecoder().decode(NetTuning.self, from: localTuning) {
            return saved
        }
        guard let hz = event.destination.frequency, let mode = event.destination.mode else { return nil }
        return NetTuning(frequency: hz, mode: mode)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Label(event.destination.kind.rawValue, systemImage: event.destination.kind.symbol)
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Text(event.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(event.start.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
                    if !event.allDay {
                        Text((event.start..<event.end).formatted(date: .omitted, time: .shortened))
                            .monospacedDigit()
                    }
                    if !Calendar.current.isDate(event.start, inSameDayAs: event.end) {
                        let last = event.allDay ? event.end.addingTimeInterval(-1) : event.end
                        if !Calendar.current.isDate(event.start, inSameDayAs: last) {
                            Text("Through \(last.formatted(date: .abbreviated, time: .omitted))")
                        }
                    }
                    if event.isLive(at: now) {
                        Label("In progress", systemImage: "circle.fill").foregroundStyle(.green)
                    } else if event.start > now {
                        Text("Starts \(Text(event.start, style: .relative)) from now").foregroundStyle(.secondary)
                    } else { Text("Ended").foregroundStyle(.secondary) }
                }
                Divider()
                if !event.location.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Calendar location", systemImage: "mappin.and.ellipse").foregroundStyle(.secondary)
                        Text(verbatim: event.location).textSelection(.enabled)
                    }
                }
                if let tuning {
                    controls(tuning)
                } else if event.destination.kind == .digital {
                    Text("Digital destination. Confirm the network and mode before connecting.")
                        .foregroundStyle(.secondary)
                    if event.destination.isDStar {
                        Button("Open D-STAR Listening") { openWindow(id: "dstar-listening") }
                    }
                    Button("Open Digital Voice Hotspot") { openWindow(id: "digital-voice-hotspot") }
                } else {
                    Text("No single receive frequency identified.").foregroundStyle(.secondary)
                }
                HStack {
                    Button(tuning == nil ? "Set Tuning…" : "Edit Tuning…") { editing = true }
                    if localTuning != nil {
                        Button("Reset") { localTuning = nil }.help("Use the calendar location again")
                    }
                }
                Text("Local tuning applies to this series on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(15)
        }
        .sheet(isPresented: $editing) {
            NetTuningEditor(event: event, current: tuning) { value in
                localTuning = try? JSONEncoder().encode(value)
            }
        }
    }

    private func issue(_ station: PinnedStation) -> String? {
        guard let receiver = session.listeningReceiver else { return "Choose a receiver on Receiver Desk to tune." }
        if session.listeningBusy || session.phoneOwns(receiver) { return "The Desk receiver is busy." }
        return session.receptionIssue(station.frequency, mode: station.mode)
    }

    private func controls(_ tuning: NetTuning) -> some View {
        let station = PinnedStation(frequency: tuning.frequency, mode: tuning.mode, name: event.title)
        let reason = issue(station)
        let source = localTuning != nil ? "Saved on Mac" : (event.destination.inferred ? "Suggested mode" : "From calendar")
        return VStack(alignment: .leading, spacing: 9) {
            Text(station.frequencyLabel).font(.title.monospacedDigit().weight(.semibold)).textSelection(.enabled)
            Text("\(station.mode.rawValue) · \(source)").foregroundStyle(.secondary)
            if !event.destination.details.isEmpty {
                Text(event.destination.details.joined(separator: "  ·  ")).font(.callout)
            }
            HStack(spacing: 14) {
                Button("Tune", systemImage: "radio") {
                    guard issue(station) == nil else { return }
                    session.listen(station.frequency, mode: station.mode)
                    openWindow(id: "receiver")
                }
                .buttonStyle(.borderedProminent).disabled(reason != nil)
                StationPinButton(session: session, station: station, showLabel: true)
            }
            if let reason { Text(reason).font(.callout).foregroundStyle(.secondary) }
            if let error = session.pinError { Text(error).font(.callout).foregroundStyle(.orange) }
        }
    }
}

private struct NetTuningEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mhz: String
    @State private var mode: ReceiverMode
    let save: (NetTuning) -> Void

    init(event: NetOccurrence, current: NetTuning?, save: @escaping (NetTuning) -> Void) {
        let hz = current?.frequency ?? event.destination.frequency
        _mhz = State(initialValue: hz.map { PinnedStation(frequency: $0, mode: .amateurFM, name: "").frequencyMHz } ?? "")
        _mode = State(initialValue: current?.mode ?? .amateurFM)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Receive tuning").font(.headline)
            Text("Save a receive frequency and mode for this series on this Mac. Apple Calendar stays unchanged.")
            TextField("Frequency in MHz", text: $mhz).textFieldStyle(.roundedBorder)
            Picker("Mode", selection: $mode) {
                ForEach([ReceiverMode.amateurFM, .amateurLSB, .amateurUSB, .amateurAM]) {
                    Text($0.rawValue).tag($0)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save on Mac") {
                    guard let hz = NetDestination.hertz(mhz) else { return }
                    save(NetTuning(frequency: hz, mode: mode))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(NetDestination.hertz(mhz) == nil)
            }
        }
        .padding(22).frame(width: 370)
    }
}
