import SwiftUI

/// The paired Mac owns recognition, audio capture and the optional API key.
/// Dismissing this sheet only closes the phone's song request, never live audio.
@MainActor
struct RemoteSongIdentificationView: View {
    @ObservedObject var client: RemoteClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.studioMapDetail) private var studio
    @State private var selectedDetent = PresentationDetent.medium
    @State private var showingDetails = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    if !client.connected {
                        ContentUnavailableView("Mac disconnected", systemImage: "wifi.slash",
                            description: Text("Reconnect to your Mac to identify a song on the selected receiver."))
                    } else if !client.songIdentificationSupported {
                        ContentUnavailableView("Update Skywave on the Mac", systemImage: "desktopcomputer",
                            description: Text("This Mac version does not support song identification from your phone."))
                    } else if let state = client.songIdentification {
                        songContent(state)
                    } else {
                        ProgressView("Loading Song Identification…")
                            .frame(maxWidth: .infinity, minHeight: 220)
                    }
                }
                .padding(studio ? (compactSheet ? 12 : 16) : (compactSheet ? 18 : 24))
                .frame(maxWidth: .infinity)
            }
            .studioDetailPage("Song Identification", symbol: "music.note", subtitle: "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .onAppear {
            if dynamicTypeSize.isAccessibilitySize { selectedDetent = .large }
        }
        .onChange(of: client.songIdentification?.result?.requestID) { _, _ in
            showingDetails = false
        }
        .onChange(of: client.radio?.selectedReceiverID) { _, _ in
            showingDetails = false
        }
        .onChange(of: client.connected) { _, connected in
            if connected { client.openSongIdentification() }
        }
    }

    private func songContent(_ state: RemoteSongIdentificationState) -> some View {
        VStack(spacing: studio ? 12 : (compactSheet ? 14 : 18)) {
            sourceHeader(state)
            let layout = compactSheet
                ? AnyLayout(HStackLayout(spacing: studio ? 12 : 16))
                : AnyLayout(VStackLayout(spacing: 18))
            layout {
                artwork(state)
                songHeading(state)
            }
            .studioDetailPanel(studio, padding: compactSheet ? 10 : 16)
            actions(state)
            if state.result != nil, state.phase == .matched {
                detailsSection(state)
            }
            if !compactSheet {
                Text("Your Mac identifies the selected receiver. Listening continues.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func sourceHeader(_ state: RemoteSongIdentificationState) -> some View {
        let receiver = state.result?.source.receiverName ?? client.radio?.receiver ?? "Selected receiver"
        let tuning = state.result.map { sourceLabel(frequency: $0.source.frequency, mode: $0.source.mode, program: $0.source.program) }
            ?? client.radio.map { sourceLabel(frequency: $0.frequency, mode: $0.mode) }
        if studio {
            PhoneStudio.heading(receiver, symbol: "radio", subtitle: tuning ?? "")
        } else {
            VStack(spacing: 4) {
                Label(receiver, systemImage: "radio").font(.caption.weight(.medium))
                if let tuning { Text(tuning).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sourceLabel(frequency: UInt32, mode: String, program: UInt32? = nil) -> String {
        let tuning = String(format: "%.3f MHz", Double(frequency) / 1_000_000)
        let channel = mode == "HD Radio / IBOC" ? program.map { " · HD\($0 + 1)" } ?? "" : ""
        return "\(tuning) · \(mode)\(channel)"
    }

    private var compactSheet: Bool { selectedDetent != .large && !dynamicTypeSize.isAccessibilitySize }
    private var artworkSize: CGFloat { compactSheet ? 72 : dynamicTypeSize.isAccessibilitySize ? 96 : 180 }

    private func artwork(_ state: RemoteSongIdentificationState) -> some View {
        Group {
            if state.phase == .matched, let url = state.result?.match.artworkURL {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    artworkPlaceholder(listening: false)
                }
            } else {
                artworkPlaceholder(listening: state.phase == .listening)
            }
        }
        .frame(width: artworkSize, height: artworkSize)
        .background(.quaternary.opacity(0.3))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
        .accessibilityLabel(state.result == nil ? "Song identification" : "Song artwork")
    }

    private func artworkPlaceholder(listening: Bool) -> some View {
        ZStack {
            LinearGradient(colors: studio
                           ? [Color(red: 0.06, green: 0.14, blue: 0.24), Color(red: 0.04, green: 0.39, blue: 0.69)]
                           : [.cyan.opacity(0.15), .indigo.opacity(0.22)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 12) {
                Image(systemName: listening ? "waveform" : "music.note")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(studio ? Color.white : Color.secondary)
                if listening {
                    ProgressView().controlSize(.small).tint(studio ? Color.white : nil)
                }
            }
        }
    }

    private func songHeading(_ state: RemoteSongIdentificationState) -> some View {
        VStack(alignment: compactSheet ? .leading : .center, spacing: 6) {
            Text(state.phase == .matched ? state.result?.match.title ?? "Song identified" : phaseTitle(state.phase))
                .font(compactSheet ? .title3.weight(.semibold) : .title2.weight(.semibold))
                .multilineTextAlignment(compactSheet ? .leading : .center)
                .textSelection(.enabled)
            if state.phase == .matched, let result = state.result {
                if let artist = result.match.artist, !artist.isEmpty {
                    Text(artist).font(.body).multilineTextAlignment(compactSheet ? .leading : .center).textSelection(.enabled)
                }
                Text("Matched by Shazam · \(result.matchedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(state.message)
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(compactSheet ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: compactSheet ? .leading : .center)
        .accessibilityElement(children: .combine)
    }

    private func phaseTitle(_ phase: RemoteSongIdentificationPhase) -> String {
        switch phase {
        case .unavailable: "Choose a live receiver"
        case .ready: "What’s playing?"
        case .listening: "Listening…"
        case .matched: "Song identified"
        case .noMatch: "No song matched"
        case .failed: "Couldn’t identify this song"
        }
    }

    private func actions(_ state: RemoteSongIdentificationState) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { identifyButton(state); musicLink(state) }
            VStack(spacing: 10) { identifyButton(state); musicLink(state) }
        }
        .controlSize(.large)
    }

    private func identifyButton(_ state: RemoteSongIdentificationState) -> some View {
        Button {
            showingDetails = false
            if state.phase == .listening { client.cancelSongIdentification() }
            else { client.identifySong() }
        } label: {
            Label(state.phase == .listening ? "Cancel" : state.phase == .matched ? "Identify Again" : "Identify Song",
                  systemImage: state.phase == .listening ? "xmark" : "waveform")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(state.phase == .unavailable)
    }

    @ViewBuilder private func musicLink(_ state: RemoteSongIdentificationState) -> some View {
        if state.phase == .matched, let result = state.result {
            if let url = result.match.appleMusicURL {
                Link(destination: url) { Label("Apple Music", systemImage: "arrow.up.right") }
                    .buttonStyle(.bordered)
            } else if let url = result.match.shazamURL {
                Link(destination: url) { Label("Shazam", systemImage: "arrow.up.right") }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func detailsSection(_ state: RemoteSongIdentificationState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !studio { Divider() }
            DisclosureGroup(isExpanded: $showingDetails) {
                detailsContent(state).padding(.top, 12)
            } label: {
                Label("About This Song", systemImage: "sparkles")
                    .font(studio ? .headline : .callout.weight(.medium))
            }
            .onChange(of: showingDetails) { _, expanded in
                if expanded {
                    selectedDetent = .large
                    if state.hasOpenAIKey, state.details == nil, !state.detailsLoading, state.detailsError == nil {
                        client.requestSongDetails()
                    }
                }
            }
        }
        .studioDetailPanel(studio, padding: 12)
    }

    @ViewBuilder private func detailsContent(_ state: RemoteSongIdentificationState) -> some View {
        if !state.hasOpenAIKey {
            Text("Add an OpenAI API key in Skywave SDR → Settings on your Mac to read optional song details.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if state.detailsLoading {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Loading song details…").foregroundStyle(.secondary)
            }.font(.callout)
        } else if let details = state.details {
            VStack(alignment: .leading, spacing: 8) {
                Text("OPENAI").font(.caption.weight(.medium))
                    .foregroundStyle(studio ? PhoneStudio.accent : Color.secondary)
                Text(details).font(.callout).textSelection(.enabled)
            }
        } else if let error = state.detailsError {
            VStack(alignment: .leading, spacing: 10) {
                Text(error).font(.callout).foregroundStyle(.secondary)
                Button("Try Again") { client.requestSongDetails() }
            }
        } else {
            Button("Get Song Details") { client.requestSongDetails() }
        }
    }
}
