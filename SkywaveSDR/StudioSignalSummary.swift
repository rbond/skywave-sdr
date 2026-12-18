import SwiftUI

/// The compact inspector uses the same observation and journal as the full Signal ID window.
struct StudioSignalSummary: View {
    @ObservedObject var session: RadioSession
    @ObservedObject private var desk = SignalIDDesk.shared
    @StateObject private var journal = SignalJournal()
    @Environment(\.openWindow) private var openWindow
    @State private var draft: SignalJournalDraft?
    @State private var showingJournal = false
    @State private var matches: [SignalCandidate] = []
    @State private var hasLibrary = false
    let docked: Bool
    let tune: (UInt32, ReceiverMode) -> Void

    private var busy: Bool { desk.analyzing || desk.loading || desk.finishing }
    private var comparison: String {
        "\(desk.observation?.id.uuidString ?? "")-\(busy)-\(desk.measurements.seconds)"
    }

    var body: some View {
        ScrollView {
            if let target = desk.observation {
                let layout = docked ? AnyLayout(HStackLayout(alignment: .top, spacing: 22))
                                    : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                layout {
                    summary(target)
                    actions(target)
                }.padding(14)
            } else {
                ContentUnavailableView("No signal selected", systemImage: "waveform",
                    description: Text("Right-click a trace in the waterfall or choose Use Current Dial."))
            }
        }
        Divider()
        HStack {
            Button("Use Current Dial") { desk.useDial(session) }
                .disabled(busy || session.listeningBusy)
            Spacer()
            Button("Full Signal ID", systemImage: "arrow.up.right.square") { openWindow(id: "signal-id") }
        }
        .buttonStyle(.plain).font(.callout).foregroundStyle(StudioDeskColors.highlight).padding(12)
        .task(id: comparison) {
            matches = []
            guard !busy, let target = desk.observation else { return }
            let snapshot = desk.measurements
            let entries = await SignalLibrary.shared.load()?.signals ?? []
            guard !Task.isCancelled else { return }
            hasLibrary = !entries.isEmpty
            matches = Array(SignalCandidate.ranked(entries, target: target, measurements: snapshot,
                                                    similarities: [:]).prefix(5))
        }
        .task { await journal.refresh() }
        .sheet(item: $draft) { SignalDiscoveryEditor(journal: journal, draft: $0) }
        .sheet(isPresented: $showingJournal) { SignalJournalView(journal: journal, desk: desk, selected: nil) }
    }

    private func summary(_ target: SignalObservation) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(target.frozen ? "Frozen history" : target.live ? "Observation" : "Saved signal")
                .font(StudioMetrics.caption).foregroundStyle(StudioDeskColors.secondary)
            Text(target.frequencyLabel).font(.title2.weight(.semibold).monospacedDigit())
            Text(target.sourceLabel).font(.callout).foregroundStyle(.secondary)
            if !target.snapshot.spectrum.isEmpty {
                SpectrumView(bins: target.snapshot.spectrum, passband: target.snapshot.inputRate > 0 ? target.normalized : nil)
                    .frame(height: 78).clipShape(RoundedRectangle(cornerRadius: 7))
                    .accessibilityLabel("Observed spectrum")
            }
            LabeledContent("Mode", value: target.mode)
            LabeledContent("Offset", value: String(format: "%+.2f kHz", target.offset / 1000))
            if let width = desk.measurements.width, !desk.measurements.clipped {
                LabeledContent(desk.measurements.waterfallBinHz != nil ? "Estimated width" : "99% width",
                               value: SignalReference.hz(width))
            }
            if !desk.notice.isEmpty { Text(desk.notice).font(.caption).foregroundStyle(.secondary) }
        }
        .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actions(_ target: SignalObservation) -> some View {
        let hz = UInt32(exactly: target.matchingFrequency(desk.measurements).rounded())
        return VStack(alignment: .leading, spacing: 10) {
            if busy {
                ProgressView("Processing signal…").controlSize(.small)
            } else if let first = matches.first {
                Text("Possible match").font(StudioMetrics.caption).foregroundStyle(StudioDeskColors.secondary)
                Text(first.entry.name).font(.headline)
                Text("\(first.score)/100 · " + first.reasons.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text(hasLibrary ? "No match in the local library." : "Open full Signal ID to load the reference library.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let hz, target.recording == nil {
                Button("Tune here", systemImage: "scope") { tune(hz, target.snapshot.mode) }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || session.listeningBusy || target.device != session.selectedDevice ||
                              session.listeningReceiver == nil || session.receptionIssue(hz, mode: target.snapshot.mode) != nil)
            }
            Button("Save Discovery…", systemImage: "bookmark") {
                let m = desk.measurements
                let entry = SignalDiscovery(target: target, measurements: m, filter: target.filter,
                    suggestions: matches.map { "\($0.entry.name) · \($0.score)/100" })
                draft = SignalJournalDraft(entry: entry, media: SignalDiscoveryMedia(target: target, measurements: m, clip: desk.clip))
            }.disabled(busy || target.savedID != nil)
            Button("Signal Journal", systemImage: "book") { showingJournal = true }.disabled(busy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
