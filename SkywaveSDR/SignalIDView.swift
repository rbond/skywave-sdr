import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

@MainActor
final class SignalIDBrowser: ObservableObject {
    enum Section: String, CaseIterable {
        case all = "All signals", unidentified = "Unidentified", matches = "Possible matches"
        case favorites = "Favorites", recent = "Recently viewed"

        var symbol: String {
            switch self {
            case .all: "books.vertical"
            case .unidentified: "questionmark.circle"
            case .matches: "waveform.badge.magnifyingglass"
            case .favorites: "star"
            case .recent: "clock.arrow.circlepath"
            }
        }

        var helpTopic: SkywaveHelpTopic {
            switch self {
            case .all: .idLibrary
            case .unidentified: .idUnidentified
            case .matches: .idMatches
            case .favorites: .idFavorites
            case .recent: .idRecent
            }
        }
    }
    @Published var section = Section.all
    @Published var category = ""
    @Published var modulation = ""
    @Published var search = ""
    @Published var width = ""
    @Published var selected: String?
    @Published private(set) var catalog: SignalCatalog?
    @Published private(set) var refreshing = false
    @Published private(set) var error = ""
    @Published private(set) var inventory = SignalMediaInventory()
    @Published private(set) var mediaRevision = 0
    @Published private(set) var updatingOffline = false
    @Published private(set) var favorites: Set<String>
    @Published private(set) var recent: [String]
    @Published var images: [String: URL] = [:]
    @Published var sounds: [String: URL] = [:]
    @Published var failures: [String: String] = [:]
    @Published var loading = Set<String>()
    @Published var playback: String?
    private var player: AVAudioPlayer?
    private let previews = NSCache<NSURL, NSImage>()
    func preview(_ url: URL) -> NSImage? {
        if let existing = previews.object(forKey: url as NSURL) { return existing }
        guard let image = NSImage(contentsOf: url) else { return nil }
        previews.countLimit = 24
        previews.setObject(image, forKey: url as NSURL)
        return image
    }
    private var playbackTimer: Task<Void, Never>?
    var signals: [SignalReference] { catalog?.signals ?? [] }
    let storage: SignalLibrary
    private let preferences: UserDefaults

    init(storage: SignalLibrary = .shared, preferences: UserDefaults = .standard) {
        self.storage = storage
        self.preferences = preferences
        favorites = Set(preferences.stringArray(forKey: "SignalID.favorites") ?? [])
        recent = preferences.stringArray(forKey: "SignalID.recent") ?? []
    }

    func refresh(initial: Bool) async {
        guard !refreshing, !updatingOffline else { return }
        refreshing = true
        error = ""
        defer { refreshing = false }
        if initial { catalog = await storage.load() }
        if !initial || catalog?.includesUnidentified != true {
            do { catalog = try await storage.update() }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        await reloadFiles()
    }

    func beginOffline(_ next: SignalCatalog) async throws {
        updatingOffline = true
        error = ""
        catalog = try await storage.install(next)
    }

    func completeOffline() async {
        previews.removeAllObjects()
        await reloadFiles()
        updatingOffline = false
    }

    func saved(_ file: SignalOfflinePlan.File, at url: URL) {
        previews.removeObject(forKey: url as NSURL)
        if signals.contains(where: { $0.picture == file.name }) { images[file.name] = url }
        else { sounds[file.name] = url }
        failures[file.name] = nil
    }

    private func reloadFiles() async {
        if let selected, !signals.contains(where: { $0.id == selected }) { self.selected = nil }
        let local = await storage.inventory(catalog?.mediaNames ?? [])
        inventory = local
        let pictures = Set(signals.compactMap(\.picture))
        images = local.files.filter { pictures.contains($0.key) }
        sounds = local.files.filter { !pictures.contains($0.key) }
        failures = failures.filter { local.files[$0.key] == nil }
        mediaRevision += 1
    }

    func reset(_ section: Section) {
        self.section = section
        search = ""; category = ""; modulation = ""; width = ""
        selected = nil
    }

    func toggle(_ id: String) {
        if !favorites.insert(id).inserted { favorites.remove(id) }
        preferences.set(Array(favorites), forKey: "SignalID.favorites")
    }

    func view(_ id: String) {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        recent = Array(recent.prefix(30))
        preferences.set(recent, forKey: "SignalID.recent")
    }

    func media(_ entry: SignalReference, image: Bool) async {
        guard !updatingOffline, let name = image ? entry.picture : entry.audio, images[name] == nil,
              sounds[name] == nil, loading.insert(name).inserted else { return }
        failures[name] = nil
        defer { loading.remove(name) }
        do {
            let url = try await storage.media(name)
            if image { images[name] = url } else { sounds[name] = url }
            inventory = await storage.inventory(catalog?.mediaNames ?? [])
            mediaRevision += 1
        } catch {
            if !Task.isCancelled { failures[name] = error.localizedDescription }
        }
    }

    func stop() {
        playbackTimer?.cancel()
        player?.stop()
        player = nil
        playback = nil
    }

    func play(_ key: String, data: Data? = nil, url: URL? = nil) {
        let current = playback
        stop()
        guard current != key else { return }
        do {
            if let data { player = try AVAudioPlayer(data: data) }
            else if let url { player = try AVAudioPlayer(contentsOf: url) }
            player?.volume = 0.45
            guard player?.play() == true else { throw SignalLibraryError.media }
            playback = key
            playbackTimer = Task { [weak self] in
                while !Task.isCancelled, self?.player?.isPlaying == true {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if !Task.isCancelled { self?.stop() }
            }
        } catch { self.error = error.localizedDescription }
    }
}

struct SignalIDView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @StateObject private var library: SignalIDBrowser
    @ObservedObject private var desk: SignalIDDesk
    @State private var zoom = 1.0
    @State private var showingOffline = false
    @StateObject private var offline = SignalOfflineManager()
    @StateObject private var journal: SignalJournal
    @State private var showingJournal = false
    @State private var journalSelection: UUID?
    @State private var focusSignal = true
    @State private var draft: SignalJournalDraft?
    @State private var recording: SignalRecordingRequest?
    @State private var schedule: ShortwaveSchedule?
    @Environment(\.openWindow) private var openWindow

    @StateObject private var matcher: SignalMatcher
    @State private var showIndex = false
    @State private var showAllMatches = false
    private typealias Candidate = SignalCandidate

    init(session: RadioSession, desk: SignalIDDesk? = nil, storage: SignalLibrary = .shared,
         journalStore: SignalJournalStore = .shared, cache: URL = SignalPrintIndex.cacheFolder,
         preferences: UserDefaults = .standard) {
        self.session = session
        self.desk = desk ?? .shared
        _library = StateObject(wrappedValue: SignalIDBrowser(storage: storage, preferences: preferences))
        _journal = StateObject(wrappedValue: SignalJournal(store: journalStore))
        _matcher = StateObject(wrappedValue: SignalMatcher(cache: cache))
    }

    private var comparisonID: String {
        "\(desk.observation?.id.uuidString ?? "")-\(matcher.revision)-\(busy)"
    }

    private func ranked(_ target: SignalObservation) -> [Candidate] {
        SignalCandidate.ranked(library.signals, target: target, measurements: desk.measurements,
                               similarities: matcher.scores(for: target))
    }

    private var results: [Candidate] {
        if library.section == .matches, let observation = desk.observation {
            let candidates = ranked(observation).filter { accepts($0.entry) }
            return showAllMatches ? candidates : Array(candidates.prefix(5))
        }
        var rows: [Candidate] = []
        for entry in library.signals {
            guard accepts(entry) else { continue }
            switch library.section {
            case .unidentified: if !entry.unidentified { continue }
            case .matches: continue
            case .favorites: if !library.favorites.contains(entry.id) { continue }
            case .recent: if !library.recent.contains(entry.id) { continue }
            case .all: break
            }
            rows.append(Candidate(entry: entry, score: 0, reasons: []))
        }
        if library.section == .recent {
            rows.sort { (library.recent.firstIndex(of: $0.id) ?? 30) < (library.recent.firstIndex(of: $1.id) ?? 30) }
        }
        return rows
    }

    private func accepts(_ entry: SignalReference) -> Bool {
        guard library.category.isEmpty || entry.categories.contains(library.category),
              library.modulation.isEmpty || entry.modulations.contains(library.modulation),
              entry.matches(library.search) else { return false }
        if let width = Double(library.width), width > 0 {
            return entry.widths.contains { abs($0 - width) <= width * 0.2 }
        }
        return true
    }

    var body: some View {
        let candidates = results
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                ScrollView { filters(hasResults: !candidates.isEmpty) }
                    .frame(minWidth: 165, idealWidth: 182, maxWidth: 235)
                    .background(studio ? StudioDeskColors.rail : Color.clear)
                list(candidates).frame(minWidth: 215, idealWidth: 275, maxWidth: 370)
                    .background(studio ? StudioDeskColors.surface : Color.clear)
                inspector(candidates).frame(minWidth: 495, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 925, minHeight: 590)
        .task { await library.refresh(initial: true) }
        .task { await journal.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .huntSaved)) { _ in
            Task { await journal.refresh() }
        }
        .onChange(of: library.mediaRevision) { _, _ in
            if !matcher.paused { matcher.update(library) }
        }
        .task(id: comparisonID) { await matcher.compare(desk) }
        .task(id: desk.observation?.id) {
            if let target = desk.observation, (1.7e6...30e6).contains(target.frequency) {
                let saved = await ShortwaveSchedule.cached()
                if !Task.isCancelled { schedule = saved }
            }
        }
        .sheet(isPresented: $showingJournal) { SignalJournalView(journal: journal, desk: desk, selected: journalSelection) }
        .sheet(item: $draft) { SignalDiscoveryEditor(journal: journal, draft: $0) }
        .sheet(item: $recording) { SignalRecordingView(request: $0, desk: desk) }
        .sheet(isPresented: $showingOffline) { SignalOfflineView(browser: library, manager: offline) }
        .onChange(of: desk.observation?.id, initial: true) { _, value in
            library.stop()
            if value != nil { library.reset(.matches) }
            else if library.section == .matches { library.reset(.all) }
            showAllMatches = false
        }
        .onChange(of: library.selected) { _, id in
            library.stop()
            zoom = 1
            if let id { library.view(id) }
        }
        .onDisappear { desk.clear(); library.stop(); offline.cancel(); matcher.stop() }
        .studioToolWindow()
    }

    private var busy: Bool { desk.loading || desk.analyzing || desk.finishing }

    private var sourceHelp: String? {
        if desk.loading { return "Skywave is reading the recording. Wait for the audio waterfall before choosing another source." }
        if desk.analyzing { return "Keep the dial and mode steady. Choose Stop & Compare to finish early and keep the measurements." }
        if desk.finishing { return "Skywave is finishing the sample. Save Discovery becomes available after comparison." }
        if let target = desk.observation { return observationHelp(target) }
        if !desk.notice.isEmpty { return desk.notice }
        let snapshot = session.radio.snapshot()
        if session.listeningBusy || !snapshot.receiving || snapshot.replaying {
            return "For live analysis, start ordinary SDR listening in Receiver Desk. You can load a recording, open the Journal or browse saved references without a live receiver."
        }
        return "Choose Use Current Dial to inspect the tuned frequency. To inspect a different trace, right-click it in Receiver Desk and choose Identify Signal Here."
    }

    private func observationHelp(_ target: SignalObservation) -> String? {
        if desk.analyzing { return "Sampling live RF. Changing the receiver or dial interrupts analysis. Stop & Compare keeps the sample so far." }
        if desk.finishing || matcher.comparing { return "Wait for the comparison to finish before saving a new discovery." }
        if desk.measurements.clipped { return "The signal reaches a display edge. Skywave can’t estimate the occupied width or center reliably. Try a sample with the whole signal in view." }
        if target.savedID != nil { return "This is a saved observation. The current library may suggest different matches from those in the Journal." }
        if target.recording != nil { return "You’re comparing decoded audio. Its peaks and width describe what you hear. The recording cannot recover the original radio bandwidth." }
        if target.frozen { return "This is history. You can compare the saved trace or choose Use Current Dial for a new live sample." }
        if abs(target.offset) >= 1 { return "This trace is away from the dial. You can analyze RF here. For audio, tune the receiver first and choose Use Current Dial." }
        if desk.measurements.waterfallBinHz != nil { return "These measurements come from the waterfall. Choose Analyze 45 s while the signal is live for finer detail." }
        return nil
    }

    private var sourceTitle: String {
        if desk.loading { return "Loading audio" }
        if desk.analyzing { return "Sampling RF" }
        if desk.finishing || matcher.comparing { return "Comparing signals" }
        guard let target = desk.observation else { return "Reference library" }
        if target.savedID != nil { return "Saved discovery" }
        if target.recording != nil { return "Recorded audio" }
        return target.frozen ? "Frozen history" : "Receiver Desk"
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                if studio {
                    StudioToolHeading(title: "Signal ID", symbol: "waveform", subtitle: sourceTitle)
                } else {
                    Label("Signal ID", systemImage: "waveform").font(.title2.bold())
                }
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Use Current Dial", systemImage: "antenna.radiowaves.left.and.right") {
                    desk.useDial(session)
                }.disabled(busy)
                Button("Load Recording…", systemImage: "waveform.badge.plus") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.audio]
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let file = panel.url {
                        library.stop()
                        recording = SignalRecordingRequest(url: file, reference: nil)
                    }
                }.disabled(busy)
                Button("Journal (\(journal.entries.count))", systemImage: "book.closed") {
                    library.stop()
                    journalSelection = nil
                    showingJournal = true
                }.disabled(busy)
                SkywaveHelpButton(.signalID, status: sourceHelp)
            }
            if let target = desk.observation {
                HStack(spacing: 10) {
                    if studio {
                        Text(target.frequencyLabel).font(.title3.bold().monospacedDigit())
                            .foregroundStyle(StudioDeskColors.highlight)
                    } else {
                        Text(target.frequencyLabel).monospacedDigit().bold()
                    }
                    if let recording = target.recording {
                        Text(recording.mode.isEmpty ? "Audio" : recording.mode)
                        Text(recording.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    } else {
                        Text(target.snapshot.mode.rawValue).foregroundStyle(.secondary)
                        if target.frozen { Text("Frozen").foregroundStyle(.orange) }
                        if abs(target.offset) > 1 { Text("Dial " + SignalReference.hz(target.dial)).font(.caption) }
                    }
                    Spacer()
                    if desk.analyzing {
                        Button("Stop & Compare") { desk.finish() }.buttonStyle(.borderedProminent)
                    } else if target.live {
                        Button("Analyze 45 s") {
                            library.stop()
                            library.reset(.matches)
                            desk.start(session)
                        }.buttonStyle(.borderedProminent).disabled(busy)
                    }
                    if let id = target.savedID, let entry = journal.entries.first(where: { $0.id == id }) {
                        Button("Edit Discovery…") { draft = SignalJournalDraft(entry: entry, media: nil) }
                    } else {
                        Button("Save Discovery…", systemImage: "bookmark") { saveDiscovery(target) }
                            .disabled(busy || matcher.comparing)
                    }
                    Button("Clear") { desk.clear() }
                    SkywaveHelpButton(.idAnalysis, status: observationHelp(target), compact: true)
                }
            }
            if desk.loading { Text("Analyzing recording…").foregroundStyle(.secondary) }
            if !desk.notice.isEmpty { Text(desk.notice).font(.callout).foregroundStyle(.secondary).lineLimit(3) }
            if desk.analyzing || desk.measurements.seconds > 0 || desk.measurements.waterfallBinHz != nil { measurements }
        }
        .padding(.horizontal, 14).padding(.vertical, studio ? 10 : 14)
        .background(studio ? StudioDeskColors.surface : Color.clear)
    }

    private func saveDiscovery(_ target: SignalObservation) {
        library.stop()
        let m = desk.measurements
        let hz = target.matchingFrequency(m)
        var suggested = [String]()
        if (1.7e6...30e6).contains(hz), let time = target.scheduleTime {
            suggested = (schedule?.matches(hz: hz, time: time) ?? []).prefix(3).map {
                [$0.broadcaster, $0.site, $0.timeLabel].filter { !$0.isEmpty }.joined(separator: " · ")
            }
        }
        suggested += ranked(target).prefix(5).map {
            "\($0.entry.name) · \($0.score)/100 · \($0.reasons.joined(separator: ", "))"
        }
        let entry = SignalDiscovery(target: target, measurements: m, filter: target.filter, suggestions: suggested)
        draft = SignalJournalDraft(entry: entry, media: SignalDiscoveryMedia(target: target, measurements: m, clip: desk.clip))
    }

    private var measurements: some View {
        let m = desk.measurements
        return HStack(spacing: 18) {
            metric(m.waterfallBinHz == nil ? "Sampled" : "Observed", m.seconds, "s")
            metric(m.waterfallBinHz != nil ? "Est. width" : (desk.observation?.recording == nil ? "99% RF width" : "99% audio width"), m.width, "Hz")
            metric(desk.observation?.recording == nil ? "Peak offset" : "Audio peak", m.peakOffset, "Hz")
            metric("Peak / noise", m.margin, "dB")
            metric("Peak spacing", m.toneSpacing, "Hz")
            metric("Last burst", m.burst, "s")
            metric("Repeat", m.period, "s")
            if m.dropped > 0 { Text("Sample gaps").foregroundStyle(.orange) }
        }.font(.caption)
            .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, studio ? 10 : 0).padding(.vertical, studio ? 6 : 0)
            .background(studio ? StudioDeskColors.rail : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }

    private func metric(_ label: String, _ number: Double?, _ unit: String) -> some View {
        VStack(alignment: .leading) {
            Text(label).foregroundStyle(.secondary)
            Text(number.map { String(format: "%.1f %@", $0, unit) } ?? "—").monospacedDigit().bold()
        }
    }

    private func libraryHelp(hasResults: Bool) -> String? {
        if library.signals.isEmpty {
            return library.refreshing ? "Skywave is loading the catalog." : "Connect to the internet and choose Update Library to save the catalog on this Mac."
        }
        if library.section == .matches && (busy || matcher.comparing) {
            return "Suggestions may change while Skywave measures and compares this signal."
        }
        if library.section == .favorites && library.favorites.isEmpty { return "Choose an entry in All signals and click its star to add your first favorite." }
        if library.section == .recent && library.recent.isEmpty { return "Select a reference in All signals to start your history." }
        if !hasResults {
            if !library.search.isEmpty || !library.category.isEmpty || !library.modulation.isEmpty || !library.width.isEmpty {
                return "No entries fit the current search and filters. Reset Filters clears both and keeps this section open."
            }
            if library.section == .matches { return "There’s too little evidence to rank a candidate. Open All signals to compare by hand or try a clearer sample." }
            return "This section has no entries in the local catalog. Try All signals or update the library when online."
        }
        if library.section == .matches && !showAllMatches { return "The list shows up to five suggestions. Choose Show all to see additional candidates." }
        return nil
    }

    private func filters(hasResults: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Library").font(.headline)
                Spacer()
                SkywaveHelpButton(library.section.helpTopic, status: libraryHelp(hasResults: hasResults))
            }
            ForEach(SignalIDBrowser.Section.allCases, id: \.self) { section in
                Button {
                    library.reset(section)
                } label: {
                    if studio {
                        let selected = library.section == section
                        HStack(spacing: 7) {
                            Image(systemName: section.symbol).frame(width: 16).accessibilityHidden(true)
                            Text(section.rawValue).lineLimit(2)
                        }
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? StudioDeskColors.highlight : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(7)
                        .background(selected ? StudioDeskColors.accent.opacity(0.14) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    } else {
                        Text(section.rawValue).frame(maxWidth: .infinity, alignment: .leading).padding(6)
                            .background(library.section == section ? Color.accentColor.opacity(0.18) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                    }
                }.buttonStyle(.plain).disabled(section == .matches && desk.observation == nil)
            }
            Divider()
            Text("Band or category").font(.caption).foregroundStyle(.secondary)
            Picker("Category", selection: $library.category) {
                Text("Any category").tag("")
                ForEach(Set(library.signals.flatMap(\.categories)).sorted(), id: \.self) { Text($0).tag($0) }
            }.labelsHidden()
            Text("Modulation").font(.caption).foregroundStyle(.secondary)
            Picker("Modulation", selection: $library.modulation) {
                Text("Any modulation").tag("")
                ForEach(Set(library.signals.flatMap(\.modulations)).sorted(), id: \.self) { Text($0).tag($0) }
            }.labelsHidden()
            Text("Bandwidth ±20%").font(.caption).foregroundStyle(.secondary)
            TextField("Hz", text: $library.width)
            Button("Reset Filters") { library.reset(library.section) }
            Spacer()
            Link("Signal Identification Wiki", destination: URL(string: "https://www.sigidwiki.com/wiki/Signal_Identification_Guide")!)
                .font(.caption)
        }.padding(12).background(.quaternary.opacity(studio ? 0 : 0.25))
    }

    private func list(_ candidates: [Candidate]) -> some View {
        VStack(spacing: 6) {
            if studio {
                HStack {
                    Text(library.section.rawValue).font(.headline)
                    Spacer()
                    Text(candidates.count, format: .number).font(.callout.bold().monospacedDigit())
                        .foregroundStyle(StudioDeskColors.highlight)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(StudioDeskColors.accent.opacity(0.12), in: Capsule())
                        .accessibilityLabel("\(candidates.count) results")
                }.padding(.horizontal, 12).padding(.top, 12)
            }
            TextField("Search name or MHz", text: $library.search).textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10).padding(.vertical, studio ? 3 : 10)
            if library.section == .matches {
                HStack {
                    Text(showAllMatches ? "All suggestions" : "Top five").bold()
                    Spacer()
                    if matcher.comparing { ProgressView().controlSize(.small) }
                    Button(showAllMatches ? "Top five" : "Show all") { showAllMatches.toggle() }
                        .controlSize(.small)
                }.padding(.horizontal, 10)
            }
            List(candidates, selection: $library.selected) { item in
                HStack {
                    if let name = item.entry.picture, let file = library.images[name], let image = library.preview(file) {
                        Image(nsImage: image).resizable().scaledToFill().frame(width: 42, height: 42).clipped().cornerRadius(4)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.entry.name).fontWeight(.medium).lineLimit(2)
                        Text((item.entry.modes + item.entry.modulations).joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if !item.reasons.isEmpty {
                            Text("\(item.strength) · \(item.score)/100").font(.caption.bold())
                            Text(item.reasons.joined(separator: " · ")).font(.caption).lineLimit(3)
                        }
                    }
                    if library.favorites.contains(item.id) { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                    if item.entry.unidentified {
                        Image(systemName: "questionmark.circle").foregroundStyle(.orange)
                            .help("Unidentified report").accessibilityLabel("Unidentified report")
                    }
                }.padding(.vertical, studio ? 6 : 3).tag(item.id)
            }.listStyle(.inset).scrollContentBackground(studio ? .hidden : .automatic)
            if !studio {
                Text(candidates.count == 1 ? "1 result" : "\(candidates.count) results")
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 7)
            }
        }
    }

    private func inspector(_ candidates: [Candidate]) -> some View {
        let chosen = candidates.first { $0.id == library.selected }
        let displayed = chosen ?? (library.section == .matches ? candidates.first : nil)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let target = desk.observation { captureSummary(target) }
                if let item = displayed {
                    title(item)
                    actions(item.entry)
                    comparison(item.entry).studioToolPanel(studio)
                    Divider()
                    if !item.entry.details.isEmpty { Text(item.entry.details).textSelection(.enabled) }
                    attributes(item.entry)
                } else {
                    if let target = desk.observation { capturePlot(target, width: 410) }
                    if library.refreshing && library.signals.isEmpty {
                        ProgressView("Downloading signal library…")
                    } else if candidates.isEmpty {
                        ContentUnavailableView("No library matches", systemImage: "waveform", description:
                            Text(library.signals.isEmpty ? "Connect to the internet and update the library." :
                                "Clear filters or browse All signals to compare by hand. Audio alone may be inconclusive."))
                    } else {
                        ContentUnavailableView("Choose a signal", systemImage: "waveform",
                            description: Text("Compare a reference with a recording or the current dial."))
                    }
                }
            }.padding(studio ? 12 : 16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: displayed?.id) {
            if let item = displayed, chosen != nil || library.section != .matches {
                await library.media(item.entry, image: true)
            }
        }
    }

    @ViewBuilder private func captureSummary(_ target: SignalObservation) -> some View {
        let m = desk.measurements
        let hz = target.matchingFrequency(m)
        if let saved = journal.entries.first(where: { $0.id == target.savedID }) {
            Text(saved.title + " · " + saved.status.rawValue).font(.headline)
            if !saved.notes.isEmpty { Text(saved.notes).textSelection(.enabled) }
        }
        if let previous = journal.entries.first(where: { $0.resembles(target, m) }) {
            Button("Similar discovery · " + previous.title) {
                library.stop()
                journalSelection = previous.id
                showingJournal = true
            }
                .disabled(busy).lineLimit(1)
        }
        if m.clipped {
            Label("Signal reaches a display edge. Width and centering are unavailable.", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange)
        } else if let low = m.lowEdge, let high = m.highEdge {
            HStack {
                if target.recording != nil {
                    Text(String(format: "Audio edges · %.1f – %.1f Hz", low, high))
                } else {
                    Text("RF edges · \(SignalReference.hz((target.frequency + low).rounded())) – \(SignalReference.hz((target.frequency + high).rounded()))")
                }
            }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        if let center = m.centerOffset, target.recording == nil, target.snapshot.mode.sideband == nil {
            HStack {
                Text("Estimated center").bold()
                Text(SignalReference.hz((target.frequency + center).rounded())).monospacedDigit()
                Spacer()
                if let frequency = UInt32(exactly: hz), abs(hz - target.frequency - center) <= 0.5 {
                    let mode = target.snapshot.mode
                    Button("Center Dial") { session.listen(frequency, mode: mode) }
                        .disabled(busy || session.listeningBusy || session.listeningReceiver == nil ||
                                  session.receptionIssue(frequency, mode: mode) != nil)
                        .help("Tune the estimated center without changing the channel filter.")
                }
            }
        }
        if (1.7e6...30e6).contains(hz), let time = target.scheduleTime {
            SignalStationView(session: session, schedule: schedule, frequency: hz, time: time, busy: busy) {
                schedule = $0
            }.id(target.id)
        }
    }

    private func capturePlot(_ target: SignalObservation, width: CGFloat) -> some View {
        let m = desk.measurements
        let range = m.focusedRange
        let focused = focusSignal && !desk.analyzing && range != nil
        let lower = m.rows.isEmpty ? target.span.lowerBound : (focused ? range!.lowerBound : m.lower)
        let upper = m.rows.isEmpty ? target.span.upperBound : (focused ? range!.upperBound : m.upper)
        let fraction = max(1, m.upper - m.lower)
        let crop = m.rows.isEmpty ? target.normalized : ((lower - m.lower) / fraction)...((upper - m.lower) / fraction)
        let audio = target.recording != nil
        let rows = m.rows.isEmpty ? target.rows : m.rows
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(audio ? "Recorded audio" : m.waterfallBinHz != nil ? "Detected trace" : m.seconds == 0 ? "Desk snapshot" : "Sampled RF").font(.headline)
                if range != nil && !desk.analyzing {
                    Button(focusSignal ? "Full span" : "Focus") { focusSignal.toggle() }.controlSize(.small)
                }
            }
            Text(String(format: "%+.0f … %+.0f Hz", lower, upper))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if !rows.isEmpty {
                ScrollView([.horizontal, .vertical]) {
                    WaterfallView(rows: rows, historyDepth: rows.count, horizontalRange: crop)
                        .frame(width: width * zoom, height: 180 * zoom)
                        .overlay {
                            if let low = m.lowEdge, let high = m.highEdge, upper > lower {
                                Canvas { context, size in
                                    let marker = target.snapshot.mode.sideband == nil ? m.centerOffset : nil
                                    for value in [low, high, marker].compactMap({ $0 }) {
                                        let x = size.width * (value - lower) / (upper - lower)
                                        var line = Path()
                                        line.move(to: CGPoint(x: x, y: 0))
                                        line.addLine(to: CGPoint(x: x, y: size.height))
                                        context.stroke(line, with: .color(value == m.centerOffset ? .yellow : .cyan),
                                                       style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                                    }
                                }.allowsHitTesting(false)
                            }
                        }
                }.frame(height: 186)
            } else if target.live {
                Text("Analyze to capture RF.").padding()
            } else { Text("No waterfall saved.").foregroundStyle(.secondary) }
            if let clip = desk.clip {
                Button(library.playback == "desk" ? "Stop capture audio" : "Play capture") {
                    library.play("desk", data: clip)
                }
            } else {
                Text(target.live ? "Audio is captured at the dial only." : "No audio saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ item: Candidate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.entry.name).font(.title2.bold())
                Spacer()
                Button { library.toggle(item.id) } label: {
                    Image(systemName: library.favorites.contains(item.id) ? "star.fill" : "star")
                }.help("Toggle favorite")
                Link("Wiki ↗", destination: item.entry.source)
            }
            HStack(spacing: 6) {
                let entry = item.entry
                badge(entry.activityLabel, entry.activityLabel == "Active" ? .green : .secondary)
                if entry.unidentified { badge("Unidentified", .orange) }
                if entry.modes.isEmpty {
                    badge("Mode unknown", .secondary)
                } else if !entry.supportedAudioMode {
                    badge("Unsupported mode · " + entry.modes.joined(separator: ", "), .orange)
                }
                if let name = entry.audio { badge(library.sounds[name] == nil ? "Audio listed" : "Audio offline", .blue) }
            }.lineLimit(2)
            if !item.reasons.isEmpty {
                Text("\(item.strength) evidence · \(item.score)/100").font(.callout.bold())
                    .help("Relative evidence score. This is not a probability.")
                Text(item.reasons.joined(separator: " · ")).foregroundStyle(.secondary)
            }
            if item.entry.unidentified {
                Label("Unidentified report • The signal type is still unknown.", systemImage: "questionmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }

    private func comparison(_ entry: SignalReference) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                if let target = desk.observation {
                    capturePlot(target, width: 220)
                }
                VStack(alignment: .leading) {
                    Text("Wiki reference").font(.headline)
                    if desk.observation != nil {
                        Text(entry.widths.isEmpty ? "Width unavailable" : entry.widths.map(SignalReference.hz).joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let name = entry.picture, let file = library.images[name], let image = library.preview(file) {
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: image).resizable().scaledToFit()
                                .frame(width: (desk.observation == nil ? 410 : 220) * zoom, height: 180 * zoom)
                        }.frame(height: 186)
                    } else { mediaButton(entry, image: true).frame(height: 186) }
                    mediaButton(entry, image: false)
                }.frame(maxWidth: .infinity)
            }
            HStack {
                Image(systemName: "magnifyingglass")
                Slider(value: $zoom, in: 1...5).frame(maxWidth: 155)
                Button("Fit") { zoom = 1 }
                Text("Independent scales").foregroundStyle(.secondary).font(.caption)
            }
            if desk.observation != nil {
                Toggle("Mute live Desk audio", isOn: $session.muted).toggleStyle(.checkbox)
            }
        }
    }

    @ViewBuilder private func mediaButton(_ entry: SignalReference, image: Bool) -> some View {
        if let name = image ? entry.picture : entry.audio {
            if library.loading.contains(name) { ProgressView().controlSize(.small) }
            else if !image, let url = library.sounds[name] {
                Button(library.playback == name ? "Stop reference" : "Play reference") { library.play(name, url: url) }
                Button("Analyze Sample…") {
                    library.stop()
                    recording = SignalRecordingRequest(url: url, reference: entry)
                }.disabled(busy)
                if url.pathExtension == "ogg" {
                    Button("Show Ogg file in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .help("Use an Ogg player if macOS can’t play this recording.")
                }
            } else if library.updatingOffline {
                Text("Waiting for offline download").font(.caption).foregroundStyle(.secondary)
            } else {
                if let failure = library.failures[name] { Text(failure).font(.caption).foregroundStyle(.secondary) }
                Button(image ? "Load image" : "Load sample") {
                    Task { await library.media(entry, image: image) }
                }
            }
        } else {
            Text(image ? "No reference image" : "No audio sample").foregroundStyle(.secondary)
        }
    }

    private func actions(_ entry: SignalReference) -> some View {
        SignalTuningView(session: session, entry: entry,
            observed: desk.observation?.matchingFrequency(desk.measurements) ?? 0,
            measured: desk.observation?.recording == nil ? desk.measurements.width : nil, busy: busy)
            .id(entry.id)
    }

    private func attributes(_ entry: SignalReference) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            attribute("Mode", entry.modes)
            attribute("Modulation", entry.modulations)
            attribute("Bandwidth", entry.widths.map(SignalReference.hz))
            attribute("Location", [entry.location])
            attribute("Autocorrelation", [entry.acf])
            attribute("Categories", entry.categories)
        }.textSelection(.enabled)
    }

    @ViewBuilder private func attribute(_ label: String, _ fields: [String]) -> some View {
        if !fields.joined().isEmpty {
            GridRow { Text(label).foregroundStyle(.secondary); Text(fields.joined(separator: ", ")) }
        }
    }

    private var footer: some View {
        HStack {
            if offline.busy || offline.phase == .paused {
                Text(offline.summary).lineLimit(1)
            } else if !library.error.isEmpty { Text(library.error).foregroundStyle(.orange).lineLimit(2) }
            else if let catalog = library.catalog {
                let entries = catalog.signals.count == 1 ? "1 entry" : "\(catalog.signals.count) entries"
                let files = library.inventory.files.count == 1 ? "1 file" : "\(library.inventory.files.count) files"
                Text("\(entries) • \(catalog.unknownCount) unidentified • \(files) offline")
                    .help("Catalog updated \(catalog.updated.formatted())")
            }
            Spacer()
            Button {
                showIndex.toggle()
            } label: {
                Label(matcher.indexing ? "Indexing \(matcher.completed)/\(matcher.total)" :
                    "Fingerprints · \(matcher.index.audio.count) audio · \(matcher.index.images.count) images",
                    systemImage: "waveform.badge.magnifyingglass")
            }
            .popover(isPresented: $showIndex) {
                SignalIndexView(matcher: matcher, library: library)
            }
            if library.refreshing { ProgressView().controlSize(.small) }
            Button("Update Library") {
                offline.discardPlan()
                Task { await library.refresh(initial: false) }
            }
            .disabled(library.refreshing || offline.busy)
            Button(offline.buttonTitle) {
                library.stop()
                showingOffline = true
            }.disabled(library.refreshing || !library.loading.isEmpty)
        }.font(.caption).padding(10)
            .background(studio ? StudioDeskColors.surface : Color.clear)
    }
}
