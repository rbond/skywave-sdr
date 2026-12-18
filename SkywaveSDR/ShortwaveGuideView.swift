import SwiftUI

struct ShortwaveGuideView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @State private var schedule: ShortwaveSchedule?
    var loadSchedule: () async -> ShortwaveSchedule? = { await ShortwaveSchedule.cached() }
    @State private var refreshing = false
    @State private var error: String?
    @State private var language: String?
    @State private var zone: Int?
    @State private var search = ""
    @State private var scope = Scope.onAir

    private static let utcClockFormat = Date.ISO8601FormatStyle(timeZone: TimeZone(secondsFromGMT: 0)!)
        .time(includingFractionalSeconds: false)
        .timeSeparator(.colon)

    private enum Scope: String, CaseIterable {
        case onAir = "On Air Now"
        case tuned = "Tuned Frequency"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Shortwave Guide", symbol: "radio",
                                      subtitle: "International broadcasts by airtime, language and region")
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Shortwave Guide", systemImage: "radio").font(.title2.bold())
                        Text("Find international broadcasts by airtime, language, and target region.")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Link("HFCC", destination: ShortwaveSchedule.source)
                Button("Refresh Schedule", systemImage: "arrow.clockwise") {
                    Task { await refresh() }
                }
                .disabled(refreshing)
                .help("Download the current HFCC schedule for browsing on this Mac. Requires internet access.")
                SkywaveHelpButton(.shortwaveGuide, status: helpStatus)
            }
            HStack {
                Picker("Show", selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                TextField("Find broadcaster, site, or kHz", text: $search)
                    .textFieldStyle(.roundedBorder)
                Picker("Language", selection: $language) {
                    Text("All").tag(nil as String?)
                    ForEach(languages, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Picker("Target region", selection: $zone) {
                    Text("All zones").tag(nil as Int?)
                    ForEach(zones, id: \.self) { Text("CIRAF \($0)").tag(Optional($0)) }
                }
                Link("Zone map", destination: ShortwaveSchedule.zoneChart)
            }
            .font(.callout)
            .studioToolPanel(studio)
            TimelineView(.periodic(from: .now, by: 5)) { context in
                listings(at: context.date)
            }
            .studioDetailList(studio)
            .studioToolPanel(studio, padding: 0)
            HStack {
                if refreshing { ProgressView().controlSize(.small) }
                if let schedule {
                    Text("HFCC \(schedule.season) · Downloaded \(schedule.downloaded.formatted(date: .abbreviated, time: .shortened))")
                }
                Spacer()
                Text("Scheduled airtimes · Reception depends on your antenna and propagation.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let error { Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange) }
            if let error = session.receiverRequestError { Text(error).font(.callout).foregroundStyle(.orange) }
        }
        .padding(18)
        .frame(minWidth: 850, minHeight: 495)
        .studioToolWindow()
        .task {
            schedule = await loadSchedule()
            if schedule?.season != ShortwaveSchedule.season(at: .now) ||
                schedule.map({ Date().timeIntervalSince($0.downloaded) > 86_400 }) == true {
                await refresh()
            }
        }
    }

    private var languages: [String] {
        Set(schedule?.broadcasts.flatMap(\.languages) ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var zones: [Int] { Set(schedule?.broadcasts.flatMap(\.zones) ?? []).sorted() }

    private var helpStatus: String? {
        if schedule == nil {
            return refreshing ? "Downloading the public HFCC schedule…"
                : "There is no cached schedule on this Mac. Choose Refresh Schedule while online to make it available offline."
        }
        if error != nil { return "The update failed. You can browse the saved schedule and try Refresh Schedule again when online." }
        if scope == .tuned && !session.radio.snapshot().running { return emptyMessage(tuned: nil) }
        if !search.isEmpty || language != nil || zone != nil {
            return "All selected filters apply together. Clear the search and select All and All zones to broaden the results."
        }
        if session.availableReceivers.isEmpty { return "You can browse the schedule offline. Connect an SDR to use Tune." }
        if session.listeningBusy { return "Receiver Desk is busy. Try Tune when it’s available again." }
        return nil
    }

    private func listings(at date: Date) -> some View {
        let snapshot = session.radio.snapshot()
        let tuned = snapshot.running ? snapshot.tunedFrequency : nil
        let query = search.trimmingCharacters(in: .whitespaces)
        let rows = (schedule?.broadcasts ?? []).filter { row in
            (scope == .onAir ? row.isOnAir(at: date) : row.frequency == tuned && row.hasRemainingAirtime(at: date)) &&
                (language.map(row.languages.contains) ?? true) &&
                (zone.map(row.zones.contains) ?? true) &&
                (query.isEmpty || [row.broadcaster, row.site, String(row.frequency / 1_000)]
                    .contains { $0.localizedCaseInsensitiveContains(query) })
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(rows.count) \(rows.count == 1 ? "broadcast" : "broadcasts")").monospacedDigit()
                Spacer()
                if scope == .tuned, let tuned {
                    Text(String(format: "Tuned %.3f kHz", Double(tuned) / 1_000)).monospacedDigit()
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("\(context.date.formatted(Self.utcClockFormat)) UTC")
                        .monospacedDigit()
                        .fixedSize()
                        .accessibilityLabel("Current UTC time: \(context.date.formatted(Self.utcClockFormat))")
                        .help("Current UTC time from your Mac’s clock.")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if rows.isEmpty {
                ContentUnavailableView("No broadcasts to show", systemImage: "radio",
                                       description: Text(emptyMessage(tuned: tuned)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(rows) { row in
                    HStack(spacing: 12) {
                        Text("\(row.frequency / 1_000) kHz").font(.callout.monospacedDigit().weight(.semibold))
                            .frame(width: 88, alignment: .leading)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.broadcaster.isEmpty ? "Unknown broadcaster" : row.broadcaster).fontWeight(.medium)
                            Text([row.site, row.languages.joined(separator: ", "),
                                  row.target.isEmpty ? "" : "CIRAF \(row.target)"]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(row.timeLabel).monospacedDigit()
                            if scope == .tuned {
                                Text(row.isOnAir(at: date) ? "Scheduled now" : "Scheduled at another time")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                        if let mode = row.mode {
                            Button("Tune") { session.listen(row.frequency, mode: mode) }
                                .disabled(session.listeningBusy || session.availableReceivers.isEmpty)
                                .help("Tune Receiver Desk in \(mode.rawValue) mode")
                        } else {
                            Text("Digital").font(.caption).foregroundStyle(.secondary)
                                .help("This broadcast requires a digital shortwave decoder.")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func emptyMessage(tuned: UInt32?) -> String {
        if refreshing && schedule == nil { return "Downloading the HFCC schedule…" }
        if schedule == nil { return "Refresh to download the public HFCC schedule." }
        if scope == .tuned && tuned == nil { return "Tune a shortwave frequency in Receiver Desk or pick a broadcast from On Air Now." }
        return "Try another frequency or clear the filters."
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        error = nil
        defer { refreshing = false }
        do {
            let updated = try await ShortwaveSchedule.refresh()
            schedule = updated
            if let language, !languages.contains(language) { self.language = nil }
            if let zone, !zones.contains(zone) { self.zone = nil }
        } catch is CancellationError {
        } catch {
            self.error = "Couldn’t refresh the shortwave schedule. \(error.localizedDescription)"
            SkywaveLog.failure(.app, "HFCC schedule refresh failed.", error)
        }
    }
}
