import SwiftUI
import UniformTypeIdentifiers

@MainActor struct LiveStationSheet: View {
    enum Page: String, CaseIterable { case decoders = "Decoders", calendar = "Calendar", discoveries = "Discoveries", files = "Recordings" }
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var live: SkywaveLiveController
    @State private var slot: LiveSlot
    @State private var page = Page.decoders
    @State private var homeGrid = ""

    init(live: SkywaveLiveController) {
        self.live = live
        _slot = State(initialValue: live.selected[.rtl] == nil && live.selected[.rsp] != nil ? .rsp : .rtl)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading) {
                    Label("Station sharing", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
                    Text(live.destination.host).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Publish as", selection: $slot) {
                    ForEach(LiveSlot.allCases, id: \.self) { Text($0.title).tag($0) }
                }.fixedSize().disabled(live.contributions.posting)
            }
            Picker("Section", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().disabled(live.contributions.posting)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if page == .files {
                        LiveFileSharing(live: live, slot: slot).id(slot)
                    } else if let device = live.selected[slot] {
                        Text("Source · " + device.discoveryLabel).fontWeight(.medium)
                        switch page {
                        case .decoders: decoders
                        case .calendar: LiveCalendarSharing(live: live, device: device, slot: slot).id(slot)
                        case .discoveries: LiveDiscoverySharing(live: live, device: device, slot: slot).id(slot)
                        case .files: EmptyView()
                        }
                    } else {
                        Label("Choose a \(slot.title) receiver in Skywave Live settings first.", systemImage: "info.circle")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).padding(.trailing, 4)
            }
            Divider()
            if let message = live.contributions.message {
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if live.contributions.sharing {
                    Button("Stop Station Sharing", role: .destructive) { live.contributions.stopAll() }
                    Text("\(live.contributions.status.count) enabled").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 575, height: 580)
        .onChange(of: slot) { _, _ in homeGrid = "" }
    }

    private var decoders: some View {
        Group {
            Text("Start reception on the Mac. Enabled sources share observations whenever they run on this receiver. Viewers cannot control the radio.")
            ForEach([LiveModule.aircraft, .aprs, .digital], id: \.self) { module in
                let key = LiveModuleKey(slot: slot, module: module)
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(module.title).fontWeight(.semibold)
                            Spacer()
                            if let status = live.contributions.status[key] {
                                Text(status).foregroundStyle(.secondary)
                                Button("Stop") { live.contributions.stop(key) }
                            } else {
                                Button("Share") {
                                    live.contributions.start(.decoder(module, homeGrid: module == .digital ? homeGrid : nil),
                                                             slot: slot, live: live)
                                }.disabled(module == .digital && !homeGrid.isEmpty && LiveStationItem.locator(homeGrid) == nil)
                            }
                        }
                        switch module {
                        case .aircraft: Text("Live ADS-B positions, callsigns, altitude and motion.")
                        case .aprs: Text("Locally heard SDR positions, stations, weather and telemetry. Messages, raw packets and APRS-IS stay private.")
                        case .digital:
                            Text("FT8, FT4 and WSPR decodes, including text and station grids.")
                            if live.contributions.status[key] == nil {
                                TextField("Optional home grid to share (e.g. FN20)", text: $homeGrid)
                                if !homeGrid.isEmpty && LiveStationItem.locator(homeGrid) == nil {
                                    Text("Use a 4, 6 or 8 character Maidenhead grid.").foregroundStyle(.orange)
                                }
                            }
                        default: EmptyView()
                        }
                    }.font(.callout).padding(6)
                }
            }
        }
    }
}

@MainActor private struct LiveCalendarSharing: View {
    @ObservedObject var live: SkywaveLiveController
    let device: RadioDevice
    let slot: LiveSlot
    @State private var entries: [ActivityHistoryChannel] = []
    @State private var selected: Set<ActivityHistoryChannel> = []
    @State private var label = ""
    @State private var loading = true
    @State private var issue: String?
    private var key: LiveModuleKey { .init(slot: slot, module: .calendar) }

    var body: some View {
        if let status = live.contributions.status[key] {
            HStack {
                Text("Calendar · " + status)
                Spacer()
                Button("Stop calendar") { live.contributions.stop(key) }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("Choose up to six channels. Only the public label, frequency and hourly totals for the last 72 hours are shared. Channel numbers below distinguish private profiles.")
                TextField("Public profile label", text: $label)
                if loading { ProgressView().controlSize(.small) }
                else if let issue { Text(issue).foregroundStyle(.orange) }
                else if entries.isEmpty { Text("No activity recorded for this receiver.").foregroundStyle(.secondary) }
                ForEach(Array(entries.enumerated()), id: \.element) { index, entry in
                    Toggle(isOn: Binding(get: { selected.contains(entry) }, set: { flag in
                        if flag { selected.insert(entry) } else { selected.remove(entry) }
                    })) {
                        Text("#\(index + 1) · \(entry.frequency) Hz · \(entry.mode.rawValue) · \(entry.source.rawValue)")
                        if let setup = entry.setup { Text(setup.label).foregroundStyle(.secondary) }
                    }.disabled(!selected.contains(entry) && selected.count >= 6)
                }
                Button("Share selected hours") {
                    let records = entries.enumerated().compactMap { index, channel -> LiveCalendarSelection? in
                        guard selected.contains(channel) else { return nil }
                        return .init(channel: channel, publicLabel: "\(label) #\(index + 1)")
                    }
                    live.contributions.start(.calendar(records), slot: slot, live: live)
                }.buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty || !validStationLabel(label))
            }.task {
                loading = true
                issue = nil
                selected.removeAll()
                defer { loading = false }
                do {
                    let activity = try await live.session.channelActivity.entries()
                    let discovery = try await live.session.discoveryFleet.notebook.calendarEntries()
                    try Task.checkCancellation()
                    var seen = Set<ActivityHistoryChannel>()
                    let recent = Date().addingTimeInterval(-72 * 3600)
                    entries = (activity + discovery).filter { $0.lastChecked >= recent && $0.channel.deviceKey == device.discoveryKey }
                        .sorted { $0.lastChecked > $1.lastChecked }.map(\.channel).filter { seen.insert($0).inserted }
                } catch { issue = "Couldn’t read the Activity Calendar." }
            }
        }
    }
}

private func validStationLabel(_ label: String) -> Bool {
    !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && label.unicodeScalars.count <= 110
        && label.rangeOfCharacter(from: .controlCharacters) == nil
}

@MainActor private struct LiveDiscoverySharing: View {
    @ObservedObject var live: SkywaveLiveController
    let device: RadioDevice
    let slot: LiveSlot
    @State private var records: [SignalDiscovery] = []
    @State private var selected = Set<UUID>()
    @State private var classification: [UUID: String] = [:]
    @State private var clips: [UUID: String] = [:]
    @State private var iq: [UUID: String] = [:]
    @State private var loading = true
    @State private var issue: String?
    private var key: LiveModuleKey { .init(slot: slot, module: .discoveries) }

    var body: some View {
        if let status = live.contributions.status[key] {
            HStack {
                Text("Discoveries · " + status)
                Spacer()
                Button("Stop sharing discoveries") { live.contributions.stop(key) }
            }
        } else {
            Text("Select up to ten saved RF waterfalls for \(slot.title). Verify the original receiver. Authorized viewers see each time, frequency, classification and waterfall. Notes and training data stay private.")
            if loading { ProgressView().controlSize(.small) }
            else if let issue { Text(issue).foregroundStyle(.orange) }
            else if records.isEmpty { Text("No saved RF waterfalls available.").foregroundStyle(.secondary) }
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(records) { record in
                    Toggle(isOn: Binding(get: { selected.contains(record.id) }, set: { flag in
                        if flag {
                            selected.insert(record.id)
                            classification[record.id] = record.status.rawValue
                        } else { selected.remove(record.id) }
                    })) {
                        Text("\(Int(record.frequency.rounded())) Hz · \(SignalDiscovery.utc(record.date))")
                        Text(record.receiver).foregroundStyle(.secondary)
                    }.disabled(!selected.contains(record.id) && selected.count >= 10)
                    if selected.contains(record.id) {
                        if let dial = record.monitorFrequency, dial > 0, dial != UInt32(record.frequency.rounded()) {
                            Text("Also shares the monitored frequency of \(dial) Hz to link Activity Calendar.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        TextField("Public classification", text: Binding(get: { classification[record.id] ?? "" },
                                                                         set: { classification[record.id] = $0 }))
                        links("clips", for: record, selection: $clips)
                        links("iq", for: record, selection: $iq)
                    }
                }
            }
            Button("Share selected waterfalls") {
                let selectedRecords = records.filter { selected.contains($0.id) }.map {
                    LiveDiscoverySelection(entry: $0, classification: classification[$0.id] ?? "",
                                           clipId: clips[$0.id], iqId: iq[$0.id])
                }
                live.contributions.start(.discoveries(selectedRecords), slot: slot, live: live)
            }
            .buttonStyle(.borderedProminent)
            .disabled(selected.isEmpty || selected.contains { !validStationLabel(classification[$0] ?? "") })
            .task {
                loading = true
                selected.removeAll()
                defer { loading = false }
                do {
                    let saved = try await live.session.discoveryFleet.journal.list()
                    records = saved.records.filter {
                        $0.recording == nil && $0.frequency >= 1 && $0.frequency <= Double(UInt32.max)
                            && ($0.monitorReceiverID == nil || $0.monitorReceiverID == device.discoveryKey)
                    }
                } catch { issue = "Couldn’t read the Signal Journal." }
            }
        }
    }

    @ViewBuilder private func links(_ kind: String, for record: SignalDiscovery,
                                    selection: Binding<[UUID: String]>) -> some View {
        let files = live.contributions.receipts.filter { $0.metadata.receiver == slot.rawValue && $0.metadata.kind == kind }
        if !files.isEmpty {
            Picker(kind == "clips" ? "Link audio" : "Link I/Q", selection: Binding(get: {
                selection.wrappedValue[record.id] ?? ""
            }, set: { selection.wrappedValue[record.id] = $0.isEmpty ? nil : $0 })) {
                Text("None").tag("")
                ForEach(files) { Text($0.metadata.title).tag($0.id) }
            }
        }
    }
}

@MainActor private struct LiveFileSharing: View {
    @ObservedObject var live: SkywaveLiveController
    let slot: LiveSlot
    @State private var format = LiveRecording.Format.wav
    @State private var file: LiveRecording?
    @State private var filename = ""
    @State private var title = ""
    @State private var frequency = ""
    @State private var rate = ""
    @State private var date = Date.now
    @State private var ttl = 86400
    @State private var issue: String?
    @State private var loading = false
    @State private var confirm = false

    private var metadata: LiveRecordingMetadata? {
        guard let file, let frequency = UInt32(frequency), let rate = UInt32(rate) else { return nil }
        return try? file.metadata(slot: slot, title: title, frequency: frequency, rate: rate, date: date, ttl: ttl)
    }

    var body: some View {
        if live.contributions.posting {
            HStack {
                ProgressView().controlSize(.small)
                Text("Uploading selected recording…")
                Spacer()
                Button("Cancel upload") { live.contributions.cancelUpload() }
            }
        } else {
            Text("Upload one file of up to 32 MiB. Audio clips and I/Q downloads require separate website permissions. Files stay on the relay until deleted or expired, even after you stop sharing.")
            HStack {
                Picker("Format", selection: $format) {
                    ForEach(LiveRecording.Format.allCases, id: \.self) { Text($0.label).tag($0) }
                }.onChange(of: format) { _, _ in file = nil; issue = nil }
                Button("Choose file…") { choose() }
            }.disabled(loading)
            if let issue { Text(issue).foregroundStyle(.orange) }
            if let file {
                Label(filename, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("Public title")
                        TextField("Short title", text: $title)
                    }
                    GridRow {
                        Text("Center frequency")
                        TextField("Hz", text: $frequency)
                    }
                    GridRow {
                        Text("Sample rate")
                        TextField("Samples per second", text: $rate).disabled(file.wavRate != nil)
                    }
                    GridRow {
                        Text("Captured")
                        DatePicker("Captured", selection: $date, in: ...Date.now,
                                   displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                    }
                    GridRow {
                        Text("Expire after")
                        Picker("Expire after", selection: $ttl) {
                            Text("1 hour").tag(3600)
                            Text("1 day").tag(86400)
                            Text("7 days").tag(604800)
                        }.labelsHidden()
                    }
                }
                if let selection = metadata {
                    let bytes = ByteCountFormatter.string(fromByteCount: Int64(file.bytes.count), countStyle: .file)
                    Text("\(bytes) · \(selection.durationMs) ms · \(slot.title)").monospacedDigit()
                    if selection.kind == "iq" {
                        let span = Double(selection.sampleRate) / 2
                        let lower = Double(selection.frequency) - span, upper = Double(selection.frequency) + span
                        Text("I/Q includes every signal from \(lower.formatted()) to \(upper.formatted()) Hz. Downloaded copies cannot be recalled.")
                            .foregroundStyle(.orange)
                    }
                } else {
                    Text("Confirm the public title, capture date, frequency in Hz and sample rate.").foregroundStyle(.secondary)
                }
                Button("Review upload…") { confirm = true }.buttonStyle(.borderedProminent).disabled(metadata == nil)
                    .confirmationDialog("Upload this recording to \(live.destination.host)?", isPresented: $confirm,
                                        titleVisibility: .visible) {
                        Button("Upload to \(slot.title)") {
                            if let selection = metadata { live.contributions.share(file, metadata: selection, live: live) }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Authorized viewers can access “\(title)” until expiry or deletion. Previously saved copies remain with viewers.")
                    }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose a recording for Skywave Live"
        panel.allowedContentTypes = format == .wav ? [.wav] : [.data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = nil
        issue = nil
        loading = true
        Task {
            defer { loading = false }
            do {
                let recording = try await LiveRecording.read(url, as: format)
                filename = url.lastPathComponent
                title = ""
                frequency = ""
                rate = recording.wavRate.map(String.init) ?? ""
                date = min(Date.now, recording.captured)
                file = recording
            } catch { issue = (error as? LiveContributionError)?.localizedDescription ?? "Couldn’t open the selected file." }
        }
    }
}
