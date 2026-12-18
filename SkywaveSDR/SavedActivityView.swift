import SwiftUI

enum SavedActivitySection: String, CaseIterable {
    case activity = "24 hours", watch = "Watchlist", events = "Alerts & saves"
}

/// A snapshot, independent of the selected USB device. Keep the root store
/// separate until a real hunt claims it. Short display IDs never decide ownership.
struct SavedActivity: Identifiable, Sendable {
    let id: String
    let receiver: String
    let report: HuntReport
    let watches: [HuntWatch]
    let warning: String

    func count(in section: SavedActivitySection) -> Int {
        switch section {
        case .activity: report.activity.count
        case .watch: watches.count
        case .events: report.events.count
        }
    }

    @MainActor static func load(from fleet: DiscoveryFleet, now: Date = .now) async throws -> [Self] {
        let settings = fleet.savedActivityDefaults
        var labels = [String: String]()
        // A failed history lookup should not prevent reviewing an intact watchlist.
        let history = (try? await fleet.reports.history()) ?? []
        for run in history.sorted(by: { $0.start < $1.start }) {
            if let key = run.receiverKey { labels[key] = run.receiver }
        }
        for window in fleet.notebook.windows {
            let source = window.band.source
            if labels[source.key] == nil { labels[source.key] = source.receiver }
        }
        var current = [String: HuntReport]()
        for hunt in fleet.hunts.values {
            guard let device = hunt.device else { continue }
            labels[device.discoveryKey] = device.discoveryLabel
            if !hunt.report.activity.isEmpty || !hunt.report.events.isEmpty {
                current[device.discoveryKey] = hunt.report
            }
        }
        return try await read(root: fleet.root, owner: settings.owner, watchlists: settings.watches,
                              labels: labels, current: current, now: now)
    }

    private static func validKey(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func read(root: URL, owner: String?, watchlists: [String: Data], labels: [String: String],
                             current: [String: HuntReport], now: Date) async throws -> [Self] {
        let original = owner.flatMap { validKey($0) ? $0 : nil } ?? ""
        let fm = FileManager.default
        let base = root.resolvingSymlinksInPath()
        let receivers = base.appendingPathComponent("Receivers")
        var keys = Set(watchlists.keys.filter(validKey)).union(current.keys)
        if fm.fileExists(atPath: receivers.path), receivers.resolvingSymlinksInPath().path == receivers.path {
            let dirs = try fm.contentsOfDirectory(at: receivers, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            for dir in dirs where validKey(dir.lastPathComponent) {
                let attributes = try? dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if attributes?.isDirectory == true, attributes?.isSymbolicLink == false {
                    keys.insert(dir.lastPathComponent)
                }
            }
        }
        keys.insert(original)
        var snapshots = [Self]()
        for key in keys.sorted() {
            try Task.checkCancellation()
            let folder = key == original ? base : receivers.appendingPathComponent(key)
            let file = folder.appendingPathComponent("Activity.json")
            let data = watchlists[key == original ? "" : key]
            let exists = fm.fileExists(atPath: file.path)
            guard exists || data != nil || current[key] != nil else { continue }
            var issues = [String]()
            var report = HuntReport()
            if let live = current[key] {
                report = live
            } else if exists {
                do {
                    guard file.resolvingSymlinksInPath().path == file.path else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    let saved = try await HuntReportStore(url: file).load()
                    guard saved.activity.allSatisfy({ $0.key == $0.value.frequency }) else { throw CocoaError(.fileReadCorruptFile) }
                    report = saved
                } catch { issues.append("Couldn’t read saved activity.") }
            }
            report.prune(now)
            var watches = [HuntWatch]()
            if let data {
                do { watches = try JSONDecoder().decode([HuntWatch].self, from: data) }
                catch { issues.append("Couldn’t read the saved watchlist.") }
            }
            let fallback = key.isEmpty ? "Original SDR" : "SDR · " + key.prefix(6).uppercased()
            snapshots.append(Self(id: key, receiver: labels[key] ?? fallback, report: report,
                                  watches: watches, warning: issues.joined(separator: " ")))
        }
        return snapshots.sorted { $0.receiver.localizedStandardCompare($1.receiver) == .orderedAscending }
    }
}

struct SavedActivityView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let fleet: DiscoveryFleet
    let section: SavedActivitySection
    @State private var receivers = [SavedActivity]()
    @State private var selected: String?
    @State private var revision = 0
    @State private var loading = true
    @State private var issue = ""

    var body: some View {
        let current = receivers.first { $0.id == selected } ??
            receivers.first { $0.count(in: section) > 0 } ?? receivers.first
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let current {
                    Picker("Saved receiver", selection: Binding(get: { current.id }, set: { selected = $0 })) {
                        ForEach(receivers) { item in
                            Text("\(item.receiver) (\(item.count(in: section)))").tag(item.id)
                        }
                    }.frame(maxWidth: 380)
                }
                Spacer()
                Text(section == .watch ? "Connect the SDR to edit its watchlist." : "Last 24 UTC hours")
                    .foregroundStyle(.secondary).font(.callout)
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }.disabled(loading)
            }
            .studioToolPanel(studio)
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            if let current {
                if !current.warning.isEmpty { Text(current.warning).foregroundStyle(.orange) }
                switch section {
                case .activity:
                    HuntHeatmap(report: current.report)
                case .watch:
                    List(current.watches) { watch in
                        HStack {
                            Label(SignalReference.hz(Double(watch.frequency)), systemImage: "star")
                                .monospacedDigit().frame(width: 175, alignment: .leading)
                            if watch.name != SignalReference.hz(Double(watch.frequency)) { Text(watch.name) }
                        }.padding(.vertical, 5)
                    }.studioDetailList(studio)
                    .overlay {
                        if current.watches.isEmpty { ContentUnavailableView("No saved watches on this SDR", systemImage: "star") }
                    }
                case .events:
                    SavedHuntEvents(events: current.report.events, journal: fleet.journal).id(current.id)
                }
            } else if loading {
                ProgressView("Reading saved activity…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No saved receiver activity", systemImage: "antenna.radiowaves.left.and.right",
                    description: Text("Enable Detect Signals or add a watch on a connected SDR to see it here."))
            }
        }
        .task(id: revision) {
            loading = true
            do {
                let result = try await SavedActivity.load(from: fleet)
                guard !Task.isCancelled else { return }
                receivers = result
                issue = ""
            } catch {
                guard !Task.isCancelled else { return }
                issue = "Couldn’t read the receiver list. " + error.localizedDescription
            }
            loading = false
        }
    }
}

private struct SavedHuntEvents: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let events: [HuntEvent]
    let journal: SignalJournalStore
    @ObservedObject private var desk = SignalIDDesk.shared
    @Environment(\.openWindow) private var openWindow
    @State private var opening: UUID?
    @State private var message = ""

    private var busy: Bool { desk.analyzing || desk.finishing || desk.loading }

    var body: some View {
        VStack(alignment: .leading) {
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            List(events) { event in
                HStack {
                    Text(SignalDiscovery.utc(event.date)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Text(event.message)
                    Spacer()
                    if let id = event.discovery {
                        Button("Open in Signal ID") { opening = id }
                            .disabled(busy || opening != nil)
                    }
                }.padding(.vertical, 5)
            }.studioDetailList(studio)
            .overlay {
                if events.isEmpty { ContentUnavailableView("No alerts or saves in the last 24 UTC hours", systemImage: "bell") }
            }
        }
        .task(id: opening) {
            guard let id = opening else { return }
            defer { opening = nil }
            message = ""
            let previous = desk.observation?.id
            do {
                let (record, media) = try await journal.savedEvent(id)
                guard !Task.isCancelled else { return }
                guard !busy, previous == desk.observation?.id else {
                    message = "Signal ID changed while opening the capture. Try again when ready."
                    return
                }
                desk.reopen(record, media: media)
                openWindow(id: "signal-id")
            } catch { message = "This journal entry or its media is no longer available." }
        }
    }
}

extension SignalJournalStore {
    func savedEvent(_ id: UUID) throws -> (SignalDiscovery, SignalDiscoveryMedia) {
        let directory = folder.resolvingSymlinksInPath().appendingPathComponent(id.uuidString)
        let file = directory.appendingPathComponent("entry.json")
        let capture = directory.appendingPathComponent("capture.plist")
        guard file.resolvingSymlinksInPath().path == file.path,
              capture.resolvingSymlinksInPath().path == capture.path else { throw CocoaError(.fileReadUnknown) }
        let record = try JSONDecoder().decode(SignalDiscovery.self, from: Data(contentsOf: file))
        guard record.id == id else { throw CocoaError(.fileReadCorruptFile) }
        let content = try media(id)
        if let width = content.rows.first?.count {
            guard width > 0, content.rows.allSatisfy({ $0.count == width && $0.allSatisfy(\.isFinite) }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        return (record, content)
    }
}
