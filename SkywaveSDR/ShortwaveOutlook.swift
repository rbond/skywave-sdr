import SwiftUI

struct ShortwaveStart: Identifiable, Sendable {
    let station: ShortwaveBroadcast
    let start: Date
    var id: Int { station.id }

    static func nextHour(_ broadcasts: [ShortwaveBroadcast], at now: Date) -> [Self] {
        let day = ShortwaveSchedule.utc.startOfDay(for: now)
        let end = now.addingTimeInterval(3600)
        return broadcasts.compactMap { station -> Self? in
            var start = day.addingTimeInterval(Double(station.startMinute * 60))
            if start <= now { start.addTimeInterval(86400) }
            guard start <= end, station.isOnAir(at: start) else { return nil }
            return Self(station: station, start: start)
        }.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.station.frequency != b.station.frequency { return a.station.frequency < b.station.frequency }
            return a.id < b.id
        }
    }
}

extension ShortwavePick {
    static func evidence(_ rows: [LiveSignalRow], guide: UUID) -> [Int: LiveSignalRow] {
        var result = [Int: LiveSignalRow]()
        for row in rows where row.hint.scheduleID == guide {
            for station in row.hint.stations {
                if let old = result[station.id] {
                    if old.isLive && !row.isLive { continue }
                    if old.isLive == row.isLive && old.signal.margin >= row.signal.margin { continue }
                }
                result[station.id] = row
            }
        }
        return result
    }

    /// Near carriers stay separate from actual HFCC matches and never trigger
    /// a station alert, station log suggestion or an exact frequency grouping.
    static func nearby(_ picks: [Self], hz: Double) -> [Self] {
        picks.filter {
            let delta = abs(Double($0.station.frequency) - hz)
            return delta > 1_000 && delta <= 3_000
        }.sorted { abs(Double($0.station.frequency) - hz) < abs(Double($1.station.frequency) - hz) }
    }

    func reception(_ row: LiveSignalRow) -> String {
        guard row.isLive else { return "Recently lost · " + row.lastSeen }
        let points = Double(row.trail.quality) * 0.75 + min(15, Double(days) * 3) + min(10, max(0, score - Double(min(5, days))))
        if points >= 60 && row.signal.duration >= 10 { return "High" }
        if points >= 32 && row.signal.duration >= 3 { return "Medium" }
        return "Low"
    }
}

struct ShortwaveOutlook: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var hunt: SignalHunt
    @ObservedObject var session: RadioSession
    let upcoming: [ShortwaveStart]
    @State private var query = ""
    var body: some View {
        let rows = upcoming.filter { item in
            let s = item.station
            return query.isEmpty || ([s.broadcaster, s.site, s.country ?? "", String(s.frequency / 1000)] + s.languages)
                .contains { $0.localizedStandardContains(query) }
        }
        VStack(alignment: .leading, spacing: 8) {
            TextField("Upcoming station, country, site, language or kHz", text: $query).textFieldStyle(.roundedBorder)
            Text("HFCC starts in the next 60 minutes · Adding a broadcaster to Arrivals does not retune the receiver.")
                .font(.callout).foregroundStyle(.secondary)
            List(rows) { item in
                let s = item.station
                let dial = SignalDial(frequency: s.frequency, mode: s.mode ?? .shortwaveAM)
                let issue = hunt.recording != nil ? "Finish recording before tuning." : hunt.tuneIssue(dial, session)
                let selected = hunt.options.arrivalStations?.contains(s.broadcaster) == true
                HStack(spacing: 12) {
                    VStack(alignment: .leading) {
                        Text("\(s.frequency / 1000) kHz").bold()
                            .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                        Text(item.start, style: .relative).font(.caption)
                    }.frame(width: 100, alignment: .leading)
                    VStack(alignment: .leading) {
                        Text(s.broadcaster).bold()
                        Text([s.timeLabel, s.country ?? s.site, s.languages.joined(separator: ", ")].joined(separator: " · "))
                            .foregroundStyle(.secondary).font(.caption)
                    }.lineLimit(1)
                    Spacer()
                    Button(selected ? "On arrival list" : "Add to arrivals") {
                        var names = hunt.options.arrivalStations ?? []
                        names.insert(s.broadcaster)
                        hunt.options.arrivalStations = names
                    }.disabled(selected)
                    Button("Tune now") { hunt.tune(dial, session) }
                        .disabled(issue != nil)
                        .help(issue ?? "Tune immediately, even before the scheduled start")
                }.padding(.vertical, 3)
            }
            .scrollContentBackground(studio ? .hidden : .automatic)
            .studioToolPanel(studio, padding: 4)
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView("No upcoming matches", systemImage: "clock",
                        description: Text(!query.isEmpty ? "Clear the search to see all upcoming starts."
                            : hunt.index.broadcasts.isEmpty ? "Choose Update HFCC while online to download the schedule."
                            : "Check Best bets for broadcasts already on air."))
                }
            }
        }
    }
}

struct ShortwaveCarriers: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var hunt: SignalHunt
    @ObservedObject var session: RadioSession
    let picks: [ShortwavePick]
    @Binding var draft: SignalJournalDraft?
    enum Filter: String, CaseIterable { case all = "All", near = "Near matches", unknown = "Unmatched" }
    @State private var filter = Filter.all

    private struct Candidate: Identifiable {
        let row: LiveSignalRow
        let near: [ShortwavePick]
        var id: UUID { row.id }
    }

    var body: some View {
        let rows = hunt.liveHistory.rows.compactMap { row -> Candidate? in
            guard row.signal.shortwave, row.hint.scheduleID == hunt.index.scheduleID, row.hint.stations.isEmpty else { return nil }
            let near = ShortwavePick.nearby(picks, hz: row.signal.observedHz)
            guard filter == .all || (filter == .near) == !near.isEmpty else { return nil }
            return Candidate(row: row, near: near)
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Carriers", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Text("Outside the 1 kHz match window · \(rows.count) carriers").monospacedDigit()
            }
            Text(!hunt.shortwaveEnabled(.shortwaveAM) ? "Enable Shortwave Hunting Mode to compare against HFCC." :
                hunt.index.broadcasts.isEmpty ? "Update HFCC to compare against scheduled broadcasts." :
                "Near matches are 1–3 kHz from a listing. They may be interference or unrelated signals.")
                .font(.callout).foregroundStyle(.secondary)
            List(rows) { candidate in
                let row = candidate.row
                let signal = row.signal
                let hz = UInt32(signal.observedHz.rounded())
                let dial = SignalDial(frequency: hz, mode: .shortwaveAM)
                let issue = hunt.recording != nil ? "Finish recording before tuning." : hunt.tuneIssue(dial, session)
                HStack(spacing: 12) {
                    SignalTrailView(trail: row.trail).frame(width: 92, height: 49)
                    VStack(alignment: .leading) {
                        Text(SignalReference.hz(Double(hz))).bold()
                            .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                        Text(row.isLive ? String(format: "Live · %+.1f dB", signal.margin) : row.lastSeen)
                            .foregroundStyle(row.isLive ? Color.mint : .secondary)
                    }.frame(width: 130, alignment: .leading)
                    VStack(alignment: .leading) {
                        if let pick = candidate.near.first {
                            Text("Near " + pick.station.broadcaster).bold()
                            Text(pick.khz + String(format: " · %+.0f Hz", signal.observedHz - Double(pick.station.frequency)) +
                                 (candidate.near.count > 1 ? " · \(candidate.near.count - 1) more" : ""))
                        } else {
                            Text("No nearby listing").bold()
                            Text(row.hint.reference ?? signal.kind)
                        }
                    }.lineLimit(1)
                    Spacer()
                    Button("Bookmark") { draft = hunt.bookmark(row, session: session) }
                    Button("Tune") { hunt.tune(dial, session) }
                        .disabled(issue != nil)
                        .help(issue ?? "Tune the measured carrier frequency in Shortwave AM")
                }.padding(.vertical, 3)
            }
            .scrollContentBackground(studio ? .hidden : .automatic)
            .studioToolPanel(studio, padding: 4)
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView("No carriers in this category", systemImage: "waveform",
                        description: Text(filter == .all ? "Start Shortwave AM and enable detection. Check Best bets for matched carriers."
                            : "Select All to see both near and unmatched carriers."))
                }
            }
        }
    }
}
