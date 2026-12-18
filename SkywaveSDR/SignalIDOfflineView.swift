import SwiftUI

@MainActor
final class SignalOfflineManager: ObservableObject {
    enum Phase { case idle, checking, ready, running, paused, done, failed }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var checked = 0
    @Published private(set) var next: SignalCatalog?
    @Published private(set) var plan = SignalOfflinePlan()
    @Published private(set) var status = SignalTransfer()
    @Published private(set) var message = ""
    @Published private(set) var changes = 0
    private var job: Task<Void, Never>?

    var busy: Bool { phase == .checking || phase == .running }
    var missing: [String] { plan.unavailable + status.failed }
    var complete: Int { plan.current + status.processed - status.failed.count }
    var total: Int { plan.current + plan.files.count + plan.unavailable.count }
    var buttonTitle: String {
        switch phase {
        case .checking, .running: "Show Progress…"
        case .paused: "Resume Download…"
        default: "Download Entire Library…"
        }
    }
    var summary: String {
        if phase == .checking { return "Checking the offline library • \(checked) files checked" }
        return "\(phase == .paused ? "Paused" : "Downloading") • \(status.processed) of \(plan.files.count) files processed"
    }

    func cancel() { job?.cancel() }
    func discardPlan() {
        guard !busy else { return }
        next = nil
        phase = .idle
    }

    func check(_ browser: SignalIDBrowser) {
        guard !busy else { return }
        phase = .checking
        checked = 0
        message = ""
        next = nil
        plan = SignalOfflinePlan()
        status = SignalTransfer()
        job = Task {
            defer { job = nil }
            do {
                let fresh = try await browser.storage.checkForUpdates()
                next = fresh
                changes = browser.catalog.map { fresh.changes(from: $0) } ?? fresh.signals.count
                let result = try await browser.storage.plan(fresh.mediaNames) { count in
                    await self.showChecked(count)
                }
                try Task.checkCancellation()
                plan = result
                phase = .ready
            } catch {
                if Task.isCancelled {
                    message = "Check stopped. Your local library is unchanged."
                } else if (error as? URLError)?.code == .notConnectedToInternet {
                    message = "You’re offline. Your saved files are available. Reconnect to check for updates."
                } else {
                    message = error.localizedDescription
                }
                phase = .failed
            }
        }
    }

    private func showChecked(_ count: Int) { checked = count }
    private func showTransfer(_ current: SignalTransfer, after previous: SignalTransfer, browser: SignalIDBrowser) async {
        status = SignalTransfer(processed: previous.processed + current.processed,
                                bytes: previous.bytes + current.bytes, failed: previous.failed + current.failed)
        let file = plan.files[status.processed - 1]
        if status.failed.last != file.name, let url = try? await browser.storage.fileURL(file.name) {
            browser.saved(file, at: url)
        }
    }

    func start(_ browser: SignalIDBrowser) {
        guard phase == .ready || phase == .paused, let next else { return }
        message = ""
        phase = .running
        let previous = status
        let remaining = Array(plan.files.dropFirst(previous.processed))
        job = Task {
            defer { job = nil }
            var finished = false
            do {
                try await browser.beginOffline(next)
                try await browser.storage.transfer(remaining) { current in
                    await self.showTransfer(current, after: previous, browser: browser)
                }
                finished = true
            } catch {
                message = Task.isCancelled ? "Paused. Saved files are ready to use." : error.localizedDescription
            }
            await browser.completeOffline()
            phase = finished ? .done : .paused
        }
    }
}

struct SignalOfflineView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var browser: SignalIDBrowser
    @ObservedObject var manager: SignalOfflineManager
    @Environment(\.dismiss) private var dismiss

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var downloadStatus: String {
        switch manager.phase {
        case .idle, .checking: "Checking for updates"
        case .ready: "Check complete"
        case .running: "Downloading"
        case .paused: "Download paused"
        case .done: "Download complete"
        case .failed: "Check stopped"
        }
    }

    private var downloadHelp: String? {
        switch manager.phase {
        case .idle, .checking: return "Checking online for changes. Stop Checking leaves your current library in place."
        case .ready:
            if !manager.plan.files.isEmpty { return "Review the download size and available space, then choose Download Entire Library to save the remaining files." }
            if manager.changes > 0 { return "Only the catalog needs updating. Choose Update Catalog to save it." }
        case .running: return "Choose Hide to keep downloading while you browse. Leave the Signal ID window open."
        case .paused: return "Completed files are available. Choose Resume when online to continue."
        case .failed: return manager.message
        case .done: break
        }
        if !manager.missing.isEmpty { return "Expand the unavailable files list to check what’s missing. Check for Updates can retry files when online." }
        return "The local library is up to date. Try playing a downloaded sample before going offline."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Offline Signal Library", symbol: "arrow.down.circle", subtitle: downloadStatus)
                } else {
                    Label("Offline Signal Library", systemImage: "arrow.down.circle").font(.title2.bold())
                }
                Spacer()
                SkywaveHelpButton(.idOffline, status: downloadHelp)
            }
            Text("Save catalog entries, waterfall images and audio samples for both known and unidentified signals. You can pause and resume without starting over.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 7) {
                GridRow {
                    Text("On this Mac").foregroundStyle(.secondary)
                    let count = browser.inventory.files.count
                    Text("\(count) \(count == 1 ? "file" : "files") • \(size(browser.inventory.bytes + browser.inventory.catalogBytes))")
                }
                if let space = browser.inventory.availableBytes {
                    GridRow { Text("Available space").foregroundStyle(.secondary); Text(size(space)) }
                }
                if let catalog = manager.next {
                    GridRow {
                        Text("Wiki catalog").foregroundStyle(.secondary)
                        Text("\(catalog.signals.count) entries • \(catalog.unknownCount) unidentified")
                    }
                    if manager.phase == .ready {
                        GridRow {
                            Text("Catalog changes").foregroundStyle(.secondary)
                            Text(manager.changes == 0 ? "Up to date" : "\(manager.changes) entries added, updated or removed")
                        }
                        GridRow {
                            Text("To download").foregroundStyle(.secondary)
                            Text("\(manager.plan.files.count) files • About \(size(manager.plan.bytes))")
                        }
                        if manager.plan.updates > 0 {
                            GridRow {
                                Text("Replacements").foregroundStyle(.secondary)
                                Text("\(manager.plan.updates) newer versions included")
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
            .studioToolPanel(studio, padding: 12)
            if !studio { Divider() }
            progress
            if !manager.message.isEmpty {
                Text(manager.message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !manager.missing.isEmpty {
                DisclosureGroup("\(manager.missing.count) unavailable or unsupported files") {
                    ScrollView {
                        Text(manager.missing.joined(separator: "\n")).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 90)
                }.font(.callout)
            }
            HStack {
                if manager.busy {
                    Button(manager.phase == .running ? "Pause" : "Stop Checking") { manager.cancel() }
                } else {
                    Button("Check for Updates") { manager.check(browser) }
                }
                Spacer()
                Button(manager.busy ? "Hide" : "Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if manager.phase == .ready && (manager.changes > 0 || !manager.plan.files.isEmpty) {
                    Button(manager.plan.files.isEmpty ? "Update Catalog" : "Download Entire Library") {
                        manager.start(browser)
                    }.keyboardShortcut(.defaultAction)
                } else if manager.phase == .paused {
                    Button("Resume") { manager.start(browser) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22).frame(width: 545)
        .studioDetailCanvas(studio)
        .onAppear { if manager.phase == .idle { manager.check(browser) } }
    }

    @ViewBuilder private var progress: some View {
        switch manager.phase {
        case .idle, .checking:
            if let next = manager.next {
                let count = next.mediaNames.count
                ProgressView("Checking media • \(manager.checked) of \(count)", value: Double(manager.checked), total: Double(max(1, count)))
            } else {
                HStack { ProgressView().controlSize(.small); Text("Checking the wiki for catalog changes…") }
            }
        case .ready:
            if manager.plan.files.isEmpty && manager.changes == 0 && manager.missing.isEmpty {
                Label("All reference files are up to date.", systemImage: "checkmark.circle")
            } else {
                Text("\(manager.plan.current) files already saved and up to date. The download skips these files.")
            }
        case .running, .paused, .done:
            let status = manager.status
            let count = manager.plan.files.count
            if manager.phase == .done {
                Label("\(manager.complete) of \(manager.total) files available offline",
                      systemImage: manager.missing.isEmpty ? "checkmark.circle" : "exclamationmark.circle")
                if !manager.missing.isEmpty {
                    Text("Check for updates to retry missing files. The rest of the library is ready.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("\(status.processed) of \(count) files processed • \(size(status.bytes)) downloaded",
                             value: Double(status.processed), total: Double(max(1, count)))
                if status.processed < count {
                    Text(manager.plan.files[status.processed].name).font(.caption).lineLimit(1).truncationMode(.middle)
                }
            }
        case .failed: EmptyView()
        }
    }
}
