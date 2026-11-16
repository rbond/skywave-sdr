import AppKit
import AVFoundation
import Combine
import SwiftUI

struct WeatherRadioView: View {
    @ObservedObject var session: RadioSession
    let channel: WeatherChannel
    @Environment(\.openWindow) private var openWindow
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @State private var capture = WeatherRadioCapture()
    @State private var recording = false
    @State private var saving = false
    @State private var awaitingReceiver = false
    @State private var receiverStatus: String?
    @State private var clips: [WeatherRadioRecording] = []
    @State private var selection: String?
    @State private var player: AVAudioPlayer?
    @State private var transcript = ""
    @State private var transcriptionTask: Task<Void, Never>?
    @State private var pendingTranscripts: [WeatherRadioRecording] = []
    @State private var waitingForSpeechEngine = false
    @State private var transcribeRecording = false
    @State private var liveAudio = WeatherLiveAudio()
    @State private var liveTask: Task<Void, Never>?
    @State private var liveEnabled = false
    @State private var liveReady = false
    @State private var showLive = false
    @State private var liveParagraphs: [String] = []
    @State private var livePartial = ""
    @State private var error: String?

    private var listening: Bool { session.activeBand == .noaaWeather(channel.id) }
    private var receiver: RadioDevice? {
        session.receiverForTuning(channel.frequency, mode: .weather, requestedID: receiverChoice.requestedID, antenna: antenna)
    }
    private var selectedClip: WeatherRadioRecording? { clips.first { $0.id == selection } }
    private var backgroundAudio: Bool { listening && session.backgroundScanReceiver != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            receiverControls
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    .font(.callout)
            }
            HSplitView {
                recordingsPane.frame(minWidth: 210, idealWidth: 240)
                transcriptPane.frame(minWidth: 285)
            }
        }
        .padding(20)
        .frame(minWidth: 610, minHeight: 490)
        .navigationTitle("NOAA \(channel.name) · \(channel.frequencyLabel) MHz")
        .onAppear {
            antenna = session.selectedAntenna == .b ? .b : .a
            reloadRecordings()
        }
        .onChange(of: selection, initial: true) { _, _ in
            if liveTask == nil && selection != nil { showLive = false }
            loadTranscript()
        }
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            if let player, !player.isPlaying { stopPlayback() }
        }
        .onChange(of: listening) { _, receiving in
            if !receiving && awaitingReceiver {
                receiverStatus = session.noaaWeatherStatus
                awaitingReceiver = false
                finishRecording()
                stopLiveTranscript()
            }
        }
        .onDisappear {
            stopReception()
            stopPlayback()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("NOAA Weather Radio", systemImage: "cloud.bolt.rain").font(.title.bold())
                    Text("\(channel.name) · \(channel.frequencyLabel) MHz").font(.title3.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(listening ? "Stop Listening" : "Listen", systemImage: listening ? "stop.fill" : "play.fill") {
                    if listening { stopReception() }
                    else { startReception() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!listening && (session.scanning || receiver == nil))
            }
            HStack(spacing: 7) {
                ForEach(WeatherChannel.all) { option in
                    Button(option.name) { openWindow(id: "noaa-wx", value: option.id) }
                        .buttonStyle(.bordered)
                        .tint(option.id == channel.id ? .accentColor : .secondary)
                        .disabled(option.id == channel.id)
                        .help("Open \(option.name) at \(option.frequencyLabel) MHz")
                }
            }
        }
        .padding(14)
        .background(.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }

    private var receiverControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                let assigned = listening ? session.assignedReceiver : nil
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned) { device in
                    session.receptionIssue(channel.frequency, mode: .weather, receiver: device, antenna: antenna) == nil
                }
                if (assigned ?? receiver)?.family == .sdrplay {
                    SDRplayAntennaPicker(antenna: $antenna).disabled(listening)
                }
                Spacer()
                Toggle("Mute", isOn: backgroundAudio ? $session.channelMuted : $session.muted)
                    .toggleStyle(.button).disabled(!listening)
                Slider(value: backgroundAudio ? $session.channelVolume : $session.volume, in: 0...1) { Text("Volume") }
                    .frame(width: 95).disabled(!listening)
            }
            HStack {
                Text(statusLine).font(.callout).foregroundStyle(recording ? Color.red : Color.secondary)
                Spacer()
                if #available(macOS 26.0, *) {
                    Toggle("Live Transcript", isOn: Binding(get: { liveEnabled }, set: { enabled in
                        if enabled { startLiveTranscript() }
                        else { stopLiveTranscript() }
                    }))
                    .toggleStyle(.button)
                    .disabled(!liveEnabled && (!listening || liveTask != nil || transcriptionTask != nil))
                }
                Button(recording ? "Stop & Save" : "Record", systemImage: recording ? "stop.circle" : "record.circle") {
                    if recording { finishRecording() }
                    else { beginRecording() }
                }
                .disabled(!recording && (!listening || saving))
            }
        }
    }

    private var statusLine: String {
        if recording { return "Recording \(channel.name) to WAV" }
        if saving { return "Saving recording…" }
        if listening { return session.noaaWeatherStatus }
        if case .noaaWeather(let other) = session.activeBand { return "WX\(other) is listening in another window." }
        if session.scanning { return "The receiver is in use by another tool." }
        if let receiverStatus { return receiverStatus }
        return receiver == nil ? "Connect a compatible receiver to listen." : "Ready to listen on \(channel.frequencyLabel) MHz."
    }

    private var recordingsPane: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Recordings").font(.headline)
                Spacer()
                if let clip = selectedClip {
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([clip.url])
                    }
                    .labelStyle(.iconOnly)
                    .help("Show recording in Finder")
                }
            }
            List(clips, selection: $selection) { clip in
                Text(clip.date.formatted(date: .abbreviated, time: .standard))
                    .tag(clip.id)
            }
            .overlay {
                if clips.isEmpty {
                    ContentUnavailableView("No Recordings", systemImage: "waveform",
                                           description: Text("Listen, then click Record to save the received audio."))
                }
            }
            if let clip = selectedClip {
                Button("Play", systemImage: "play") { play(clip) }
                    .disabled(listening)
                    .help("Stop live listening before playing a recording.")
                if player != nil {
                    Button("Stop Playback", systemImage: "stop") { stopPlayback() }
                }
            }
        }
    }

    private var transcriptPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(showLive ? "Live Transcript" : "Transcript").font(.headline)
                Spacer()
                if transcriptionTask != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("Transcribing recording")
                    Button("Cancel") { transcriptionTask?.cancel() }
                } else if !showLive, let clip = selectedClip {
                    if #available(macOS 26.0, *) {
                        Button("Transcribe", systemImage: "text.alignleft") { transcribe(clip) }
                    }
                }
                let text = showLive ? liveParagraphs.joined(separator: "\n\n") : transcript
                if !text.isEmpty {
                    Button("Copy", systemImage: "document.on.document") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
                if showLive && liveTask == nil && selectedClip != nil {
                    Button("View Recording Transcript", systemImage: "waveform") { showLive = false }
                        .labelStyle(.iconOnly)
                        .help("View recording transcript")
                }
            }
            if waitingForSpeechEngine {
                Text("The recording transcript will finish when live captions stop.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if showLive {
                liveTranscriptContent
            } else if !transcript.isEmpty {
                ScrollView {
                    Text(transcript).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ContentUnavailableView {
                    Label(transcriptionTask == nil ? "No Transcript" : "Transcribing", systemImage: "text.bubble")
                } description: {
                    if #available(macOS 26.0, *) {
                        Text(transcriptionTask == nil
                             ? "Select a recording and click Transcribe. Skywave saves the text alongside the audio."
                             : "macOS may download its English speech model on first use.")
                    } else {
                        Text("On-device transcription requires macOS 26 or later.")
                    }
                }
            }
        }
        .padding(.leading, 8)
    }

    private var liveTranscriptContent: some View {
        Group {
            if liveParagraphs.isEmpty && livePartial.isEmpty {
                let message = liveEnabled
                    ? (liveReady ? "Waiting for speech on \(channel.name)…" : "Preparing on-device speech. macOS may download its English model.")
                    : "No speech was captured."
                ContentUnavailableView("Live Captions", systemImage: "captions.bubble", description: Text(message))
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(liveParagraphs.joined(separator: "\n\n"))
                            if !livePartial.isEmpty { Text(livePartial).foregroundStyle(.secondary) }
                            Color.clear.frame(height: 1).id("latest-caption")
                        }
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: liveParagraphs, initial: true) { _, _ in scroll.scrollTo("latest-caption", anchor: .bottom) }
                    .onChange(of: livePartial) { _, _ in scroll.scrollTo("latest-caption", anchor: .bottom) }
                }
            }
        }
    }

    private func startReception() {
        guard let receiver else { return }
        let input = antenna
        receiverChoice.run(on: receiver, session: session) { id in
            stopPlayback()
            receiverStatus = nil
            error = nil
            let capture = capture
            let liveAudio = liveAudio
            awaitingReceiver = session.startNOAAWeather(channel, receiverID: id, antenna: input) { samples, _ in
                capture.append(samples)
                liveAudio.append(samples)
            }
            if !awaitingReceiver { receiverStatus = session.noaaWeatherStatus }
        }
    }

    private func stopReception() {
        finishRecording()
        stopLiveTranscript()
        session.stopNOAAWeather(channel)
    }

    private func beginRecording() {
        error = nil
        do {
            try capture.start(channel: channel)
            recording = true
            transcribeRecording = liveEnabled
        } catch {
            self.error = "Couldn’t start recording. \(error.localizedDescription)"
        }
    }

    private func finishRecording() {
        guard recording else { return }
        let shouldTranscribe = transcribeRecording
        transcribeRecording = false
        recording = false
        saving = true
        Task {
            defer { saving = false }
            do {
                let saved = try await capture.finish()
                reloadRecordings()
                selection = saved.recording.id
                if let warning = saved.warning { error = "Saved the audio received before a recording error. \(warning)" }
                if shouldTranscribe, #available(macOS 26.0, *) {
                    pendingTranscripts.append(saved.recording)
                    transcribeNextClip()
                }
            } catch {
                self.error = "Couldn’t save the recording. \(error.localizedDescription)"
            }
        }
    }

    private func reloadRecordings() {
        do { clips = try WeatherRadioRecording.list(in: WeatherRadioRecording.folder(for: channel)) }
        catch { self.error = "Couldn’t list recordings. \(error.localizedDescription)" }
    }

    private func loadTranscript() {
        stopPlayback()
        transcript = selectedClip.flatMap { try? String(contentsOf: $0.transcriptURL, encoding: .utf8) } ?? ""
    }

    private func play(_ clip: WeatherRadioRecording) {
        stopPlayback()
        error = nil
        do {
            let audio = try AVAudioPlayer(contentsOf: clip.url)
            guard audio.play() else { throw RadioError.message("Audio playback could not start.") }
            player = audio
        } catch {
            self.error = "Couldn’t play the recording. \(error.localizedDescription)"
        }
    }

    private func stopPlayback() {
        player?.stop()
        player = nil
    }

    @available(macOS 26.0, *)
    private func transcribe(_ clip: WeatherRadioRecording) {
        if !pendingTranscripts.contains(where: { $0.id == clip.id }) {
            pendingTranscripts.append(clip)
        }
        error = nil
        transcribeNextClip()
    }

    @available(macOS 26.0, *)
    private func transcribeNextClip() {
        guard transcriptionTask == nil, !pendingTranscripts.isEmpty,
              !waitingForSpeechEngine, !liveEnabled || liveReady else { return }
        let clip = pendingTranscripts.removeFirst()
        transcriptionTask = Task {
            defer {
                transcriptionTask = nil
                transcribeNextClip()
            }
            do {
                let text = try await WeatherRadioSpeech.transcribe(clip)
                if selection == clip.id { transcript = text }
            } catch {
                if !Task.isCancelled {
                    if liveTask != nil && WeatherRadioSpeech.isResourceLimit(error) {
                        pendingTranscripts.insert(clip, at: 0)
                        waitingForSpeechEngine = true
                    } else {
                        self.error = "Couldn’t transcribe the recording. \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    @available(macOS 26.0, *)
    private func startLiveTranscript() {
        guard liveTask == nil, listening else { return }
        error = nil
        showLive = true
        liveEnabled = true
        liveParagraphs = []
        livePartial = ""
        if recording { transcribeRecording = true }
        liveTask = Task {
            defer {
                liveEnabled = false
                liveReady = false
                liveTask = nil
                livePartial = ""
                waitingForSpeechEngine = false
                transcribeNextClip()
            }
            do {
                try await WeatherRadioSpeech.transcribeLive(audio: liveAudio) {
                    liveReady = true
                    transcribeNextClip()
                } update: { text, final in
                    livePartial = final ? "" : text
                    if final && !text.isEmpty {
                        liveParagraphs.append(text)
                        if liveParagraphs.count > 80 { liveParagraphs.removeFirst() }
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = "Couldn’t start or continue live captions. \(error.localizedDescription)" }
            }
        }
    }

    private func stopLiveTranscript() {
        liveEnabled = false
        if liveReady { liveAudio.finish() }
        else { liveTask?.cancel() }
    }
}
