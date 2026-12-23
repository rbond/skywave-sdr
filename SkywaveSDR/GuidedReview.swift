import SwiftUI

/// Explanations and reference choices deliberately have no binding to the
/// review decision. A listener can explore every example without labeling it.
struct FamilyLesson: Identifiable {
    let id: String
    let title: String
    let look: String
    let listen: String

    static let all = [
        Self(id: "AM", title: "Amplitude modulation",
             look: "Look for a steady center line with matching activity on both sides. In a quiet passage, only the center line may be visible.",
             listen: "Try Shortwave AM for a broadcast. Clear speech or music helps. A shortwave frequency alone cannot tell you the modulation."),
        Self(id: "NFM", title: "Narrow FM",
             look: "A thin band can widen and move with speech. Many two-way radios appear in short bursts with gaps between speakers.",
             listen: "Try a narrow FM voice mode for this band. Listen for clear speech. A sustained transmission could also be a weather broadcast."),
        Self(id: "WFM", title: "Wide FM",
             look: "Look for a broad, often continuous band. Check the frequency scale. A zoomed-in narrow signal can fill the screen too.",
             listen: "On the FM broadcast band, try Broadcast FM. Music and station announcements can help confirm the channel."),
        Self(id: "SSB", title: "Single sideband",
             look: "Speech often looks like uneven streaks on one side of the tuning point, with gaps between words and no steady center line.",
             listen: "Try USB and LSB. The right sideband and a small tuning adjustment can make speech sound natural. Both use the SSB label."),
        Self(id: "FSK", title: "Frequency shift keying",
             look: "For this model, look for two parallel lines that brighten in turn as the transmitter switches frequencies.",
             listen: "Listen for a repeated shift between two pitches. Two simultaneous carriers or a digital buzz alone do not establish two-tone FSK."),
        Self(id: "Carrier", title: "Unmodulated carrier",
             look: "Look for a single steady, narrow line without visible sidebands. A weak broadcast can look the same if its audio is below the noise.",
             listen: "A carrier can sound silent in AM or like a steady tone in SSB. Check a longer observation or fine spectrum before confirming."),
        Self(id: SignalModelEvaluation.controlLabel, title: "Known noise or interference",
             look: "Some local electronics produce regularly spaced lines or repeating bursts. A faint, flat or unfamiliar trace can still be a real signal.",
             listen: "Confirm only an independently recognized source, such as interference that vanishes when a known device switches off. Otherwise skip.")
    ]
}

struct TrainingReview: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let store: TrainingStore
    let assessment: TrainingDataset.Item
    let schedule: ShortwaveSchedule?
    let refresh: () -> Void
    let skip: () -> Void
    @State private var sample: TrainingSample
    @State private var rows = [[Float]]()
    @State private var sound: NSSound?
    @State private var evidence: GuidedEvidence?
    @Binding private var showHints: Bool
    @State private var saveError: String?
    @State private var reviewSaved = false
    @State private var mediaIssue = ""
    @State private var deleting = false
    @State private var skipping = false
    @State private var writing = false
    @State private var tab = Tab.evidence
    @State private var comparison: String?

    private enum Tab { case evidence, compare, fine }

    init(store: TrainingStore, assessment: TrainingDataset.Item, schedule: ShortwaveSchedule?,
         showHints: Binding<Bool>, refresh: @escaping () -> Void, skip: @escaping () -> Void) {
        self.store = store
        self.assessment = assessment
        self.schedule = schedule
        self.refresh = refresh
        self.skip = skip
        _sample = State(initialValue: assessment.sample)
        _showHints = showHints
    }

    private var edited: Bool {
        sample.label != assessment.sample.label || sample.notes != assessment.sample.notes ||
            sample.verdict != assessment.sample.verdict
    }

    private var lesson: FamilyLesson {
        let family = comparison ?? (showHints ? evidence?.family : nil)
        return FamilyLesson.all.first { $0.id == family } ?? FamilyLesson.all[0]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 6 : 8) {
            HStack {
                Text(sample.entry.observation.frequencyLabel).font(.title3.bold().monospacedDigit())
                    .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                Text(SignalDiscovery.utc(sample.entry.date)).foregroundStyle(.secondary).font(.callout)
                Spacer()
                if let sound {
                    Button("Play audio", systemImage: "play.fill") { sound.stop(); sound.play() }
                        .help(sample.audioDescription)
                } else {
                    Text("No clip").font(.caption).foregroundStyle(.secondary)
                        .help("No playable audio was saved. For future captures, open Training samples on that receiver and choose Media options.")
                }
                GuidedTuneButton(entry: sample.entry) { sound?.stop() }
                Button("Files") { NSWorkspace.shared.open(store.folder(sample.id)) }
            }.controlSize(.small)
            HStack {
                Text([sample.entry.receiver, sample.entry.setup?.label].compactMap { $0 }.joined(separator: " · "))
                    .lineLimit(1).truncationMode(.middle).help(sample.description)
                Spacer()
                if let margin = sample.entry.measurements.margin {
                    Text(String(format: "%.1f dB above noise", margin)).fixedSize()
                }
            }.font(.callout).foregroundStyle(.secondary)
            HStack {
                Picker("Inspect", selection: $tab) {
                    Text("Evidence").tag(Tab.evidence)
                    Text("Compare & learn").tag(Tab.compare)
                    if sample.detail != nil { Text("Fine spectrum").tag(Tab.fine) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                if !rows.isEmpty {
                    WaterfallInspectorButton(entry: sample.entry, rows: rows, detail: sample.detail)
                }
                Spacer()
                Toggle("Show hints", isOn: $showHints)
                    .help("Show the saved suggestion and Core ML result. Neither fills in the review form.")
            }.controlSize(.small)
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    switch tab {
                    case .evidence:
                        GuidedEvidencePanel(rows: rows, assessment: assessment, evidence: evidence, showHints: showHints)
                    case .compare:
                        HStack {
                            Picker("Compare with", selection: Binding(get: { lesson.id }, set: { comparison = $0 })) {
                                ForEach(FamilyLesson.all) { example in Text(example.id).tag(example.id) }
                            }.frame(maxWidth: 248)
                            Spacer()
                            Text("Browse any family. Comparing leaves your label unchanged.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        GuidedComparison(rows: rows, family: lesson.id)
                        LessonPanel(lesson: lesson)
                            .padding(studio ? 8 : 0)
                            .background(StudioDeskColors.accent.opacity(studio ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
                    case .fine:
                        if let detail = sample.detail {
                            TrainingSpectrumView(detail: detail, observedHz: sample.entry.frequency)
                            Text("Move over the peaks to read frequency and level. Look for a center line, matching sides or two separate tones.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if sound != nil {
                        Label(sample.audioDescription + " · The listening mode is a clue only.", systemImage: "waveform")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if assessment.iq { Text("\(sample.iqBytes) bytes I/Q · \(sample.rate) S/s").font(.caption) }
                    if !mediaIssue.isEmpty { Text(mediaIssue).foregroundStyle(.orange) }
                    if let note = TrainingReadiness.exclusion(for: assessment) ?? assessment.warning {
                        Text(note).font(.callout).foregroundStyle(.orange)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.id(tab)
            Divider()
            decisionBar
        }
        .task(id: schedule?.downloaded) {
            let result = await GuidedEvidence.analyze(assessment, schedule: schedule)
            if !Task.isCancelled { evidence = result }
        }
        .task {
            do {
                let media = try await store.media(sample.id)
                guard !Task.isCancelled else { return }
                if let width = media.rows.first?.count, width > 0,
                   media.rows.allSatisfy({ $0.count == width && $0.allSatisfy(\.isFinite) }) {
                    rows = media.rows
                }
                if assessment.audio { sound = media.audio.flatMap { NSSound(data: $0) } }
            } catch { mediaIssue = error.localizedDescription }
        }
        .onDisappear { sound?.stop() }
        .alert("Delete this training sample and its media?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { save(delete: true) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Discard unsaved edits and skip?", isPresented: $skipping) {
            Button("Discard edits and skip", role: .destructive) { skip() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The saved review will stay unchanged.") }
    }

    private var decisionBar: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Picker("Decision", selection: $sample.verdict) {
                    ForEach(TrainingSample.Verdict.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).fixedSize()
                Spacer()
                Menu("Family") {
                    ForEach(FamilyLesson.all) { family in
                        Button(family.id) { sample.label = family.id }
                    }
                }.fixedSize().help("Choose a label for your review. Comparing an example does not select it here.")
                TextField("Classification", text: $sample.label).textFieldStyle(.roundedBorder)
                    .help("Name the family you identified or the specific label you can rule out.")
            }
            TextField("Review notes (optional)", text: $sample.notes).textFieldStyle(.roundedBorder)
            HStack {
                Button("Delete…", role: .destructive) { deleting = true }
                Spacer()
                if let saveError {
                    Text(saveError).font(.caption).lineLimit(2).help(saveError)
                } else if reviewSaved {
                    Text("Review saved").font(.caption)
                } else if studio && edited && !writing {
                    Text("Unsaved edits").font(.caption).foregroundStyle(.secondary)
                }
                Button("Skip", systemImage: "forward.end") {
                    if edited { skipping = true } else { skip() }
                }.help("Move on without changing this review. Restore skipped brings it back.")
                Button("Save review") { save(delete: false) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!edited || (sample.verdict != .pending && sample.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .disabled(writing)
        .onChange(of: sample.notes) { _, _ in reviewSaved = false }
        .onChange(of: sample.verdict) { _, _ in reviewSaved = false }
        .onChange(of: sample.label) { _, _ in reviewSaved = false }
    }

    private func save(delete: Bool) {
        writing = true
        Task {
            defer { writing = false }
            do {
                if delete { try await store.remove(sample.id) }
                else {
                    try await store.review(sample)
                    saveError = nil
                    reviewSaved = true
                }
                refresh()
            } catch { saveError = error.localizedDescription }
        }
    }
}

struct GuidedEvidencePanel: View {
    @Environment(\.receiverDeskLayout) private var layout
    let rows: [[Float]]
    let assessment: TrainingDataset.Item
    let evidence: GuidedEvidence?
    let showHints: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !rows.isEmpty {
                WaterfallView(rows: rows, historyDepth: rows.count)
                    .frame(height: 85).clipShape(RoundedRectangle(cornerRadius: 5))
                    .accessibilityLabel("Captured waterfall, frequency increases to the right")
            }
            if let evidence {
                if showHints {
                    HStack {
                        Label("Core ML", systemImage: "waveform.path.ecg").bold()
                        Text(evidence.model).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        SkywaveHelpButton(.classifier, compact: true)
                    }.padding(7).background((layout == .studio ? StudioDeskColors.accent : Color.accentColor).opacity(0.09),
                                           in: RoundedRectangle(cornerRadius: 7))
                }
                if showHints, let caution = evidence.caution {
                    Label(caution, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(.orange)
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    ForEach(evidence.clues.filter { showHints || !$0.hasBroadcastListing }) { clue in
                        GridRow(alignment: .top) {
                            Text(clue.title).foregroundStyle(.secondary)
                            Text(clue.detail).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let crop = assessment.waterfall {
                        GridRow {
                            Text("Resolution").foregroundStyle(.secondary)
                            Text(SignalReference.hz(crop.effectiveBinHz) + " per original column")
                        }
                    }
                    if showHints, let hint = assessment.sample.entry.suggestions.first, !hint.hasPrefix("HFCC · ") {
                        GridRow(alignment: .top) {
                            Text("At capture").foregroundStyle(.secondary)
                            Text(hint).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                ProgressView("Reading evidence…").controlSize(.small)
            }
        }.font(.callout)
    }
}

struct LessonPanel: View {
    let lesson: FamilyLesson

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(lesson.title).font(.headline)
            Label(lesson.look, systemImage: "eye")
            Label(lesson.listen, systemImage: "ear")
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}
