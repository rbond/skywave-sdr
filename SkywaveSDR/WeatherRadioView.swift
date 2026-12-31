import AppKit
import AVFoundation
import Combine
import SwiftUI
import UserNotifications

struct WeatherRadioView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var playbackTimer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private enum Page: String, CaseIterable {
        case recordings = "Recordings"
        case alerts = "Alerts"
    }

    @ObservedObject var session: RadioSession
    @Binding var channel: WeatherChannel
    var recordingsFolder: (WeatherChannel) -> URL = WeatherRadioRecording.folder(for:)
    @AppStorage("WeatherRadioAlertHistory") private var alertHistory = Data()
    @AppStorage("WeatherRadioAlertAreas") private var alertAreas = ""
    @AppStorage("WeatherRadioAlertNotifications") private var alertNotifications = false
    @AppStorage("WeatherRadioAlertSound") private var alertSound = true
    @AppStorage("WeatherRadioRecordAlerts") private var recordAlerts = false
    @State private var page = Page.recordings
    @State private var alerts: [WeatherRadioAlert] = []
    @State private var alertReceptionID: UUID?
    @State private var alertRecordingLimit: Task<Void, Never>?
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @AppStorage("WeatherRadioInputSource") private var inputSource = DigitalReceiverSource.sdr
    @AppStorage("KenwoodDeskPort") private var kenwoodPortID = ""
    @AppStorage("KenwoodDeskAudio") private var kenwoodAudioID = ""
    @StateObject private var kenwoodInput = KenwoodDigitalInput(monitorAudio: true)
    @State private var retuneKenwood = false
    @State private var capture = WeatherRadioCapture()
    @State private var recordingChannel: WeatherChannel?
    @State private var saving = false
    @State private var awaitingReceiver = false
    @State private var retuneReceiver: RadioDevice?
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

    private var usesKenwood: Bool { inputSource == .kenwood }
    private var listening: Bool { usesKenwood ? kenwoodInput.active : session.noaaWeatherChannelID == channel.id }
    private var canStart: Bool {
        usesKenwood ? !kenwoodPortID.isEmpty && !kenwoodAudioID.isEmpty && kenwoodInput.startBlocker(portID: kenwoodPortID) == nil : receiver != nil
    }
    private var assignedReceiver: RadioDevice? {
        session.noaaWeatherChannelID.flatMap { session.assignedReceiver(for: .noaaWeather($0)) }
    }
    private var recording: Bool { recordingChannel != nil }
    private var receiver: RadioDevice? {
        session.receiverForDigitalReception(.noaaWeather(channel.id), frequency: channel.frequency, mode: .weather,
                                             requestedID: receiverChoice.requestedID, antenna: antenna)
    }
    private var selectedClip: WeatherRadioRecording? { clips.first { $0.id == selection } }
    private var backgroundAudio: Bool { listening && session.usesSpareReceiver(for: .noaaWeather(channel.id)) }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 9 : 14) {
            header
            receiverControls.studioToolPanel(studio)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    .font(.callout)
            }
            if studio {
                StudioToolTabs("Weather Radio", selection: $page, items: Page.allCases,
                               title: { $0.rawValue }, symbol: { $0 == .alerts ? "bell" : "waveform" })
            } else {
                Picker("Weather Radio", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            switch page {
            case .recordings:
                HSplitView {
                    recordingsPane.studioToolPanel(studio, padding: 8).frame(minWidth: 210, idealWidth: 240)
                    transcriptPane.studioToolPanel(studio, padding: 8).frame(minWidth: 285)
                }
            case .alerts:
                WeatherRadioAlertsView(alerts: alerts, listening: listening, areaFilter: $alertAreas,
                                       notifications: $alertNotifications, alertSound: $alertSound, recordAlerts: $recordAlerts)
            }
        }
        .padding(studio ? 12 : 20)
        .frame(minWidth: 610, minHeight: 490)
        .navigationTitle("NOAA \(channel.name) · \(channel.frequencyLabel) MHz")
        .onAppear {
            antenna = session.selectedAntenna == .b ? .b : .a
            alerts = (try? JSONDecoder().decode([WeatherRadioAlert].self, from: alertHistory)) ?? []
            reloadRecordings()
        }
        .onChange(of: selection, initial: true) { _, _ in
            if liveTask == nil && selection != nil { showLive = false }
            loadTranscript()
        }
        .onReceive(playbackTimer) { _ in
            if let player, !player.isPlaying { stopPlayback() }
        }
        .onChange(of: channel.id) { _, _ in channelChanged() }
        .onChange(of: session.noaaWeatherChannelID) { previous, current in
            guard !usesKenwood else { return }
            if previous != nil, current == nil {
                alertReceptionID = nil
                if let receiver = retuneReceiver {
                    retuneReceiver = nil
                    awaitingReceiver = false
                    startReception(continuingOn: receiver)
                    return
                }
                guard awaitingReceiver else { return }
                receiverStatus = session.noaaWeatherStatus
                awaitingReceiver = false
                finishRecording()
                stopLiveTranscript()
            }
        }
        .onChange(of: kenwoodInput.active) { previous, active in
            guard previous, !active, usesKenwood else { return }
            alertReceptionID = nil
            if retuneKenwood {
                retuneKenwood = false
                awaitingReceiver = false
                startReception()
            } else if awaitingReceiver {
                awaitingReceiver = false
                receiverStatus = kenwoodInput.status
                finishRecording()
                stopLiveTranscript()
            }
        }
        .onChange(of: inputSource) { _, _ in receiverStatus = nil; error = nil }
        .onDisappear {
            stopReception()
            stopPlayback()
        }
        .studioToolWindow()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if studio {
                    StudioMapTitle(title: "NOAA Weather Radio", symbol: "cloud.bolt.rain",
                                   subtitle: "\(channel.name) · \(channel.frequencyLabel) MHz",
                                   status: listening ? "Listening" : "Idle", active: listening)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("NOAA Weather Radio", systemImage: "cloud.bolt.rain").font(.title.bold())
                        Text("\(channel.name) · \(channel.frequencyLabel) MHz").font(.title3.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(listening ? "Stop Listening" : "Listen", systemImage: listening ? "stop.fill" : "play.fill") {
                    if listening { stopReception() }
                    else { startReception() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!listening && !canStart)
            }
            HStack(spacing: 7) {
                ForEach(WeatherChannel.all) { option in
                    let selected = option.id == channel.id
                    if studio {
                        Button { channel = option } label: {
                            VStack(spacing: 2) {
                                Text(option.name).font(.callout.bold())
                                Text(option.frequencyLabel).font(.caption.monospacedDigit())
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 4)
                            .foregroundStyle(selected ? StudioDeskColors.highlight : Color.primary)
                            .background(selected ? StudioDeskColors.accent.opacity(0.16) : StudioDeskColors.workArea,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(option.name), \(option.frequencyLabel) MHz")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    } else {
                        Button(option.name) { channel = option }
                            .buttonStyle(.bordered)
                            .tint(selected ? .accentColor : .secondary)
                            .disabled(selected)
                            .help("Select \(option.name) at \(option.frequencyLabel) MHz")
                    }
                }
            }
        }
        .padding(studio ? 9 : 14)
        .background(.tint.opacity(studio ? 0 : 0.09), in: RoundedRectangle(cornerRadius: 10))
        .studioToolPanel(studio, padding: 0)
    }

    private var receiverControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Picker("Source", selection: $inputSource) {
                    ForEach(DigitalReceiverSource.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize().disabled(listening || awaitingReceiver)
                Spacer()
                Toggle("Mute", isOn: usesKenwood ? $kenwoodInput.muted : backgroundAudio ? $session.channelMuted : $session.muted)
                    .toggleStyle(.button).disabled(!listening)
                Slider(value: usesKenwood ? $kenwoodInput.volume : backgroundAudio ? $session.channelVolume : $session.volume, in: 0...1) { Text("Volume") }
                    .frame(width: 95).disabled(!listening)
                if usesKenwood {
                    PlaybackEqualizerButton(equalizer: kenwoodInput.playbackEqualizer)
                } else if let device = assignedReceiver ?? receiver {
                    PlaybackEqualizerButton(equalizer: session.playbackEqualizer(for: device))
                }
            }
            if !usesKenwood {
                HStack {
                    let assigned = assignedReceiver
                    ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned) { device in
                        session.receptionIssue(channel.frequency, mode: .weather, receiver: device, antenna: antenna) == nil
                    }
                    if receiverChoice.showsSDRplayInput(in: session, assigned: assigned, candidate: receiver) {
                        SDRplayAntennaPicker(antenna: $antenna).pickerStyle(.menu).disabled(listening)
                    }
                    Spacer()
                    ReceiverSquelchButton(session: session, device: assigned ?? receiver, mode: .weather)
                }
            } else {
                KenwoodDigitalControls(input: kenwoodInput, portID: $kenwoodPortID, audioID: $kenwoodAudioID, receiveMode: .nfm)
            }
            HStack {
                Text(statusLine).font(.callout).foregroundStyle(recording ? Color.red : Color.secondary)
                Spacer()
                if #available(macOS 26.0, *) {
                    Toggle("Live Transcript", isOn: Binding(get: { liveEnabled }, set: { enabled in
                        if enabled {
                            page = .recordings
                            startLiveTranscript()
                        }
                        else { stopLiveTranscript() }
                    }))
                    .toggleStyle(.button)
                    .disabled(!liveEnabled && (!listening || liveTask != nil || transcriptionTask != nil))
                }
                Button(recording ? "Stop & Save" : "Record", systemImage: recording ? "stop.circle" : "record.circle") {
                    if recording { finishRecording() }
                    else {
                        page = .recordings
                        beginRecording()
                    }
                }
                .disabled(!recording && (!listening || saving))
            }
        }
    }

    private var statusLine: String {
        if let recordingChannel { return "Recording \(recordingChannel.name) to WAV" }
        if saving { return "Saving recording…" }
        if retuneReceiver != nil || retuneKenwood { return "Switching to \(channel.name)…" }
        if usesKenwood {
            if listening { return kenwoodInput.status }
            return receiverStatus ?? (canStart ? "Ready to listen on \(channel.frequencyLabel) MHz." : "Select the Kenwood USB radio and audio input.")
        }
        if listening { return session.noaaWeatherStatus }
        if let other = session.noaaWeatherChannelID { return "Stopping WX\(other)…" }
        if session.scanning && receiver == nil { return "Choose a free receiver to listen to \(channel.name)." }
        if let receiverStatus { return receiverStatus }
        return receiver == nil ? "Connect a compatible receiver to listen." : "Ready to listen on \(channel.frequencyLabel) MHz."
    }

    private var recordingsPane: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if studio { StudioSectionHeader(title: "Recordings", symbol: "waveform") }
                else { Text("Recordings").font(.headline) }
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
            .studioDetailList(studio)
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
                let title = showLive ? "Live Transcript" : "Transcript"
                if studio { StudioSectionHeader(title: title, symbol: "captions.bubble") }
                else { Text(title).font(.headline) }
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
        .padding(.leading, studio ? 0 : 8)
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

    private func channelChanged() {
        stopPlayback()
        alertReceptionID = nil
        receiverChoice.interruption = nil
        receiverStatus = nil
        error = nil
        selection = nil
        transcript = ""
        showLive = false
        liveParagraphs = []
        livePartial = ""
        liveEnabled = false
        liveTask?.cancel()
        finishRecording()
        reloadRecordings()

        if usesKenwood, kenwoodInput.active {
            retuneKenwood = true
            kenwoodInput.stop()
            return
        }
        if awaitingReceiver, let activeChannel = session.noaaWeatherChannelID,
           activeChannel != channel.id, let assigned = assignedReceiver {
            retuneReceiver = assigned
            session.stopNOAAWeather(channelID: activeChannel)
        }
    }

    private func startReception(continuingOn priorReceiver: RadioDevice? = nil) {
        let selected = channel
        if usesKenwood {
            guard !kenwoodInput.active, canStart else { return }
            beginReception(selected, receiverID: nil, continuing: false)
            return
        }
        let receiver = session.receiverForDigitalReception(.noaaWeather(selected.id), frequency: selected.frequency,
                                                           mode: .weather, requestedID: priorReceiver?.id ?? receiverChoice.requestedID,
                                                           antenna: antenna)
        guard let receiver else {
            receiverStatus = "Choose a compatible receiver to listen to \(selected.name)."
            return
        }
        receiverChoice.run(on: receiver, session: session, continuing: priorReceiver != nil) { id in
            guard channel.id == selected.id else { return }
            beginReception(selected, receiverID: id, continuing: priorReceiver != nil)
        }
    }

    private func beginReception(_ selected: WeatherChannel, receiverID: UInt32?, continuing: Bool) {
        stopPlayback()
        receiverStatus = nil
        if !continuing { error = nil }
        let capture = capture
        let liveAudio = liveAudio
        let decoder = SAMEDecoder()
        let receptionID = UUID()
        alertReceptionID = receptionID
        let receiveAudio: @Sendable ([Float], Date) -> Void = { samples, receivedAt in
            capture.append(samples)
            liveAudio.append(samples)
            let events = decoder.ingest(samples)
            guard !events.isEmpty else { return }
            Task { @MainActor in
                guard alertReceptionID == receptionID else { return }
                for event in events { handleAlert(event, source: selected, receivedAt: receivedAt) }
            }
        }
        if usesKenwood {
            kenwoodInput.start(session: session, owner: .noaaWeather, mode: selected.name,
                               frequency: selected.frequency, portID: kenwoodPortID, audioID: kenwoodAudioID,
                               receiveMode: .nfm, receive: receiveAudio)
            awaitingReceiver = kenwoodInput.active
        } else {
            awaitingReceiver = session.startNOAAWeather(selected, receiverID: receiverID, antenna: antenna, onAudio: receiveAudio)
        }
        if !awaitingReceiver {
            alertReceptionID = nil
            receiverStatus = usesKenwood ? kenwoodInput.status : session.noaaWeatherStatus
        }
    }

    private func stopReception() {
        alertReceptionID = nil
        retuneReceiver = nil
        retuneKenwood = false
        awaitingReceiver = false
        finishRecording()
        stopLiveTranscript()
        if usesKenwood {
            kenwoodInput.stop()
            receiverStatus = "Reception stopped."
        } else if let activeChannel = session.noaaWeatherChannelID {
            receiverStatus = "Reception stopped."
            session.stopNOAAWeather(channelID: activeChannel)
        }
    }

    private func handleAlert(_ event: SAMEDecoder.Event, source: WeatherChannel, receivedAt: Date) {
        guard case .alert(let header) = event else {
            if alertRecordingLimit != nil { finishRecording() }
            return
        }
        let alert = WeatherRadioAlert(header: header, channelID: source.id, receivedAt: receivedAt)
        guard !alerts.contains(where: {
            $0.channelID == source.id && $0.header.raw == header.raw && $0.issuedAt == alert.issuedAt
        }) else { return }
        alerts.insert(alert, at: 0)
        if alerts.count > 200 { alerts.removeLast() }
        if let data = try? JSONEncoder().encode(alerts) { alertHistory = data }

        guard !header.isTest, let expiration = alert.expiresAt, expiration > receivedAt,
              let areas = WeatherRadioAlert.areaCodes(alertAreas), header.matches(areas) else { return }
        if alertSound { WeatherRadioAlertSound.play() }
        if recordAlerts && !recording && !saving {
            beginRecording(automatic: true)
        }
        if alertNotifications { notify(alert) }
    }

    private func notify(_ alert: WeatherRadioAlert) {
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = alert.header.title
            content.body = "NOAA WX\(alert.channelID) · SAME areas \(alert.header.areas.joined(separator: ", "))"
            content.threadIdentifier = "weather-radio-alerts"
            do {
                try await center.add(UNNotificationRequest(identifier: alert.id.uuidString, content: content, trigger: nil))
            } catch {
                SkywaveLog.failure(.app, "Weather radio notification delivery failed.", error)
            }
        }
    }

    private func beginRecording(automatic: Bool = false) {
        error = nil
        do {
            try capture.start(channel: channel)
            recordingChannel = channel
            transcribeRecording = liveEnabled || automatic
            if automatic {
                alertRecordingLimit = Task {
                    do { try await Task.sleep(for: .seconds(180)) }
                    catch { return }
                    finishRecording()
                }
            }
        } catch {
            self.error = "Couldn’t start recording. \(error.localizedDescription)"
        }
    }

    private func finishRecording() {
        guard let recordingChannel else { return }
        alertRecordingLimit?.cancel()
        alertRecordingLimit = nil
        let shouldTranscribe = transcribeRecording
        transcribeRecording = false
        self.recordingChannel = nil
        saving = true
        Task {
            defer { saving = false }
            do {
                let saved = try await capture.finish()
                if channel.id == recordingChannel.id {
                    reloadRecordings()
                    selection = saved.recording.id
                }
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
        do { clips = try WeatherRadioRecording.list(in: recordingsFolder(channel)) }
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
        let channelID = channel.id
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
                    guard !Task.isCancelled, channel.id == channelID else { return }
                    liveReady = true
                    transcribeNextClip()
                } update: { text, final in
                    guard !Task.isCancelled, channel.id == channelID else { return }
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
