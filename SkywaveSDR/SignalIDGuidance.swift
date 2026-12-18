import SwiftUI

struct SignalRecommendation: Equatable {
    let frequency: UInt32
    let mode: ReceiverMode
    let width: Int

    init?(frequency: UInt32, mode: ReceiverMode, widths: [Double] = [], measured: Double? = nil) {
        guard mode.dialIssue(at: frequency) == nil, let range = mode.deskFilterRange,
              let normal = mode.defaultDeskBandwidth(at: frequency),
              WaterfallViewport(frequency: frequency, offset: mode.tunerOffset, rate: mode.radioRate,
                                mode: mode, bins: 8192, zoom: 1) != nil else { return nil }
        self.frequency = frequency
        self.mode = mode
        // The occupied width of one digital tone is not the receiver's SSB passband.
        let reference = measured ?? Double(normal)
        let valid = widths.filter { $0 >= Double(range.lowerBound) && $0 <= Double(range.upperBound) }
        let closest = valid.min { abs($0 - reference) < abs($1 - reference) }
        let increment = mode.sideband == nil ? 500 : 100
        if let closest, mode.sideband == nil {
            width = min(range.upperBound, max(range.lowerBound, Int((closest / Double(increment)).rounded()) * increment))
        } else { width = normal }
    }

    @MainActor func issue(_ session: RadioSession) -> String? {
        SignalDial(frequency: frequency, mode: mode).issue(session)
    }

    @MainActor func apply(_ session: RadioSession) {
        guard issue(session) == nil else { return }
        session.setDeskBandwidth(width, for: mode)
        session.listen(frequency, mode: mode)
    }
}

struct SignalApplyView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    let suggestion: SignalRecommendation
    let busy: Bool
    var body: some View {
        let issue = suggestion.issue(session)
        VStack(alignment: .leading, spacing: 4) {
            if studio {
                Label("Recommended settings", systemImage: "dial.medium")
                    .font(.callout.bold()).foregroundStyle(StudioDeskColors.highlight)
            }
            HStack {
                Text(suggestion.mode.rawValue).fontWeight(.medium)
                Text(SignalReference.hz(Double(suggestion.frequency)))
                Text(SignalReference.hz(Double(suggestion.width)) + " filter").foregroundStyle(.secondary)
            }
            HStack {
                Button("Apply Recommended Settings") { suggestion.apply(session) }
                    .disabled(busy || issue != nil)
                    .help("Tune Receiver Desk and remember this filter width for \(suggestion.mode.rawValue).")
            }
            Text(issue ?? "Apply tunes the receiver and saves the filter width for this mode.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
        .padding(10).background(.tint.opacity(studio ? 0.11 : 0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

extension ShortwaveSchedule {
    func matches(hz: Double, time: Date, query: String = "") -> [ShortwaveBroadcast] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return broadcasts.filter { row in
            abs(Double(row.frequency) - hz) <= 1_000 && row.isOnAir(at: time)
              && (term.isEmpty || ([row.broadcaster, row.site] + row.languages).contains { $0.localizedStandardContains(term) })
        }.sorted {
            let a = abs(Double($0.frequency) - hz), b = abs(Double($1.frequency) - hz)
            return a == b ? $0.broadcaster < $1.broadcaster : a < b
        }
    }
}

struct SignalStationView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    let schedule: ShortwaveSchedule?
    let frequency: Double
    let time: Date
    let busy: Bool
    var updated: (ShortwaveSchedule) -> Void
    @State private var refreshing = false
    @State private var error = ""
    @State private var query = ""
    @State private var showAll = false
    @Environment(\.openWindow) private var openWindow

    private func scheduleHelp(hasStations: Bool) -> String? {
        if refreshing { return "Skywave is fetching the current schedule. Your observation time stays the same." }
        if !error.isEmpty { return error }
        guard let schedule else { return "No local schedule is available. Choose Update HFCC while online to download the current season." }
        if !hasStations && !query.isEmpty { return "Clear the station filter to see every scheduled broadcast near this frequency at the observed time." }
        if schedule.season != ShortwaveSchedule.season(at: time) { return "The saved schedule covers a different season. An update only fetches the current season." }
        if !hasStations { return "The schedule has no match at this time within 1 kHz. Check the frequency and UTC time, especially for recordings." }
        return nil
    }

    var body: some View {
        let stations = schedule?.matches(hz: frequency, time: time, query: query) ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if studio {
                    StudioSectionHeader(title: "Scheduled broadcasts", symbol: "radio")
                        .foregroundStyle(StudioDeskColors.highlight)
                } else {
                    Label("Scheduled broadcasts", systemImage: "radio").font(.headline)
                }
                Spacer()
                Button("Guide") { openWindow(id: "shortwave-guide") }
                Button(refreshing ? "Updating…" : "Update HFCC") {
                    refreshing = true
                    Task {
                        defer { refreshing = false }
                        do { updated(try await ShortwaveSchedule.refresh()); error = "" }
                        catch { self.error = error.localizedDescription }
                    }
                }.disabled(refreshing)
                SkywaveHelpButton(.idSchedule, status: scheduleHelp(hasStations: !stations.isEmpty), compact: true)
            }
            Text("\(SignalDiscovery.utc(time)) · ±1 kHz · \(schedule?.season ?? "No schedule")")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if let schedule {
                if schedule.season != ShortwaveSchedule.season(at: time) {
                    Text("The cached schedule is for a different season. Updates fetch the current season.").foregroundStyle(.orange)
                }
                if !query.isEmpty || stations.count > 1 {
                    TextField("Filter by language, broadcaster or transmitter site", text: $query)
                        .textFieldStyle(.roundedBorder)
                }
                if stations.isEmpty {
                    Text("No scheduled broadcasts match this frequency, time and filter.").foregroundStyle(.secondary)
                }
                ForEach(stations.prefix(showAll ? stations.count : 2)) { row in
                    Divider()
                    HStack {
                        Text(row.broadcaster.isEmpty ? "Unknown broadcaster" : row.broadcaster).bold()
                        Spacer()
                        Text(SignalReference.hz(Double(row.frequency))).monospacedDigit()
                    }
                    Text(([row.timeLabel, row.site] + row.languages).filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                    if let mode = row.mode, let suggestion = SignalRecommendation(frequency: row.frequency, mode: mode) {
                        SignalApplyView(session: session, suggestion: suggestion, busy: busy)
                    } else { Text("Digital or unsupported modulation").font(.caption) }
                }
                if stations.count > 2 {
                    Button(showAll ? "Show fewer" : "Show all \(stations.count) broadcasts") { showAll.toggle() }
                }
                if !stations.isEmpty { Text("Schedules suggest possible stations. Reception is unconfirmed.").font(.caption) }
            } else {
                Text("Update HFCC to check possible stations. The schedule is cached for offline use.")
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        }.font(.callout).padding(studio ? 0 : 12)
            .background(.quaternary.opacity(studio ? 0 : 0.35), in: RoundedRectangle(cornerRadius: 10))
            .studioToolPanel(studio, padding: 12)
    }
}
