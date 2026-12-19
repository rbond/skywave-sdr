import SwiftUI

/// A companion window keeps song discovery independent of Receiver Desk layout.
@MainActor
struct SongIdentificationView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject private var store: SongIdentificationStore
    @State private var showingDetails = false

    init(store: SongIdentificationStore? = nil, showingDetails: Bool = false) {
        self.store = store ?? .shared
        _showingDetails = State(initialValue: showingDetails)
    }

    private var isListening: Bool {
        if case .listening = store.phase { return true }
        return false
    }

    private var canIdentify: Bool {
        if case .unavailable = store.phase { return false }
        return store.source != nil
    }

    private var matchedResult: SongIdentificationResult? {
        if case .matched = store.phase { return store.result }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 12 : 20) {
                sourceHeader.studioToolPanel(studio, padding: 12)
                VStack(spacing: studio ? 12 : 16) {
                    artwork
                    recognitionStatus
                    songHeading
                }
                .studioToolPanel(studio, padding: 16)
                actions
                if matchedResult != nil { detailsSection.studioToolPanel(studio, padding: 12) }
            }
            .padding(studio ? 14 : 24)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 350, idealWidth: 390, minHeight: 480)
        .background { if !studio { Rectangle().fill(.background) } }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                SettingsLink {
                    Label("Song Identification Settings", systemImage: "gearshape")
                }
                .labelStyle(.iconOnly)
                .help("Open Settings for optional OpenAI song details")
            }
        }
        .onAppear { store.refreshCredentials() }
        .onDisappear { store.cancel() }
        .onChange(of: store.result?.requestID) { _, _ in showingDetails = false }
        .studioToolWindow()
    }

    private var sourceHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            if studio {
                StudioToolHeading(title: "Song Identification", symbol: "music.note",
                                  subtitle: store.source?.receiverName ?? "No live receiver selected")
                if let source = store.source {
                    Text(sourceLabel(source))
                        .font(.callout.monospacedDigit().weight(.medium))
                        .foregroundStyle(StudioDeskColors.highlight).padding(.leading, 46)
                }
            } else {
                Label(store.source?.receiverName ?? "No live receiver selected", systemImage: "radio")
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                if let source = store.source {
                    Text(sourceLabel(source))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.leading, 23)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sourceLabel(_ source: SongSourceContext) -> String {
        let frequency = String(format: "%.3f MHz", Double(source.frequency) / 1_000_000)
        let program = source.mode.lowercased().contains("hd") ? " · HD\(source.program + 1)" : ""
        return "\(frequency) · \(source.mode)\(program)"
    }

    private var artwork: some View {
        Group {
            if let url = matchedResult?.match.artworkURL {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    artworkPlaceholder
                }
            } else {
                artworkPlaceholder
            }
        }
        .frame(width: 180, height: 180)
        .background(.quaternary.opacity(0.3))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.12), radius: 14, y: 7)
        .accessibilityLabel(matchedResult == nil ? "Song identification" : "Song artwork")
    }

    private var artworkPlaceholder: some View {
        ZStack {
            LinearGradient(colors: studio ? [StudioDeskColors.scope, StudioDeskColors.accent] :
                [.cyan.opacity(0.17), .indigo.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if isListening {
                VStack(spacing: 14) {
                    Image(systemName: "waveform")
                        .font(.system(size: 42, weight: .light))
                        .foregroundStyle(studio ? Color.white : .secondary)
                    ProgressView().controlSize(.small).tint(studio ? Color.white : nil)
                }
            } else {
                Image(systemName: matchedResult == nil ? "waveform" : "music.note")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(studio ? Color.white : .secondary)
            }
        }
    }

    private var recognitionStatus: some View {
        HStack(spacing: 6) {
            if let result = matchedResult {
                Circle().fill(.green.opacity(0.8)).frame(width: 5, height: 5)
                Text("Matched by Shazam")
                Text("·")
                Text(result.matchedAt, format: .dateTime.hour().minute())
            } else {
                if studio, isListening {
                    StudioStatus(label: "Matching live receiver audio", color: StudioDeskColors.accent)
                } else {
                    Text(isListening ? "Matching live receiver audio" : "Powered by ShazamKit")
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var songHeading: some View {
        VStack(spacing: 6) {
            Text(matchedResult?.match.title ?? phaseTitle)
                .font(.system(size: 27, weight: .medium))
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if let result = matchedResult {
                if let artist = result.match.artist, !artist.isEmpty {
                    Text(artist).font(.title3).multilineTextAlignment(.center).textSelection(.enabled)
                }
                if !result.match.genres.isEmpty {
                    Text(result.match.genres.prefix(2).joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(store.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var phaseTitle: String {
        switch store.phase {
        case .unavailable: "Choose a live receiver"
        case .ready: "What’s playing?"
        case .listening: "Listening…"
        case .matched: "Song identified"
        case .noMatch: "No song matched"
        case .failed: "Couldn’t identify this song"
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { identifyButton; musicLink }
            VStack(spacing: 10) { identifyButton; musicLink }
        }
        .controlSize(.large)
    }

    private var identifyButton: some View {
        Button {
            showingDetails = false
            if isListening { store.cancel() }
            else { store.identify() }
        } label: {
            Label(isListening ? "Cancel" : matchedResult == nil ? "Identify Song" : "Identify Again",
                  systemImage: isListening ? "xmark" : "waveform")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!canIdentify && !isListening)
    }

    @ViewBuilder private var musicLink: some View {
        if let url = matchedResult?.match.appleMusicURL {
            Link(destination: url) { Label("Apple Music", systemImage: "arrow.up.right") }
                .buttonStyle(.bordered)
        } else if let url = matchedResult?.match.shazamURL {
            Link(destination: url) { Label("Shazam", systemImage: "arrow.up.right") }
                .buttonStyle(.bordered)
        }
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !studio { Divider() }
            DisclosureGroup(isExpanded: $showingDetails) {
                detailsContent.padding(.top, 12)
            } label: {
                if studio {
                    StudioSectionHeader(title: "About This Song", symbol: "sparkles")
                } else {
                    Label("About This Song", systemImage: "sparkles")
                        .font(.callout.weight(.medium))
                }
            }
            .onChange(of: showingDetails) { _, expanded in
                if expanded, store.hasOpenAIKey, store.details == nil, !store.detailsLoading, store.detailsError == nil {
                    store.requestDetails()
                }
            }
        }
    }

    @ViewBuilder private var detailsContent: some View {
        if !store.hasOpenAIKey {
            VStack(alignment: .leading, spacing: 10) {
                Text("Add an OpenAI API key for optional song and artist details.")
                    .foregroundStyle(.secondary)
                SettingsLink { Text("Open Settings…") }
            }
            .font(.callout)
        } else if store.detailsLoading {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Loading song details…").foregroundStyle(.secondary)
            }
            .font(.callout)
        } else if let details = store.details {
            VStack(alignment: .leading, spacing: 8) {
                Text("OPENAI").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                Text(details).font(.callout).textSelection(.enabled)
            }
        } else if let error = store.detailsError {
            VStack(alignment: .leading, spacing: 10) {
                Text(error).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Try Again") { store.requestDetails() }
                    SettingsLink { Text("Settings…") }
                }
            }
        } else {
            Button("Get Song Details") { store.requestDetails() }
        }
    }
}
