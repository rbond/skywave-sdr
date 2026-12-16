import SwiftUI

struct TrainingControls: View {
    @ObservedObject var collector: TrainingCollector
    let store: TrainingStore
    let receiver: String
    @State private var show = false
    var body: some View {
        HStack {
            Button("Training samples…", systemImage: "waveform.badge.plus") { show = true }
            Spacer()
            Text(collector.enabled ? "On · \(collector.saved) saved" : "Off")
                .foregroundStyle(collector.enabled ? Color.mint : .secondary).font(.caption)
        }
        .sheet(isPresented: $show) {
            TrainingLibrary(collector: collector, store: store, receiver: receiver)
        }
    }
}

struct TrainingLibrary: View {
    @ObservedObject var collector: TrainingCollector
    let store: TrainingStore
    let receiver: String
    @State private var inventory = TrainingStore.Inventory()
    @State private var selected: UUID?
    @State private var issue = ""
    @State private var filter = ""
    @Environment(\.dismiss) private var dismiss

    private func refresh() async {
        do {
            inventory = try await store.list()
            issue = inventory.unreadable == 0 ? "" : "\(inventory.unreadable) unreadable training entries."
        } catch { issue = error.localizedDescription }
    }

    var body: some View {
        let samples = inventory.samples.filter { item in
            filter.isEmpty || [item.description, item.label, item.notes, item.verdict.rawValue, item.entry.title]
                .contains { $0.localizedStandardContains(filter) }
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Local training samples", systemImage: "waveform").font(.title2.bold())
                Spacer()
                Button("Open folder") { NSWorkspace.shared.open(store.root) }.disabled(inventory.samples.isEmpty)
                Button("Refresh") { Task { await refresh() } }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(receiver).bold()
            HStack(spacing: 18) {
                Toggle("Collect while detecting", isOn: $collector.enabled)
                Toggle("Dial audio (up to 3 s)", isOn: $collector.audio).disabled(!collector.enabled)
                Toggle("Full-span raw I/Q (up to 128 KiB)", isOn: $collector.iq).disabled(!collector.enabled)
            }
            Text("Saves waterfalls, fingerprints, measurements, receiver and profile names on this Mac. Audio requires an on-dial signal. I/Q may include other transmissions. Media is optional. Samples stay local for review. No model training runs.")
                .fixedSize(horizontal: false, vertical: true)
            Text("After 5 s of activity · At most one sample per minute per SDR and one per frequency every 30 min · Stops at session end or the storage limit. The library uses the Overnight free-space reserve.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text("All receivers · \(inventory.samples.count)/500 samples · " +
                    String(format: "%.1f / 128 MB", Double(inventory.bytes)/1e6)).monospacedDigit()
                TextField("Search labels, setup or frequency", text: $filter).textFieldStyle(.roundedBorder)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            if !collector.issue.isEmpty { Text(collector.issue).foregroundStyle(.orange) }
            HStack(spacing: 14) {
                List(samples, selection: $selected) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.entry.observation.frequencyLabel + " · " + item.verdict.rawValue).bold()
                        Text(item.label.isEmpty ? item.entry.title : item.label).lineLimit(1)
                        Text(SignalDiscovery.utc(item.entry.date)).font(.caption).foregroundStyle(.secondary)
                    }.tag(item.id)
                }.frame(width: 274)
                if let item = samples.first(where: { $0.id == selected }) ?? samples.first {
                    TrainingReview(store: store, sample: item) {
                        Task { await refresh() }
                    }.id(item.id)
                } else {
                    ContentUnavailableView("No matching samples", systemImage: "waveform",
                        description: Text("Enable collection and leave Detect Signals running on a live SDR."))
                }
            }
        }.frame(width: 790, height: 555).padding(18)
            .task(id: collector.saved) { await refresh() }
    }
}

private struct TrainingReview: View {
    let store: TrainingStore
    @State var sample: TrainingSample
    let refresh: () -> Void
    @State private var rows = [[Float]]()
    @State private var sound: NSSound?
    @State private var message = ""
    @State private var deleting = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                Text(sample.description).font(.callout)
                if !rows.isEmpty { WaterfallView(rows: rows, historyDepth: rows.count).frame(height: 74) }
                HStack {
                    if let sound {
                        Button("Play audio") { sound.stop(); sound.play() }
                    }
                    if sample.iqBytes > 0 { Text("\(sample.iqBytes) bytes I/Q · \(sample.rate) S/s").font(.caption) }
                    Button("Files") { NSWorkspace.shared.open(store.folder(sample.id)) }
                }
                Text("Suggestion when captured · " + sample.entry.title).font(.callout).foregroundStyle(.secondary)
                Picker("Decision", selection: $sample.verdict) {
                    ForEach(TrainingSample.Verdict.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                TextField("Classification to confirm or reject", text: $sample.label).textFieldStyle(.roundedBorder)
                TextField("Review notes", text: $sample.notes).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Delete…", role: .destructive) { deleting = true }
                    Spacer()
                    Button("Save review") {
                        Task {
                            do { try await store.review(sample); message = "Review saved"; refresh() }
                            catch { message = error.localizedDescription }
                        }
                    }
                }
                if !message.isEmpty { Text(message).font(.callout) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            do {
                let media = try await store.media(sample.id)
                rows = media.rows
                sound = media.audio.flatMap { NSSound(data: $0) }
            } catch { message = error.localizedDescription }
        }
        .onDisappear { sound?.stop() }
        .alert("Delete this training sample and its media?", isPresented: $deleting) {
            Button("Delete", role: .destructive) {
                Task {
                    do { try await store.remove(sample.id); refresh() }
                    catch { message = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
