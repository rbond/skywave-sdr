import AVKit
import SwiftUI

struct BroadcastTVView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @AppStorage("BroadcastTVRFChannel") private var savedChannel = 34
    @AppStorage("BroadcastTVRuntime") private var runtimePath = ""
    @State private var choice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @State private var player = AVQueuePlayer()
    @State private var programs: [BroadcastTVProgram] = []
    @State private var selectedProgram: Int?
    @State private var signal: BroadcastTVSignal?
    @State private var folder: URL?
    @State private var job: BroadcastTVJob?
    @State private var watchingLive = false
    @State private var liveProgram = ""
    @StateObject private var livePlayback = BroadcastTVLivePlayback()
    @State private var scanResults: [BroadcastTVChannel] = []
    @State private var scannedCount: Int?
    @State private var showingScanResults = false
    @State private var closing = false
    @State private var status = "Choose an RF channel and capture a short TV preview."

    init(session: RadioSession, scanResults: [BroadcastTVChannel] = []) {
        self.session = session
        _scanResults = State(initialValue: scanResults)
        _showingScanResults = State(initialValue: !scanResults.isEmpty)
    }

    private let owner = "Broadcast TV"
    private var channel: Int { BroadcastTV.channels.contains(savedChannel) ? savedChannel : 34 }
    private var decoder: BroadcastTVDecoder {
        BroadcastTVDecoder(runtime: runtimePath.isEmpty ? BroadcastTV.defaultRuntime : URL(fileURLWithPath: runtimePath))
    }
    private var device: RadioDevice? {
        session.receiverForExternalReception(owner, requestedID: choice.requestedID, compatible: BroadcastTV.compatible)
    }
    private var receiverBlocker: String? {
        if !decoder.isAvailable {
            return "ATSC decoder unavailable. Use Decoder Folder to select a folder containing bin/python, bin/ffmpeg, and bin/ffprobe."
        }
        if device == nil {
            if session.scanning { return "Choose an available RSP2pro or stop the service using it before starting Broadcast TV." }
            return "Connect an RSP2pro and close any other SDR app using it."
        }
        return nil
    }
    private var canUseReceiver: Bool { receiverBlocker == nil }

    private var activity: String {
        if scannedCount != nil { return "Scanning" }
        if watchingLive { return "Live session" }
        if job != nil { return "Preparing" }
        return player.currentItem == nil ? "Idle" : "Preview"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 15) {
            HStack {
                if studio {
                    StudioMapTitle(title: owner, symbol: "tv",
                                   subtitle: "ATSC 1.0 · " + (scanResults.isEmpty ? "Over-the-air television" : scanResultCount),
                                   status: activity, active: job != nil || player.currentItem != nil)
                } else {
                    Label(owner, systemImage: "tv").font(.title2.bold())
                    Text("ATSC 1.0").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Scan Channels", systemImage: "magnifyingglass", action: requestScan)
                    .disabled(job != nil || !canUseReceiver)
                    .help("Scan physical RF channels 2–36 using the selected receiver and antenna.")
                Button("Decoder Folder…", action: chooseRuntime).disabled(job != nil)
            }
            .studioToolPanel(studio)

            HStack(spacing: studio ? 9 : 14) {
                ServiceReceiverPicker(session: session, choice: $choice, assigned: session.externalReceiver(for: owner),
                                      compatible: BroadcastTV.compatible)
                Picker("Input", selection: $antenna) {
                    Text("Antenna A").tag(ReceiverAntenna.a)
                    Text("Antenna B").tag(ReceiverAntenna.b)
                }
                .fixedSize().disabled(job != nil)
                Picker("RF channel", selection: Binding(get: { channel }, set: { selectChannel($0) })) {
                    ForEach(BroadcastTV.channels, id: \.self) { channel in
                        Text("\(channel) · \(BroadcastTV.frequency(for: channel) / 1_000_000) MHz").tag(channel)
                    }
                }
                .fixedSize().disabled(job != nil)
                Spacer()
                if let job {
                    if watchingLive { Button("Go Live", action: livePlayback.goLive) }
                    Button(scannedCount != nil ? "Stop Scan" : watchingLive ? "Stop" : "Cancel") {
                        if watchingLive { player.pause() }
                        job.cancel()
                    }
                } else {
                    Button("Capture & Play") { requestCapture(live: false) }
                        .disabled(!canUseReceiver)
                    Button("Watch Live") { requestCapture(live: true) }
                        .buttonStyle(.borderedProminent)
                        .tint(studio ? StudioDeskColors.accent : nil)
                        .disabled(!canUseReceiver)
                }
            }
            .studioToolPanel(studio)

            if job == nil, let receiverBlocker {
                HStack(alignment: .top, spacing: 10) {
                    Label(receiverBlocker, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                    if !runtimePath.isEmpty && !decoder.isAvailable &&
                        BroadcastTVDecoder(runtime: BroadcastTV.defaultRuntime).isAvailable {
                        Button("Use Default Decoder") { runtimePath = "" }
                    } else if decoder.isAvailable && !session.scanning && device == nil {
                        Button("Check Receiver") { session.radio.discover() }
                    }
                }
                .font(.callout)
            }

            HStack(alignment: .top, spacing: studio ? 10 : 15) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("TV channel list", selection: $showingScanResults) {
                        Text("Programs").tag(false)
                        Text("Scan Results").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    HStack {
                        if studio { Text("Live program").font(.callout) }
                        TextField("Live program", text: $liveProgram, prompt: Text("Auto"))
                            .help("Enter a program number for Watch Live, or leave blank to use the current preview program or Auto.")
                            .disabled(job != nil)
                    }
                    ScrollView {
                        if showingScanResults {
                            scanResultList
                        } else {
                            VStack(spacing: 6) {
                                if programs.isEmpty {
                                    Text("Capture a preview to see its programs.")
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                ForEach(programs) { program in
                                    Button {
                                        play(program)
                                    } label: {
                                        Label(program.title, systemImage: program.id == selectedProgram ? "play.tv.fill" : "tv")
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .disabled(job != nil)
                                }
                            }
                        }
                    }
                    Button("Open IQ Capture…", action: openCapture).disabled(job != nil || !decoder.isAvailable)
                }
                .frame(width: 200)
                .studioToolPanel(studio)

                BroadcastTVScreen(player: player)
                    .frame(minHeight: studio ? 230 : 320)
            }

            HStack(alignment: .top, spacing: 10) {
                if studio {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(StudioDeskColors.highlight)
                        .accessibilityHidden(true)
                }
                if job != nil && scannedCount == nil { ProgressView().controlSize(.small) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(watchingLive && livePlayback.streamURL != nil ? livePlayback.status : status)
                        .fontWeight(studio ? .medium : nil)
                    if let scannedCount {
                        ProgressView(value: Double(scannedCount), total: Double(BroadcastTV.channels.count)) {
                            Text("\(scannedCount) of \(BroadcastTV.channels.count) RF channels checked")
                        }
                        .controlSize(.small)
                    }
                    if let signal {
                        Text("\(signal.detected ? "ATSC pilot detected" : "No clear ATSC pilot") · \(signal.pilotDB, specifier: "%.1f") dB above nearby signal")
                            .foregroundStyle(.secondary)
                        if let errors = signal.packetErrorPercent {
                            Text("Transport packets with errors · \(errors, specifier: "%.1f")%").foregroundStyle(.secondary)
                            if errors >= 5 {
                                Text("Reception errors may affect picture and sound.").foregroundStyle(.secondary)
                            }
                        }
                    }
                    if watchingLive, livePlayback.streamURL != nil, let livePacketErrors = livePlayback.packetErrorPercent {
                        Text("Recent transport packets with errors · \(livePacketErrors, specifier: "%.1f")%")
                            .foregroundStyle(.secondary)
                    }
                    Text("Use a UHF TV antenna for RF 14–36, or a VHF-capable TV antenna for RF 2–13.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .font(.callout)
            .studioToolPanel(studio)
        }
        .padding(studio ? 12 : 20)
        .frame(minWidth: 880, minHeight: 535)
        .onAppear {
            closing = false
            antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna
        }
        .task {
            // Receiver Desk may be closed. Keep this window's receiver picker
            // and buttons in sync when asynchronous USB discovery finishes.
            while !Task.isCancelled {
                session.updateReceiverSelection(session.radio.snapshot().devices)
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
            }
        }
        .onChange(of: livePlayback.problem) { _, problem in
            if watchingLive, problem != nil { job?.cancel() }
        }
        .onDisappear {
            livePlayback.stop()
            closing = true
            job?.cancel()
            player.pause()
            player.replaceCurrentItem(with: nil)
            if job == nil { clearCapture() }
        }
        .studioToolWindow()
    }

    private var scanResultList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if scanResults.isEmpty {
                Text(scannedCount == nil ? "Scan for receivable ATSC 1.0 channels." : "Waiting for the first decodable channel…")
                    .foregroundStyle(.secondary)
            } else {
                Text("Select a program, then choose Watch Live.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(scanResults) { result in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("RF \(result.number) · \(result.frequencyMHz) MHz").font(.caption.bold())
                            .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                        ForEach(result.programs) { program in
                            Button {
                                selectChannel(result.number, program: program.id)
                            } label: {
                                Label(program.title, systemImage: channel == result.number && Int(liveProgram) == program.id ? "checkmark.circle.fill" : "tv")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .disabled(job != nil)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func selectChannel(_ number: Int, program: Int? = nil) {
        if channel != number {
            clearCapture()
            signal = nil
            savedChannel = number
        }
        liveProgram = program.map(String.init) ?? ""
        status = "Selected RF \(number)" + (program.map { " · Program \($0)" } ?? "")
    }

    private func requestScan() {
        guard canUseReceiver, let device, job == nil else { return }
        choice.run(on: device, session: session) { receiverID in
            guard let receiverID else { return }
            scan(receiverID: receiverID)
        }
    }

    private func scan(receiverID: UInt32) {
        guard !closing, job == nil, canUseReceiver else { return }
        clearCapture()
        signal = nil
        scanResults = []
        showingScanResults = true
        scannedCount = 0
        let decoder = decoder
        let inputAntenna = antenna
        let work = BroadcastTVJob()
        job = work
        status = "Waiting for the receiver…"
        Task {
            defer {
                scannedCount = nil
                finish()
            }
            do {
                let folder = try makeWorkFolder()
                let iq = folder.appendingPathComponent("scan.iq")
                try work.checkCancellation()
                guard let radio = session.radio as? ReceiverRadio,
                      await session.releaseForExternalReceiver(owner, receiverID: receiverID,
                                                               compatible: BroadcastTV.compatible) else {
                    throw RadioError.message("The selected TV receiver is unavailable. Stop the other service and try again.")
                }
                defer {
                    session.restoreAfterExternalReceiver(owner)
                    session.radio.discover()
                }
                for (index, number) in BroadcastTV.channels.enumerated() {
                    try work.checkCancellation()
                    let frequency = BroadcastTV.frequency(for: number)
                    session.updateExternalReceiverFrequency(frequency, for: owner)
                    status = "Scanning RF \(number) · \(frequency / 1_000_000) MHz"
                    try await work.capture(radio: radio, device: receiverID, antenna: inputAntenna,
                                           frequency: frequency, to: iq, seconds: BroadcastTV.scanSeconds)
                    _ = try await decoder.decode(iq, in: folder, job: work, measureSignal: false)
                    let programs = try await decoder.programs(in: folder, job: work, scanning: true)
                    try work.checkCancellation()
                    if !programs.isEmpty {
                        scanResults.append(BroadcastTVChannel(number: number, programs: programs))
                    }
                    scannedCount = index + 1
                }
                status = scanResults.isEmpty ? "Scan complete. No decodable ATSC 1.0 channels found." : "Scan complete. \(scanResultCount)."
            } catch is CancellationError {
                status = "Scan stopped. \(scanResultCount)."
            } catch {
                show(error)
            }
        }
    }

    private var scanResultCount: String {
        let count = scanResults.count
        return "\(count) RF \(count == 1 ? "channel" : "channels") found"
    }

    private func requestCapture(live: Bool) {
        guard let device, job == nil else { return }
        let entry = liveProgram.trimmingCharacters(in: .whitespacesAndNewlines)
        let program = entry.isEmpty ? selectedProgram : Int(entry)
        if live, !entry.isEmpty, program.map({ (1...65_535).contains($0) }) != true {
            status = "Enter a program number from 1 to 65535, or leave it blank for Auto."
            return
        }
        choice.run(on: device, session: session) { receiverID in
            guard let receiverID else { return }
            if live { watch(receiverID: receiverID, program: program) }
            else { start(receiverID: receiverID) }
        }
    }

    private func watch(receiverID: UInt32, program: Int?) {
        guard job == nil, decoder.isAvailable else { return }
        clearCapture()
        signal = nil
        let decoder = decoder
        let selectedChannel = channel
        let frequency = BroadcastTV.frequency(for: selectedChannel)
        let inputAntenna = antenna
        let work = BroadcastTVJob()
        job = work
        watchingLive = true
        status = "Waiting for the receiver…"
        Task {
            defer {
                watchingLive = false
                clearCapture()
                finish()
            }
            do {
                let folder = try makeWorkFolder()
                try work.checkCancellation()
                guard let radio = session.radio as? ReceiverRadio,
                      await session.releaseForExternalReceiver(owner, receiverID: receiverID, frequency: frequency,
                                                               compatible: BroadcastTV.compatible) else {
                    throw RadioError.message("The selected TV receiver is unavailable. Stop the other service and try again.")
                }
                defer { session.restoreAfterExternalReceiver(owner) }
                let label = "RF \(selectedChannel)" + (program.map { " · Program \($0)" } ?? "")
                status = "Looking for a TV signal · \(label)"
                try work.checkCancellation()
                try await livePlayback.start(player: player, folder: folder, label: label)
                defer { livePlayback.stop() }
                try work.checkCancellation()
                try await work.stream(radio: radio, device: receiverID, antenna: inputAntenna,
                                      frequency: frequency, program: program,
                                      decoder: decoder, folder: folder)
            } catch is CancellationError {
                status = livePlayback.problem ?? "Live TV stopped."
            } catch {
                show(error)
            }
        }
    }

    private func openCapture() {
        let panel = NSOpenPanel()
        panel.message = "Choose 8 MS/s signed 16-bit interleaved IQ captured at the TV channel center."
        if panel.runModal() == .OK, let url = panel.url { start(input: url) }
    }

    private func chooseRuntime() {
        let panel = NSOpenPanel()
        panel.message = "Choose the environment folder containing bin/python, bin/ffprobe and bin/ffmpeg."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if FileManager.default.fileExists(atPath: decoder.runtime.path) {
            panel.directoryURL = decoder.runtime
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard BroadcastTVDecoder(runtime: url).isAvailable else {
            status = "The selected decoder folder is missing an executable Python, FFmpeg, or FFprobe."
            return
        }
        runtimePath = url.path
    }

    private func start(receiverID: UInt32? = nil, input: URL? = nil) {
        guard job == nil, decoder.isAvailable else { return }
        clearCapture()
        showingScanResults = false
        signal = nil
        let decoder = decoder
        let selectedChannel = channel
        let inputAntenna = antenna
        let work = BroadcastTVJob()
        job = work
        status = receiverID == nil ? "Opening IQ capture…" : "Waiting for the receiver…"
        Task {
            defer { finish() }
            do {
                let folder = try makeWorkFolder()
                let iq = input ?? folder.appendingPathComponent("capture.iq")
                if let receiverID {
                    try await capture(on: receiverID, antenna: inputAntenna, channel: selectedChannel, to: iq, job: work)
                }
                try work.checkCancellation()
                status = "Decoding ATSC 1.0…"
                let secured = input?.startAccessingSecurityScopedResource() == true
                defer { if secured { input?.stopAccessingSecurityScopedResource() } }
                signal = try await decoder.decode(iq, in: folder, job: work)
                if input == nil { try? FileManager.default.removeItem(at: iq) }
                status = "Reading TV programs…"
                programs = try await decoder.programs(in: folder, job: work)
                guard let program = programs.first else {
                    status = signal?.detected == true ? "Signal detected, but no TV programs decoded." : "No ATSC 1.0 program decoded."
                    return
                }
                try await prepare(program, in: folder, decoder: decoder, job: work)
            } catch {
                show(error)
            }
        }
    }

    private func capture(on receiverID: UInt32, antenna: ReceiverAntenna, channel: Int, to iq: URL,
                         job: BroadcastTVJob) async throws {
        try job.checkCancellation()
        let frequency = BroadcastTV.frequency(for: channel)
        guard let radio = session.radio as? ReceiverRadio,
              await session.releaseForExternalReceiver(owner, receiverID: receiverID, frequency: frequency,
                                                       compatible: BroadcastTV.compatible) else {
            throw RadioError.message("The selected TV receiver is unavailable. Stop the other service and try again.")
        }
        defer { session.restoreAfterExternalReceiver(owner) }
        status = "Capturing RF channel \(channel) on \(antenna.label)…"
        try await job.capture(radio: radio, device: receiverID, antenna: antenna, frequency: frequency, to: iq)
    }

    private func play(_ program: BroadcastTVProgram) {
        guard job == nil, let folder else { return }
        let work = BroadcastTVJob()
        job = work
        Task {
            defer { finish() }
            do {
                try await prepare(program, in: folder, decoder: decoder, job: work)
            }
            catch { show(error) }
        }
    }

    private func prepare(_ program: BroadcastTVProgram, in folder: URL, decoder: BroadcastTVDecoder,
                         job: BroadcastTVJob) async throws {
        status = "Preparing \(program.title)…"
        let movie: URL
        do {
            movie = try await decoder.prepare(program, in: folder, job: job)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            SkywaveLog.failure(.decoder, "TV conversion failed.", error)
            throw RadioError.message("Decoded the program list, but could not play \(program.title) from this capture.")
        }
        let asset = AVURLAsset(url: movie)
        let duration = try await asset.load(.duration).seconds
        guard duration > 0, duration <= Double(BroadcastTV.captureSeconds + 1),
              try await asset.load(.isPlayable), try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw RadioError.message("The signal decoded a program list, but \(program.title) did not contain playable video.")
        }
        try job.checkCancellation()
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        selectedProgram = program.id
        status = "Preview ready · \(program.title)"
        player.play()
    }

    private func show(_ error: Error) {
        if !(error is CancellationError) { SkywaveLog.failure(.decoder, "Broadcast TV operation failed.", error) }
        status = error is CancellationError ? "TV preview cancelled." : error.localizedDescription
    }

    private func finish() {
        job = nil
        if closing || programs.isEmpty { clearCapture() }
    }

    private func makeWorkFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SkywaveTV-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        self.folder = folder
        return folder
    }

    private func clearCapture() {
        livePlayback.stop()
        player.pause()
        player.removeAllItems()
        selectedProgram = nil
        programs = []
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }
}

/// Layout changes decorate the player without replacing the AVPlayerView that
/// owns the transport controls, fullscreen presentation and picture in picture.
struct BroadcastTVScreen: View {
    @Environment(\.studioMapDetail) private var studio
    let player: AVPlayer
    // AVPlayer changes its current item in place while the owner publishes status.
    let hasItem: Bool

    init(player: AVPlayer) {
        self.player = player
        hasItem = player.currentItem != nil
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        ZStack {
            shape.fill(studio && !hasItem ? StudioDeskColors.scope : Color.black)
            if hasItem {
                BroadcastTVPlayerView(player: player).clipShape(shape)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "tv").font(.system(size: 34))
                    Text("Over-the-air TV").font(.headline)
                    Text("Watch continuously from a USB receiver, or capture a short preview.")
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding()
            }
        }
        .overlay { if studio { shape.strokeBorder(StudioDeskColors.border).allowsHitTesting(false) } }
    }
}
