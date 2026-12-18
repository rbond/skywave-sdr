import SwiftUI

enum SavedReceptionSection: String, CaseIterable {
    case patterns = "Patterns", compare = "Compare", history = "Shortwave history", log = "DX logbook"
}

/// Archive choices come from the recorded setup, never the active Desk.
/// Patterns span antennas at a site. Shortwave strength needs the exact source.
struct SavedReception: Sendable {
    struct Location: Identifiable, Sendable {
        let id: String
        let name: String
        let predictions: [DiscoveryPrediction]
    }

    struct Setup: Identifiable, Sendable {
        let source: DiscoverySource
        let history: ShortwaveHistory
        var id: DiscoverySource { source }
    }

    let section: SavedReceptionSection
    let date: Date
    var locations = [Location]()
    var setups = [Setup]()
    var periods = [DiscoveryPeriod]()
    var broadcasts = [ShortwaveBroadcast]()
    var issue = ""

    @MainActor static func load(_ section: SavedReceptionSection, fleet: DiscoveryFleet) async throws -> Self {
        let date = Date()
        if section == .log {
            let guide = await ShortwaveSchedule.cached()
            try Task.checkCancellation()
            return Self(section: section, date: date, broadcasts: guide?.broadcasts ?? [])
        }

        await fleet.notebook.load()
        try Task.checkCancellation()
        var issue = fleet.notebook.issue
        var reports = [OvernightSession]()
        if section == .compare {
            do { reports = try await fleet.reports.history() }
            catch { issue = [issue, error.localizedDescription].filter { !$0.isEmpty }.joined(separator: " · ") }
        }
        try Task.checkCancellation()
        let windows = fleet.notebook.windows
        var result = try await summarize(section, windows: windows, reports: reports, date: date)
        result.issue = issue
        return result
    }

    /// Run grouping and statistics off the main actor. Prefer the most recent
    /// recorded choice, including a source that is no longer connected.
    private static func summarize(_ section: SavedReceptionSection, windows: [DiscoveryWindow],
                                  reports: [OvernightSession], date: Date) async throws -> Self {
        var result = Self(section: section, date: date)
        let recent = windows.sorted { a, b in
            a.start == b.start ? a.id.uuidString < b.id.uuidString : a.start > b.start
        }
        switch section {
        case .patterns:
            let groups = Dictionary(grouping: recent, by: { $0.band.source.setup.locationKey })
            var seen = Set<String>()
            for window in recent {
                try Task.checkCancellation()
                let site = window.band.source.setup
                guard seen.insert(site.locationKey).inserted, let group = groups[site.locationKey] else { continue }
                let rows = DiscoveryPatterns.predictions(group, site: site.locationKey, now: date)
                result.locations.append(Location(id: site.locationKey, name: site.site, predictions: rows))
            }
        case .history:
            let shortwave = recent.filter { $0.band.mode == .shortwaveAM }
            let groups = Dictionary(grouping: shortwave, by: { $0.band.source })
            var seen = Set<DiscoverySource>()
            for window in shortwave {
                try Task.checkCancellation()
                let source = window.band.source
                guard seen.insert(source).inserted, let group = groups[source] else { continue }
                let summary = ShortwaveHistory(group, source: source, at: date)
                result.setups.append(Setup(source: source, history: summary))
            }
        case .compare:
            result.periods = DiscoveryPeriod.choices(windows, now: date) + DiscoveryPeriod.archives(reports, excluding: windows)
        case .log: break
        }
        return result
    }
}

struct SavedReceptionView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let fleet: DiscoveryFleet
    let section: SavedReceptionSection
    @StateObject private var journal: SignalJournal
    @State private var data: SavedReception?
    @State private var site: String?
    @State private var source: DiscoverySource?
    @State private var pendingOnly = false
    @State private var logSearch = ""
    @State private var refresh = 0
    @State private var loading = false

    init(fleet: DiscoveryFleet, section: SavedReceptionSection) {
        self.fleet = fleet
        self.section = section
        _journal = StateObject(wrappedValue: SignalJournal(store: fleet.journal))
    }

    private struct Request: Equatable {
        let section: SavedReceptionSection
        let refresh: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let data, data.section == section {
                let location = data.locations.first { $0.id == site }
                    ?? data.locations.first { !$0.predictions.isEmpty } ?? data.locations.first
                let setup = data.setups.first { $0.source == source }
                    ?? data.setups.first { !$0.history.bands.isEmpty } ?? data.setups.first
                HStack {
                    if let location {
                        Picker("Location", selection: Binding(get: { location.id }, set: { site = $0 })) {
                            ForEach(data.locations) { Text($0.name).tag($0.id) }
                        }.frame(maxWidth: 360, alignment: .leading)
                    } else if let setup {
                        Picker("Setup", selection: Binding(get: { setup.source }, set: { source = $0 })) {
                            ForEach(data.setups) { Text($0.source.label).tag($0.source) }
                        }.frame(maxWidth: 520, alignment: .leading)
                    } else {
                        Text(section == .compare ? "Compare reception periods" : section.rawValue).font(.headline)
                    }
                    Spacer(minLength: 4)
                    if loading { ProgressView().controlSize(.small) }
                    Text(SignalDiscovery.utc(data.date)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }.disabled(loading)
                }.frame(height: 26).studioToolPanel(studio, padding: 8)
                if !data.issue.isEmpty { Text(data.issue).foregroundStyle(.orange) }
                switch section {
                case .patterns:
                    if let location {
                        ReceptionPredictions(site: location.name, predictions: location.predictions) { EmptyView() }
                    } else {
                        ContentUnavailableView("No saved reception history", systemImage: "waveform",
                            description: Text("Run Detect Signals on a receiver to start recording activity by location."))
                    }
                case .compare:
                    ReceptionComparison(periods: data.periods)
                case .history:
                    ShortwaveHistoryPanel(source: setup?.source, history: setup?.history, journal: journal, issue: "")
                case .log:
                    DXLogbookPanel(journal: journal, broadcasts: data.broadcasts, pendingOnly: $pendingOnly, logSearch: $logSearch)
                }
            } else {
                ProgressView("Reading saved observations…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: Request(section: section, refresh: refresh)) {
            loading = true
            do {
                let snapshot = try await SavedReception.load(section, fleet: fleet)
                try Task.checkCancellation()
                if section == .log || section == .history { await journal.refresh() }
                try Task.checkCancellation()
                data = snapshot
            } catch {
                guard !Task.isCancelled else { return }
                data = SavedReception(section: section, date: Date(), issue: error.localizedDescription)
            }
            loading = false
        }
    }
}
