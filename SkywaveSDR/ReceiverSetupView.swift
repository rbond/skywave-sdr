import Combine
import SwiftUI

struct ReceiverSetupView: View {
    @ObservedObject var session: RadioSession
    @State private var receiver = RadioSnapshot()
    @State private var checking = false
    @State private var lastDiscovery = Date.distantPast
    @State private var showDemo = false
    @Environment(\.openWindow) private var openWindow

    private var sweeping: Bool { session.activeBand == .fullFM }
    private var candidates: [SetupFMCandidate] {
        guard let sweep = session.fullFMSpectrum else { return [] }
        return SetupFMCandidate.from(sweep)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label("Receiver Setup", systemImage: "cable.connector").font(.largeTitle.bold())
                Text("Connect your USB receiver, find a strong FM signal, and listen.")
                    .foregroundStyle(.secondary)
                hardware
                findStation
                DisclosureGroup("Try a demo without hardware", isExpanded: $showDemo) {
                    if showDemo { ReceiverDemoView() }
                }
            }
            .padding(24)
        }
        .frame(minWidth: 690, minHeight: 590)
        .task {
            receiver = session.radio.snapshot()
            if !receiver.running && receiver.devices.isEmpty { checkHardware() }
        }
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
            receiver = session.radio.snapshot()
            session.updateReceiverSelection(receiver.devices)
            if !receiver.running, !session.scanning, receiver.devices.isEmpty,
               Date().timeIntervalSince(lastDiscovery) >= 3 {
                checkHardware()
            }
        }
    }

    private var hardware: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("1. Check your receiver", systemImage: "checkmark.circle").font(.headline)
                    Spacer()
                    Button("Check Again") { checkHardware() }
                        .disabled(session.scanning || checking)
                }
                if receiver.devices.isEmpty {
                    Text(checking ? "Looking for USB receivers…" : "No receiver detected")
                        .font(.subheadline.weight(.medium))
                    Text("Plug in an RTL-SDR or SDRplay RSP2pro. If it’s already connected, quit other SDR apps and check again.")
                        .foregroundStyle(.secondary).font(.callout)
                } else {
                    Picker("USB receiver", selection: Binding(get: { session.selectedDevice }, set: session.selectReceiver)) {
                        ForEach(receiver.devices) { Text($0.name).tag($0.id) }
                    }
                    .disabled(receiver.running || session.scanning)
                    if receiver.devices.count > 1 {
                        ForEach(receiver.devices) { device in
                            HStack {
                                Text(device.name)
                                Spacer()
                                Text(receiverRole(device)).foregroundStyle(.secondary)
                            }
                            .font(.callout)
                        }
                    }
                    if session.listeningReceiver?.family == .sdrplay {
                        Picker("Antenna input", selection: Binding(get: { session.selectedAntenna }, set: session.selectAntenna)) {
                            ForEach(ReceiverAntenna.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .disabled(receiver.running || session.scanning)
                    }
                    Text(receiver.running && !receiver.spectrum.isEmpty ? "Samples are arriving from the receiver." : "Receiver detected. Run Find FM Stations to verify reception.")
                        .foregroundStyle(.secondary).font(.callout)
                }
                Text(receiver.status).font(.caption).foregroundStyle(.secondary)
            }
            .padding(5)
        }
    }

    private func receiverRole(_ device: RadioDevice) -> String {
        if session.externalReceiverDevice?.id == device.id { return session.externalReceiverName ?? "In use" }
        if session.backgroundScanReceiver?.id == device.id { return "Background scan" }
        if session.selectedDevice == device.id { return receiver.running ? "Listening" : "Selected for listening" }
        return "Available"
    }

    private var findStation: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("2. Find your first station", systemImage: "dot.radiowaves.left.and.right").font(.headline)
                    Spacer()
                    if sweeping {
                        Button("Stop Sweep", action: session.cancelScan)
                    } else {
                        Button("Find FM Stations", action: session.refreshFullFMSpectrum)
                            .buttonStyle(.borderedProminent)
                            .disabled(receiver.devices.isEmpty || session.scanning ||
                                      (session.listeningReceiver?.family == .sdrplay && session.selectedAntenna == .highZ))
                    }
                }
                Text("Skywave measures the FM band once. Listening pauses during the sweep.")
                    .foregroundStyle(.secondary).font(.callout)
                if session.listeningReceiver?.family == .sdrplay && session.selectedAntenna == .highZ {
                    Text("Choose Antenna A or B to scan broadcast FM.").font(.callout).foregroundStyle(.secondary)
                }
                if sweeping {
                    ProgressView(value: session.fullFMProgress)
                    Text(session.fullFMStatus).font(.caption)
                } else if let sweep = session.fullFMSpectrum {
                    if candidates.isEmpty {
                        Text("No strong candidates in the last sweep. Try a different antenna position and scan again.")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                    ForEach(candidates) { candidate in
                        HStack {
                            Text(String(format: "%.1f MHz", Double(candidate.id) / 1_000_000))
                                .font(.headline.monospacedDigit())
                            Text(String(format: "+%.0f dB above nearby noise", candidate.margin))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Listen") {
                                session.listen(candidate.id)
                                openWindow(id: "receiver")
                            }
                            .disabled(session.scanning || receiver.devices.isEmpty)
                        }
                        .padding(.vertical, 3)
                    }
                    Text("Last sweep at \(sweep.capturedAt.formatted(date: .omitted, time: .standard)). Peaks are candidates until you listen.")
                        .foregroundStyle(.secondary).font(.caption)
                    Text(session.fullFMStatus).foregroundStyle(.secondary).font(.caption)
                } else {
                    Text(session.fullFMStatus).foregroundStyle(.secondary).font(.caption)
                }
            }
            .padding(5)
        }
    }

    private func checkHardware() {
        lastDiscovery = Date()
        checking = true
        session.radio.discover()
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            checking = false
        }
    }
}

private struct ReceiverDemoView: View {
    @State private var frequency = 94.9
    @State private var playback: RadioAudio?
    @State private var sampleIndex = 0
    @State private var stats = AudioBufferStats()
    @State private var error: String?
    private let demoStations = [88.7, 94.9, 101.3]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Simulated FM stations · sample audio generated in the app")
                .font(.caption).foregroundStyle(.secondary)
            SpectrumView(bins: demoSpectrum).frame(height: 104)
                .accessibilityLabel("Simulated FM signal")
            HStack {
                Picker("Demo frequency", selection: $frequency) {
                    ForEach(demoStations, id: \.self) { Text(String(format: "%.1f MHz", $0)).tag($0) }
                }
                .onChange(of: frequency) {
                    playback?.flush()
                    sampleIndex = 0
                    stats = AudioBufferStats()
                }
                Spacer()
                Button(playback == nil ? "Play Demo" : "Stop Demo") {
                    if playback == nil { start() }
                    else { stop() }
                }
                Button(stats.replaying ? "Go Live" : "Replay") {
                    if stats.replaying { playback?.goLive() }
                    else { playback?.startReplay() }
                }
                .disabled(stats.historySeconds == 0 || playback == nil)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        }
        .padding(.top, 8)
        .onReceive(Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()) { _ in feedAudio() }
        .onDisappear { stop() }
    }

    private var demoSpectrum: [Float] {
        let station = demoStations.firstIndex(of: frequency) ?? 0
        return (0..<256).map { bin in
            let distance = Double(bin - 128)
            let peak = 55 * exp(-distance * distance / Double(70 + station * 35))
            return Float(-84 + peak + 3 * sin(Double(bin) * 2.7))
        }
    }

    private func start() {
        let audio = RadioAudio(replaySeconds: 60)
        do {
            try audio.start()
            playback = audio
            sampleIndex = 0
            error = nil
            feedAudio()
        } catch { self.error = error.localizedDescription }
    }

    private func stop() {
        playback?.stop()
        playback = nil
        stats = AudioBufferStats()
    }

    private func feedAudio() {
        guard let playback else { return }
        stats = playback.stats()
        let frames = max(0, 14_400 - stats.queuedFrames)
        guard frames > 0 else { return }
        let base = [220.0, 330.0, 440.0][demoStations.firstIndex(of: frequency) ?? 0]
        var samples: [Float] = []
        samples.reserveCapacity(frames * 2)
        for frame in sampleIndex..<(sampleIndex + frames) {
            let time = Double(frame) / 48_000
            let envelope = 0.25 + 0.75 * pow(sin(time * .pi * 0.8), 2)
            let phase = 2 * .pi * base * time
            samples.append(Float(envelope * (sin(phase) + 0.2 * sin(phase * 1.5))))
            samples.append(Float(envelope * (sin(phase) + 0.2 * sin(phase * 2))))
        }
        sampleIndex += frames
        playback.write(samples, volume: 0.14)
    }
}
