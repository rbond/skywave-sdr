import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct TransmissionInboxFilter: Identifiable {
    let id = UUID()
    let station: PinnedStation.ID
    let intervals: [DateInterval]
    let title: String

    func includes(_ clip: TransmissionClip) -> Bool {
        guard clip.frequency == station.frequency, clip.mode == station.mode else { return false }
        let end = clip.capturedAt.addingTimeInterval(clip.duration)
        return intervals.contains { clip.capturedAt < $0.end && end > $0.start }
    }
}

struct TransmissionInboxView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var inbox: TransmissionInbox
    var filter: TransmissionInboxFilter? = nil
    @State private var query = ""
    @State private var selection: UUID?
    @State private var player: AVAudioPlayer?
    @State private var playing: UUID?
    @State private var playbackRequest: UUID?
    @State private var pendingRemoval: TransmissionClip?
    @State private var showRemove = false
    @State private var playbackError: String?

    private var availableClips: [TransmissionClip] {
        guard let filter else { return inbox.clips }
        return inbox.clips.filter(filter.includes)
    }

    private var visibleClips: [TransmissionClip] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return availableClips }
        return availableClips.filter { clip in
            [clip.stationName, clip.frequencyLabel, clip.mode.rawValue, clip.capturedAt.formatted()]
                .contains { $0.localizedStandardContains(search) }
        }
    }

    private var selectedClip: TransmissionClip? { visibleClips.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if studio {
                StudioToolHeading(title: "Transmission Inbox", symbol: "waveform",
                                  subtitle: filter?.title ?? "Local clips from Scan My Pins · Up to 2 seconds of pre-roll")
            } else {
                Label("Transmission Inbox", systemImage: "waveform").font(.title2.bold())
                Text(filter?.title ?? "Enable Record activity in Scan My Pins to save clips to this Mac. Clips include up to two seconds of pre-roll when the tuner has already been on that channel.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                TextField("Search clips", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 300)
                Spacer()
                Text(availableClips.count == 1 ? "1 clip" : "\(availableClips.count) clips")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            .studioToolPanel(studio)
            if availableClips.isEmpty {
                ContentUnavailableView("No Recorded Transmissions", systemImage: "tray",
                                       description: Text(filter == nil ? "Record an active pinned channel to see it here." :
                                        "There are no saved clips for this channel and hour."))
            } else if visibleClips.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                Table(visibleClips, selection: $selection) {
                    TableColumn("Station") { clip in
                        Label(clip.stationName, systemImage: playing == clip.id ? "speaker.wave.2" : "waveform")
                    }
                    TableColumn("Frequency") { Text($0.frequencyLabel).monospacedDigit() }.width(100)
                    TableColumn("Received") { clip in
                        Text(clip.capturedAt.formatted(.dateTime.month().day().hour().minute().second()))
                    }.width(165)
                    TableColumn("Duration") { Text(durationLabel($0.duration)).monospacedDigit() }.width(72)
                }
                .frame(minHeight: 200)
                .studioDetailList(studio)
                .studioToolPanel(studio, padding: 0)
            }
            HStack {
                if let clip = selectedClip {
                    Button(playing == clip.id ? "Stop" : "Play", systemImage: playing == clip.id ? "stop.fill" : "play.fill") {
                        if playing == clip.id { stopPlayback() }
                        else { play(clip) }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Export WAV", systemImage: "square.and.arrow.up") { export(clip) }
                    Spacer()
                    Button("Remove Clip", systemImage: "trash") {
                        pendingRemoval = clip
                        showRemove = true
                    }
                } else {
                    Text("Select a clip to play or export it.").foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .studioToolPanel(studio)
            if let error = playbackError ?? inbox.error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
            Text("Continuous signals are saved in \(TransmissionCapture.maximumSeconds)-second clips. The inbox keeps up to 64 clips or 256 MiB.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(studio ? 14 : 20)
        .frame(minWidth: 680, minHeight: 440)
        .studioToolWindow()
        .task { await inbox.reload() }
        .onReceive(Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()) { _ in
            if let player, !player.isPlaying { stopPlayback() }
        }
        .onDisappear(perform: stopPlayback)
        .alert("Remove this recording?", isPresented: $showRemove, presenting: pendingRemoval) { clip in
            Button("Remove", role: .destructive) {
                if playing == clip.id { stopPlayback() }
                Task { await inbox.remove(clip) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { clip in
            Text("\(clip.stationName) · \(clip.capturedAt.formatted(date: .abbreviated, time: .standard))")
        }
    }

    private func durationLabel(_ duration: TimeInterval) -> String {
        let seconds = Int(duration.rounded(.up))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func stopPlayback() {
        playbackRequest = nil
        player?.stop()
        player = nil
        playing = nil
    }

    private func play(_ clip: TransmissionClip) {
        stopPlayback()
        playbackError = nil
        let request = UUID()
        playbackRequest = request
        Task { @MainActor in
            let url = await inbox.audioURL(clip)
            guard playbackRequest == request, selection == clip.id else { return }
            do {
                let newPlayer = try AVAudioPlayer(contentsOf: url)
                guard newPlayer.play() else { throw RadioError.message("Audio playback could not start.") }
                player = newPlayer
                playing = clip.id
            } catch {
                playbackError = "Couldn’t play the clip. \(error.localizedDescription)"
            }
        }
    }

    private func export(_ clip: TransmissionClip) {
        playbackError = nil
        let panel = NSSavePanel()
        panel.title = "Export Transmission"
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = clip.exportName + ".wav"
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            Task { await inbox.export(clip, to: url) }
        }
    }
}
