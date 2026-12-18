import SwiftUI

struct ReceptionReviewButton: View {
    let run: OvernightSession
    let notebook: DiscoveryNotebook
    let training: TrainingStore
    var frequency: UInt32?
    @State private var showing = false

    var body: some View {
        Button("Reception history & station matches…", systemImage: "chart.bar.xaxis") { showing = true }
            .sheet(isPresented: $showing) {
                ReceptionReviewView(run: run, notebook: notebook, training: training, selection: frequency)
            }
    }
}

struct ReceptionReviewView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let run: OvernightSession
    let notebook: DiscoveryNotebook
    let training: TrainingStore
    @State var selection: UInt32?
    var loadSchedule: @Sendable () async -> ShortwaveSchedule? = { await ShortwaveSchedule.cached() }
    @State private var data: ReceptionReview?
    @State private var band: UUID?
    @State private var search = ""
    @State private var matchedOnly = false
    @State private var reload = 0
    @State private var loading = true
    @State private var issue = ""
    @Environment(\.dismiss) private var dismiss

    private func load() async {
        loading = true
        await notebook.load()
        var warnings = [notebook.issue]
        var samples = [TrainingSample]()
        do {
            let inventory = try await training.list()
            samples = inventory.samples.filter { $0.runID == run.id }
            if inventory.unreadable > 0 { warnings.append("Some local samples could not be read.") }
        } catch { warnings.append(error.localizedDescription) }
        let guide = await loadSchedule()
        guard !Task.isCancelled else { return }
        let result = await Task.detached(priority: .userInitiated) { [run, windows = notebook.windows, samples] in
            ReceptionReview(run: run, windows: windows, training: samples, guide: guide)
        }.value
        guard !Task.isCancelled else { return }
        data = result
        issue = warnings.filter { !$0.isEmpty }.joined(separator: " · ")
        loading = false
    }

    private var helpStatus: String? {
        guard let data else { return nil }
        if data.season == nil {
            return "There is no local schedule. Update HFCC in Shortwave when online, then choose Recheck HFCC here. Turn off Matches only to browse all detections."
        }
        if matchedOnly && data.candidates.isEmpty {
            return "The local schedule has no matches for the saved frequencies and times. Turn off Matches only to see all detections."
        }
        if matchedOnly || band != nil || !search.isEmpty {
            return "Filters are active. Clear the search, turn off Matches only and choose All bands if available to restore the full list."
        }
        if data.visits.isEmpty {
            return "Detailed visit records are unavailable. Skywave can still check saved detection and sample times against the local schedule."
        }
        return "Choose a frequency to see how often it appeared during visits to its range. The bars show detections, regardless of station identity."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Reception history", symbol: "clock.arrow.circlepath",
                                      subtitle: run.receiver + " · " + run.mode.rawValue)
                } else {
                    Text("Reception history").font(.title2.bold())
                }
                Spacer()
                SkywaveHelpButton(.reception, status: helpStatus)
                Button("Recheck HFCC", systemImage: "arrow.clockwise") { reload += 1 }
                    .disabled(loading).help("Reload the local schedule and check it against saved detections.")
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text((studio ? "" : run.receiver + " · " + run.mode.rawValue + " · ") + run.start.formatted() + " – " + run.through.formatted())
                .font(.callout).foregroundStyle(.secondary)
            if let data {
                if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
                if let season = data.season {
                    let count = run.signals.values.filter { $0.confidence == "High" && data.candidates[$0.frequency] != nil }.count
                    Text("Local HFCC \(season) · \(data.candidates.count) matching frequencies · \(count) with high activity confidence")
                    Text("Exact frequency and observed airtime only. Candidates are unconfirmed. The original report stays unchanged.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No cached schedule. Update HFCC in Shortwave, then recheck here.").foregroundStyle(.orange)
                }
                if let bands = run.patrol {
                    BandActivityChart(bands: bands, samples: data.samples)
                }
                Divider()
                review(data)
            } else {
                ProgressView("Checking saved reception…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.padding(18).frame(width: 784, height: 570).studioDetailCanvas(studio)
        .task(id: reload) { await load() }
    }

    private func review(_ data: ReceptionReview) -> some View {
        let range = run.patrol?.first { $0.id == band }?.range
        let rows = run.ranked.filter { row in
            let matches = data.candidates[row.frequency] ?? []
            if matchedOnly && matches.isEmpty { return false }
            if let range, !range.hz.contains(Double(row.frequency)) { return false }
            return search.isEmpty || String(row.frequency).contains(search) ||
                (search.contains(".") && String(format: "%.6f", Double(row.frequency) / 1e6).hasPrefix(search)) ||
                SignalReference.hz(Double(row.frequency)).contains(search) ||
                matches.contains { $0.name.localizedStandardContains(search) || $0.detail.localizedStandardContains(search) }
        }
        let selected = rows.first { $0.frequency == selection } ?? rows.first
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let bands = run.patrol {
                    Picker("Band", selection: $band) {
                        Text("All bands").tag(nil as UUID?)
                        ForEach(bands) { Text($0.range.label).tag(Optional($0.id)) }
                    }.labelsHidden().frame(width: 225)
                }
                TextField("MHz, kHz, broadcaster or site", text: $search).textFieldStyle(.roundedBorder)
                Toggle("Matches only", isOn: $matchedOnly)
            }
            HStack(spacing: 12) {
                List(selection: Binding(get: { selected?.frequency }, set: { selection = $0 })) {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(SignalReference.hz(Double(row.frequency))).fontWeight(.medium)
                                Spacer()
                                Text(OvernightSession.duration(row.duration)).font(.caption)
                            }
                            let names = data.candidates[row.frequency] ?? []
                            let label = names.first?.name ?? row.station ?? row.context ?? row.suggestion ?? "Unknown"
                            Text(names.count > 1 ? "\(names.count) schedule candidates" : label)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.monospacedDigit().tag(row.frequency)
                    }
                }.scrollContentBackground(studio ? .hidden : .automatic)
                    .frame(width: 246).studioToolPanel(studio, padding: 4)
                if let selected {
                    ReceptionDetail(row: selected, data: data, training: training)
                        .id(selected.frequency)
                } else {
                    Text("No frequencies in this selection.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(maxHeight: .infinity)
        }
    }
}

private struct ReceptionBar: View {
    let share: Double
    let color: Color
    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(.quaternary).overlay(alignment: .leading) {
                Capsule().fill(color).frame(width: geometry.size.width * share)
            }
        }.frame(height: 7).accessibilityHidden(true)
    }
}

private struct BandActivityChart: View {
    let bands: [PatrolCoverage]
    let samples: [UInt32: [SignalDiscovery]]
    var body: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(bands) { band in
                    let active = band.seconds > 0 ? min(1, band.busy / band.seconds) : 0
                    let count = samples.values.reduce(0) { total, entries in
                        total + entries.filter { $0.dial == band.dial && band.range.hz.contains($0.frequency) }.count
                    }
                    HStack {
                        Text(band.range.label).frame(width: 192, alignment: .leading)
                        ReceptionBar(share: active, color: .mint)
                        Text(band.seconds > 0 ? String(format: "%.1f%% active", active * 100) : "No coverage")
                            .frame(width: 94, alignment: .trailing)
                        Text("\(band.visits) visits").frame(width: 73, alignment: .trailing)
                        Text("\(count) samples").frame(width: 84, alignment: .trailing)
                    }.frame(height: 17)
                }
            }.padding(.trailing, 8)
        }.frame(height: CGFloat(min(5, bands.count)) * 21).font(.caption.monospacedDigit())
    }
}

private struct ReceptionDetail: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let row: OvernightSignal
    let data: ReceptionReview
    let training: TrainingStore
    @State private var selected: UUID?
    @State private var waterfall = [[Float]]()
    @State private var issue = ""

    var body: some View {
        let visits = data.visits.filter { $0.includes(row.frequency) }
        let detected = visits.filter { ($0.visible[row.frequency] ?? 0) > 0 }.count
        let samples = data.samples[row.frequency] ?? []
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(SignalReference.hz(Double(row.frequency)) + String(format: " · %+.1f dB peak", row.peak) +
                     " · " + row.confidence + " activity confidence").font(.headline)
                    .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                if let matches = data.candidates[row.frequency] {
                    ForEach(matches.indices, id: \.self) { i in
                        let station = matches[i]
                        Text(station.name).fontWeight(.medium)
                        Text(station.detail).foregroundStyle(.secondary)
                        Text("Matched at " + SignalDiscovery.utc(station.first)).font(.caption)
                    }
                } else if data.season != nil, ReceiverMode.shortwaveRange.contains(row.frequency) {
                    Text(data.timed.contains(row.frequency) ? "No matching listing at the saved times." : "No retained detection times to recheck.")
                        .foregroundStyle(.secondary)
                }
                if data.legacyTimes {
                    Text("Older history uses the first detection in each retained interval and any saved sample times.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let record = samples.first(where: { $0.id == selected }) ?? samples.first {
                    capture(record, samples: samples)
                }
                if visits.isEmpty {
                    Text("Detailed reception history is unavailable.").foregroundStyle(.secondary)
                } else {
                    Text("Detected in \(detected) of \(visits.count) visits").bold()
                    Text("Local start · Share of sampled observations with a detection").font(.caption).foregroundStyle(.secondary)
                    LazyVStack(spacing: 4) {
                        ForEach(visits) { visit in
                            let ratio = min(1, Double(visit.visible[row.frequency] ?? 0) / Double(visit.samples))
                            HStack {
                                Text(visit.id, style: .time).frame(width: 80, alignment: .leading)
                                ReceptionBar(share: ratio, color: .cyan)
                                Text(String(format: "%.1f%%", ratio * 100)).frame(width: 54, alignment: .trailing)
                            }
                        }
                    }.font(.caption.monospacedDigit())
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 10)
        }
    }

    private func capture(_ record: SignalDiscovery, samples: [SignalDiscovery]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Training sample", selection: Binding(get: { record.id }, set: { selected = $0 })) {
                ForEach(samples) { item in
                    Text(item.date.formatted(date: .omitted, time: .standard) + " · " +
                         SignalReference.hz(item.frequency)).tag(item.id)
                }
            }
            if !waterfall.isEmpty {
                WaterfallView(rows: waterfall, historyDepth: waterfall.count).id(record.id).frame(height: 84)
                HStack {
                    Text(SignalReference.hz(record.frequency + record.measurements.lower))
                    Spacer()
                    Text(SignalReference.hz(record.frequency + record.measurements.upper))
                }.font(.caption.monospacedDigit())
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
        }.studioToolPanel(studio, padding: 8)
        .task(id: record.id) {
            waterfall = []
            issue = ""
            do {
                let rows = try await training.media(record.id).rows
                if !Task.isCancelled { waterfall = rows }
            } catch { if !Task.isCancelled { issue = "This training sample is unavailable." } }
        }
    }
}
