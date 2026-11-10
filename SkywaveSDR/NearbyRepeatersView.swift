import SwiftUI

struct NearbyRepeatersView: View {
    @ObservedObject var session: RadioSession
    @ObservedObject var directory: AmateurRepeaterDirectory
    @StateObject private var location = NearbyLocation()
    @State private var place = ""
    @State private var radius = 25.0
    @State private var fmOnly = false
    @State private var results: [NearbyRepeater] = []
    @State private var selection: Int?
    @State private var searchError: String?

    private var selected: AmateurRepeater? { results.first { $0.id == selection }?.repeater }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Nearby Amateur Repeaters", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
            Text("Find amateur radio repeaters near your location or a city you plan to visit.")
                .foregroundStyle(.secondary)
            downloadControls
            HStack {
                Button("Use My Location", action: location.useCurrent).disabled(location.busy)
                TextField("City, state or ZIP", text: $place).onSubmit { location.locate(place) }
                Button("Find Place") { location.locate(place) }.disabled(location.busy || place.isEmpty)
            }
            .disabled(directory.snapshot == nil)
            HStack {
                Text(location.fix?.label ?? location.status).font(.headline)
                if location.busy || (location.fix != nil && location.status != "Location ready") {
                    Text(location.status).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Radius", selection: $radius) {
                    ForEach([10.0, 25, 50, 100], id: \.self) { Text("\(Int($0)) miles").tag($0) }
                }
                .fixedSize()
                Toggle("Analog FM only", isOn: $fmOnly)
            }
            if let searchError {
                Text(searchError).font(.callout).foregroundStyle(.orange)
            } else if location.fix != nil && directory.snapshot != nil {
                Text(results.isEmpty ? "No repeaters in this radius. Try a wider radius or change the FM filter."
                     : "\(results.count) repeater listings · Nearest first")
                    .font(.callout)
            }
            Table(results, selection: $selection) {
                TableColumn("Callsign") { Text($0.repeater.callsign) }.width(95)
                TableColumn("Output MHz") { Text($0.repeater.station.frequencyMHz).monospacedDigit() }.width(105)
                TableColumn("Mode") { Text($0.repeater.modeLabel) }.width(min: 80, ideal: 110)
                TableColumn("Miles") { Text($0.miles, format: .number.precision(.fractionLength(1))) }.width(55)
                TableColumn("Nearest City") { Text($0.repeater.city) }
            }
            .frame(minHeight: 280)
            if let selected { repeaterControls(selected) }
            Text("Includes listed operational repeaters up to 2 GHz. Distances use approximate site locations. Searches run locally after download.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(minWidth: 860, minHeight: 560)
        .task { await directory.load(); search() }
        .onChange(of: location.fix) { _, _ in search() }
        .onChange(of: radius) { _, _ in search() }
        .onChange(of: fmOnly) { _, _ in search() }
        .onChange(of: directory.snapshot?.downloadedAt) { _, _ in search() }
    }

    private var downloadControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label {
                    if let snapshot = directory.snapshot {
                        Text("\(snapshot.count.formatted()) listings · Downloaded \(snapshot.downloadedAt.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text("Repeater list ready to download")
                    }
                } icon: { Image(systemName: "externaldrive") }
                Spacer()
                Link("Source · HearHam", destination: AmateurRepeaterSnapshot.source)
                Button(directory.snapshot == nil ? "Download Repeater List" : "Refresh Repeater List",
                       systemImage: directory.snapshot == nil ? "arrow.down.circle" : "arrow.clockwise",
                       action: directory.refresh)
                    .buttonStyle(.borderedProminent)
                    .disabled(directory.busy)
            }
            if directory.busy {
                ProgressView("Preparing repeater list…").controlSize(.small)
            } else if let error = directory.error {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private func repeaterControls(_ repeater: AmateurRepeater) -> some View {
        HStack {
            if repeater.offset != 0 {
                Text("Input offset \((Double(repeater.offset) / 1_000).formatted(.number.sign(strategy: .always()).precision(.fractionLength(0...3)))) kHz")
            }
            if !repeater.encode.isEmpty { Text("Access tone \(repeater.encode)") }
            Spacer()
            if repeater.supportsFM {
                StationPinButton(session: session, station: repeater.station)
                Button("Listen to FM", systemImage: "waveform") {
                    session.listen(repeater.frequency, mode: .amateurFM)
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.listeningBusy || session.listeningReceiver == nil ||
                          session.receptionIssue(repeater.frequency, mode: .amateurFM) != nil)
            } else {
                Text("Listed mode · \(repeater.modeLabel)").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }

    private func search() {
        searchError = nil
        do {
            if let fix = location.fix, let snapshot = directory.snapshot {
                results = try snapshot.nearby(fix, radius: radius, fmOnly: fmOnly)
            } else {
                results = []
            }
        } catch {
            results = []
            searchError = error.localizedDescription
        }
        if let selection, !results.contains(where: { $0.id == selection }) { self.selection = nil }
    }
}
