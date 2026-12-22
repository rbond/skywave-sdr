import SwiftUI

/// A view across the Mac's library. There is intentionally no "offline"
/// receiver to configure, claim a watchlist or become the target of a retune.
struct SavedDiscoveryView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let fleet: DiscoveryFleet
    let showMorning: (String) -> Void
    @EnvironmentObject private var training: DiscoveryTrainingPresentation
    @Environment(\.openWindow) private var openWindow
    @State private var section = Section.sessions
    @State private var journal: JournalSelection?

    private enum JournalSelection: Int, Identifiable {
        case all, bookmarks
        var id: Int { rawValue }
    }

    private enum Section: Hashable, CaseIterable, RawRepresentable {
        case sessions
        case activity(SavedActivitySection)
        case reception(SavedReceptionSection)

        static let allCases: [Section] = [.sessions] +
            SavedActivitySection.allCases.map(Section.activity) + SavedReceptionSection.allCases.map(Section.reception)

        init?(rawValue: String) {
            guard let match = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
            self = match
        }

        var rawValue: String {
            switch self {
            case .sessions: "Sessions"
            case .activity(let item): item.rawValue
            case .reception(let item): item.rawValue
            }
        }

        var topic: SkywaveHelpTopic {
            switch self {
            case .sessions: .savedDiscovery
            case .activity(.activity): .activity
            case .activity(.watch): .watchlist
            case .activity(.events): .alerts
            case .reception(.patterns): .patterns
            case .reception(.compare): .compare
            case .reception(.history): .history
            case .reception(.log): .logbook
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if studio {
                    StudioToolHeading(title: "Saved discoveries", symbol: "archivebox",
                                      subtitle: "Across all receivers on this Mac")
                } else {
                    Label("Saved discoveries", systemImage: "archivebox").font(.title2.bold())
                }
                Spacer()
                Button("Training samples…", systemImage: "waveform") {
                    training.request = .init()
                }.buttonStyle(.borderedProminent)
                    .help("Open Guided review, Readiness, Dataset quality, Model check and Train & compare across all receivers.")
                Button("Journal…", systemImage: "book.closed") { journal = .all }
                Button("Bookmarks…", systemImage: "bookmark") { journal = .bookmarks }
                Button("Signal ID") { openWindow(id: "signal-id") }
                    .help("Browse the local signal library or load a recording.")
                SkywaveHelpButton(.savedDiscovery, compact: true)
            }
            HStack {
                SignalHuntTabs(selection: $section, accessibilityName: "Saved views", itemWidth: studio ? 100 : 102)
                    .font(.callout)
                Spacer(minLength: 0)
                if section != .sessions {
                    SkywaveHelpButton(section.topic, status: "Saved views use data on this Mac. Live controls are available in Receiver with a connected SDR.", compact: true)
                }
            }.frame(height: 26)
            Divider()
            switch section {
            case .sessions:
                SavedDiscoverySessions(fleet: fleet, showMorning: showMorning)
            case .activity(let page):
                SavedActivityView(fleet: fleet, section: page)
            case .reception(let page):
                SavedReceptionView(fleet: fleet, section: page)
            }
        }.padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $journal) { selection in
            SavedDiscoveryJournal(store: fleet.journal, bookmarksOnly: selection == .bookmarks)
        }
    }
}

private struct SavedDiscoveryJournal: View {
    @StateObject private var journal: SignalJournal
    @Environment(\.openWindow) private var openWindow
    let bookmarksOnly: Bool

    init(store: SignalJournalStore, bookmarksOnly: Bool) {
        _journal = StateObject(wrappedValue: SignalJournal(store: store))
        self.bookmarksOnly = bookmarksOnly
    }

    var body: some View {
        SignalJournalView(journal: journal, desk: .shared, bookmarksOnly: bookmarksOnly,
                          onOpen: { openWindow(id: "signal-id") })
            .task { await journal.refresh() }
    }
}

/// Count only metadata, including captures made outside a timer. A missing
/// report cannot hide a sample from the all-session review.
struct SavedSampleCounts: Sendable {
    var total = 0
    var unreviewed = 0
    var unreadable = 0
    var sessions = [UUID: Int]()
}

extension TrainingStore {
    func savedCounts() throws -> SavedSampleCounts {
        var result = SavedSampleCounts()
        _ = try visitSamples(stamps: false) { id, folder, _ in
            guard let sample = readSample(id, at: folder) else { result.unreadable += 1; return }
            result.total += 1
            if sample.verdict == .pending { result.unreviewed += 1 }
            if let run = sample.runID { result.sessions[run, default: 0] += 1 }
        }
        return result
    }
}

private struct SavedDiscoverySessions: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let fleet: DiscoveryFleet
    let showMorning: (String) -> Void
    @EnvironmentObject private var training: DiscoveryTrainingPresentation
    @Environment(\.openWindow) private var openWindow
    @State private var runs = [OvernightSession]()
    @State private var counts: SavedSampleCounts?
    @State private var loading = true
    @State private var revision = 0
    @State private var warning = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    if let counts {
                        if studio {
                            HStack(spacing: 18) {
                                StudioMapMetric(title: counts.total == 1 ? "training sample" : "training samples",
                                                value: counts.total, symbol: "waveform")
                                StudioMapMetric(title: "unreviewed", value: counts.unreviewed, symbol: "tray")
                            }
                        } else {
                            Text("\(counts.total) training \(counts.total == 1 ? "sample" : "samples") · \(counts.unreviewed) unreviewed").font(.headline).monospacedDigit()
                        }
                    } else {
                        Text("Local training library").font(.headline)
                    }
                    Text("The library includes all receivers and captures made outside overnight sessions.")
                        .foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                Button("Shortwave Guide") { openWindow(id: "shortwave-guide") }
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }.disabled(loading)
            }
            .studioToolPanel(studio, padding: 12)
            if !warning.isEmpty { Text(warning).foregroundStyle(.orange) }
            HStack {
                if studio {
                    StudioSectionHeader(title: "Archived Signal Discovery sessions", symbol: "moon.stars")
                    Text(runs.count.formatted()).monospacedDigit().foregroundStyle(StudioDeskColors.highlight)
                } else {
                    Text("Archived Signal Discovery sessions").font(.title3.bold())
                }
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Text("Local start time · Newest first").font(.callout).foregroundStyle(.secondary)
            }
            List(runs) { run in
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(run.start.formatted(date: .abbreviated, time: .shortened)).fontWeight(.medium)
                        Text(run.completion ?? "Saved checkpoint").font(.caption).foregroundStyle(.secondary)
                    }.frame(width: 176, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(run.receiver).bold()
                        Text(run.setup?.label ?? "Setup not recorded").foregroundStyle(.secondary)
                    }.lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(run.dialLabel)
                        Text("\(run.signals.count) frequency \(run.signals.count == 1 ? "group" : "groups")").font(.caption).foregroundStyle(.secondary)
                    }.frame(width: 148, alignment: .leading)
                    if let count = counts?.sessions[run.id], count > 0 {
                        Button("Review \(count.formatted()) \(count == 1 ? "sample" : "samples")…") { training.request = .init(run: run.id) }
                            .help("Review the training samples saved in this session.")
                    }
                    Button("Morning report") { showMorning(run.morning) }
                        .help("View all receivers for the morning of " + run.morning)
                }.padding(.vertical, 7).buttonStyle(.bordered).controlSize(.small)
            }
            .scrollContentBackground(studio ? .hidden : .automatic)
            .studioToolPanel(studio, padding: 4)
            .overlay {
                if !loading && runs.isEmpty {
                    ContentUnavailableView("No archived sessions", systemImage: "moon.stars",
                        description: Text("Choose Monitoring for current plans and their history. Open Journal for saved waterfalls."))
                }
            }
        }
        .onChange(of: training.revision) { _, _ in revision += 1 }
        .task(id: revision) {
            loading = true
            var issues = [String]()
            do {
                let history = try await fleet.reports.history()
                guard !Task.isCancelled else { return }
                runs = history.sorted { $0.start > $1.start }
            } catch { issues.append("Overnight reports unavailable. " + error.localizedDescription) }
            do {
                let snapshot = try await fleet.journal.training.savedCounts()
                guard !Task.isCancelled else { return }
                counts = snapshot
                if snapshot.unreadable > 0 { issues.append("\(snapshot.unreadable) unreadable training entries.") }
            } catch {
                counts = nil
                issues.append("Training counts unavailable. " + error.localizedDescription)
            }
            guard !Task.isCancelled else { return }
            warning = issues.joined(separator: " ")
            loading = false
        }
    }
}
