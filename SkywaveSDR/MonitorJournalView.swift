import SwiftUI

/// Journal media is fetched only for visible thumbnails. A shared metadata
/// index avoids rescanning the library once per signal in a morning report.
@MainActor final class MonitorJournalIndex: ObservableObject {
    private let journal: SignalJournalStore
    @Published private(set) var groups = [UUID: [SignalDiscovery]]()
    @Published private(set) var issue: String?
    private var revision: Int?
    private var loading: Task<Void, Never>?

    init(_ journal: SignalJournalStore) { self.journal = journal }

    func refresh() async {
        await loading?.value
        let version = await journal.monitorRevision
        guard revision != version else { return }
        if let loading { await loading.value; return }
        let work = Task {
            defer { loading = nil }
            do {
                let records = try await journal.list().records.filter { $0.monitorRunID != nil }
                groups = Dictionary(grouping: records) { $0.monitorRunID! }
                revision = version
                issue = nil
            } catch { issue = error.localizedDescription }
        }
        loading = work
        await work.value
    }
}

struct MonitorJournalSelection: Equatable {
    var run: UUID?
    var frequency: UInt32?
    var mode: ReceiverMode?
    var channel: ActivityHistoryChannel?
    var intervals: [DateInterval] = []

    func includes(_ entry: SignalDiscovery) -> Bool {
        guard let id = entry.monitorRunID else { return false }
        if let run, id != run { return false }
        if let frequency, entry.monitorFrequency != frequency { return false }
        if let mode, entry.mode != mode { return false }
        if let channel {
            guard channel.source == .background || channel.source == .backgroundBand,
                  entry.monitorBand == (channel.source == .backgroundBand),
                  entry.monitorReceiverID == channel.deviceKey, entry.setup == channel.setup,
                  entry.mode == channel.mode, entry.monitorFrequency == channel.frequency,
                  intervals.contains(where: { $0.start <= entry.date && entry.date < $0.end }) else { return false }
        }
        return true
    }
}

struct MonitorCapturesButton: View {
    let session: RadioSession
    let selection: MonitorJournalSelection
    private let version: Int
    @ObservedObject private var index: MonitorJournalIndex
    @State private var reviewing = false

    init(session: RadioSession, run: BackgroundMonitorRun, frequency: UInt32? = nil, mode: ReceiverMode? = nil) {
        self.session = session
        index = session.activityMonitors.journalIndex
        selection = .init(run: run.id, frequency: frequency, mode: mode)
        version = run.journalIDs?.count ?? 0
    }

    init(session: RadioSession, channel: ActivityHistoryChannel, intervals: [DateInterval], tick: Int) {
        self.session = session
        index = session.activityMonitors.journalIndex
        selection = .init(channel: channel, intervals: intervals)
        version = tick
    }

    private var entries: [SignalDiscovery] {
        if let id = selection.run { return (index.groups[id] ?? []).filter(selection.includes) }
        return index.groups.values.flatMap { $0.filter(selection.includes) }.sorted { $0.date > $1.date }
    }

    var body: some View {
        let count = entries.count
        let short = selection.frequency != nil || selection.channel != nil
        let title = count == 1 ? "1 waterfall" : "\(count) waterfalls"
        HStack(spacing: 0) {
            if count > 0 {
                Button(short ? String(count) : title, systemImage: "water.waves") { reviewing = true }
                    .controlSize(.small).accessibilityLabel(title).help("Review \(title) in the Signal Journal")
            } else if let issue = index.issue {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(issue)
            } else if selection.frequency != nil { Text("—").foregroundStyle(.secondary) }
            else { Color.clear.frame(width: 0, height: 0) }
        }
        .task(id: version) { await index.refresh() }
        .sheet(isPresented: $reviewing, onDismiss: { Task { await index.refresh() } }) {
            MonitorJournalReview(session: session, entries: entries)
        }
    }
}

struct MonitorJournalReview: View {
    let session: RadioSession
    let entries: [SignalDiscovery]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.receiverDeskLayout) private var layout
    @ObservedObject private var desk = SignalIDDesk.shared
    @State private var selection: UUID?
    @State private var selectedMedia: SignalDiscoveryMedia?
    @State private var loaded: UUID?
    @State private var problem: String?
    @State private var journalEntry: SignalDiscovery?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Signal Journal", systemImage: "water.waves").font(.title2.bold())
                Text(entries.count == 1 ? "1 waterfall" : "\(entries.count) waterfalls").foregroundStyle(.secondary)
                Spacer()
                SkywaveHelpButton(.idJournal, compact: true)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let record = entries.first(where: { $0.id == selection }) ?? entries.first {
                HStack(alignment: .top, spacing: 14) {
                    List(entries, selection: $selection) { entry in
                        MonitorTraceThumbnail(entry: entry, journal: session.discoveryFleet.journal)
                            .tag(entry.id)
                    }.frame(width: 215)
                        .onAppear { if selection == nil { selection = record.id } }
                    VStack(alignment: .leading, spacing: 10) {
                        Text(record.monitorPlanName ?? record.title).font(.headline).lineLimit(1)
                        Text(record.receiver + " · " + (record.setup?.label ?? record.antenna))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        HStack {
                            Text(SignalReference.hz(Double(record.monitorFrequency ?? record.dial))).font(.title3.bold())
                            Text(record.mode?.rawValue ?? "")
                            Spacer()
                            if let margin = record.monitorMargin { Text(String(format: "%+.1f dB", margin)) }
                        }
                        Text(record.date.formatted(date: .abbreviated, time: .standard))
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        if let problem {
                            Text(problem).foregroundStyle(.orange).frame(maxHeight: .infinity)
                        } else if let media = selectedMedia, loaded == record.id {
                            WaterfallView(rows: media.rows, historyDepth: max(1, media.rows.count))
                                .id(record.id).clipShape(RoundedRectangle(cornerRadius: 8))
                            HStack {
                                Text(SignalReference.hz(record.frequency + record.measurements.lower))
                                Spacer()
                                Text(SignalReference.hz(record.frequency + record.measurements.upper))
                            }.font(.caption.monospacedDigit())
                            HStack {
                                Button("Journal entry") { journalEntry = record }
                                Button(media.clip == nil ? "Analyze in Signal ID" : "Review audio in Signal ID") {
                                    desk.reopen(record, media: media)
                                    openWindow(id: "signal-id")
                                }.disabled(desk.loading || desk.analyzing || desk.finishing)
                                Spacer()
                                if let mode = record.mode, let hz = record.monitorFrequency {
                                    let dial = SignalDial(frequency: hz, mode: mode)
                                    let same = session.listeningReceiver?.discoveryKey == record.monitorReceiverID
                                    Button("Tune") {
                                        guard session.listeningReceiver?.discoveryKey == record.monitorReceiverID,
                                              dial.issue(session) == nil else { return }
                                        dial.tune(session)
                                        dismiss()
                                    }.disabled(!same || dial.issue(session) != nil)
                                        .help(same ? dial.issue(session) ?? "Tune the original receiver" : "Select the original SDR in Receiver Desk first.")
                                }
                            }.controlSize(.small)
                        } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .task(id: record.id) {
                    problem = nil
                    selectedMedia = nil
                    do {
                        let media = try await session.discoveryFleet.journal.media(record.id)
                        guard !Task.isCancelled else { return }
                        loaded = record.id
                        selectedMedia = media
                    } catch { if !Task.isCancelled { problem = "This capture is no longer available." } }
                }
            } else {
                ContentUnavailableView("No saved waterfalls", systemImage: "water.waves")
            }
        }.padding(18).frame(width: 770, height: 490).studioDetailCanvas(layout == .studio)
        .sheet(item: $journalEntry, onDismiss: { dismiss() }) { record in
            MonitorJournalEntry(store: session.discoveryFleet.journal, id: record.id)
        }
    }
}

private struct MonitorJournalEntry: View {
    @StateObject private var journal: SignalJournal
    let id: UUID
    @Environment(\.openWindow) private var openWindow

    init(store: SignalJournalStore, id: UUID) {
        _journal = StateObject(wrappedValue: SignalJournal(store: store))
        self.id = id
    }

    var body: some View {
        SignalJournalView(journal: journal, desk: .shared, selected: id, restrictedID: id, onOpen: { openWindow(id: "signal-id") })
            .task { await journal.refresh() }
    }
}

private struct MonitorTraceThumbnail: View {
    let entry: SignalDiscovery
    let journal: SignalJournalStore
    @State private var rows: [[Float]] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(SignalReference.hz(Double(entry.monitorFrequency ?? entry.dial))).fontWeight(.medium)
                Spacer()
                if entry.monitorAudio == true { Image(systemName: "speaker.wave.2") }
            }
            if !rows.isEmpty {
                WaterfallView(rows: rows, historyDepth: rows.count).frame(height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            Text(entry.date.formatted(date: .abbreviated, time: .standard)).font(.caption.monospacedDigit())
        }.padding(.vertical, 5)
        .task(id: entry.id) {
            let result = try? await journal.media(entry.id)
            if !Task.isCancelled { rows = result?.rows ?? [] }
        }
        .onDisappear { rows = [] }
    }
}
