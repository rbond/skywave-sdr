import AppKit
import Combine
import Darwin
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct GOESWeatherView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var playbackTimer = Timer.publish(every: 0.65, on: .main, in: .common).autoconnect()
    @State private var refreshTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @ObservedObject var session: RadioSession
    @StateObject private var receiver: GOESWeatherReceiver
    @AppStorage("GOESSatDumpPath") private var satDumpPath = ""
    @State private var gain = 40.0
    @State private var settingsExpanded = false
    @State private var series = ""
    @State private var frameIndex = 0
    @State private var playing = false
    @State private var preview: NSImage?
    @State private var previewFailed = false

    init(session: RadioSession, archive: URL? = nil, settingsExpanded: Bool = false) {
        self.session = session
        _receiver = StateObject(wrappedValue: GOESWeatherReceiver(archive: archive))
        _settingsExpanded = State(initialValue: settingsExpanded)
    }

    private var executable: URL? { GOESSatDump.executable(preferredPath: satDumpPath) }
    private var device: RadioDevice? {
        session.receiverForExternalReception("GOES Satellite Weather", requestedID: receiverChoice.requestedID) { GOESWeatherReceiver.supports($0, in: session) }
    }
    private var usesSDRplay: Bool {
        (session.externalReceiver(for: "GOES Satellite Weather") ?? device)?.family == .sdrplay
    }
    private var frames: [GOESFrame] { receiver.series[series] ?? [] }
    private var frame: GOESFrame? { frames.indices.contains(frameIndex) ? frames[frameIndex] : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 9 : 12) {
            header
            setup
            gallery
            if !receiver.log.isEmpty {
                DisclosureGroup {
                    ScrollView {
                        Text(receiver.log).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 78)
                } label: {
                    if studio { StudioSectionHeader(title: "Decoder Output", symbol: "terminal") }
                    else { Text("Decoder Output") }
                }
                .font(.caption)
                .studioToolPanel(studio, padding: 8)
            }
        }
        .padding(studio ? 16 : 20).frame(minWidth: 820, minHeight: 590)
        .onAppear {
            antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna
            receiver.openArchive()
        }
        .onDisappear { receiver.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in receiver.stop() }
        .onReceive(refreshTimer) { _ in receiver.refresh() }
        .onReceive(playbackTimer) { _ in
            if playing, frames.count > 1 { frameIndex = (frameIndex + 1) % frames.count }
        }
        .onChange(of: receiver.series) { previous, current in
            let latest = frameIndex >= (previous[series]?.count ?? 1) - 1
            let shown = previous[series].flatMap { $0.indices.contains(frameIndex) ? $0[frameIndex] : nil }
            if current[series] == nil {
                series = current.keys.sorted().first { $0.contains("Full Disk") && $0.hasSuffix("Band 13") }
                    ?? current.keys.sorted().first ?? ""
            }
            if (playing || !latest), let shown, let index = frames.firstIndex(of: shown) {
                frameIndex = index
            } else {
                frameIndex = max(0, frames.count - 1)
            }
        }
        .onChange(of: series) { _, _ in
            playing = false
            frameIndex = max(0, frames.count - 1)
            preview = nil
            previewFailed = false
        }
        .studioToolWindow()
    }

    private var header: some View {
        HStack {
            if studio {
                StudioMapTitle(title: "GOES Satellite Weather", symbol: "globe.americas.fill",
                               subtitle: "1694.100 MHz · HRIT/EMWIN · Direct reception",
                               status: receiver.active ? "Receiving" : "Standby", active: receiver.active)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Label("GOES Satellite Weather", systemImage: "satellite").font(.title2.bold())
                    Text("1694.100 MHz  ·  HRIT/EMWIN  ·  Direct reception").font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Open Image Folder…", action: openImageFolder).disabled(receiver.active)
            Button(receiver.active ? "Stop Reception" : "Start Reception") {
                if receiver.active { receiver.stop() }
                else if let executable, let device {
                    let input = antenna
                    receiverChoice.run(on: device, session: session) { id in
                        receiver.start(executable: executable, gain: Int(gain), session: session, receiverID: id, antenna: input)
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!receiver.active && (executable == nil || device == nil))
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: studio ? 8 : 12) {
            HStack(spacing: 14) {
                ServiceReceiverPicker(session: session, choice: $receiverChoice,
                                      assigned: session.externalReceiver(for: "GOES Satellite Weather"),
                                      compatible: { GOESWeatherReceiver.supports($0, in: session) })
                if receiverChoice.showsSDRplayInput(in: session, assigned: session.externalReceiver(for: "GOES Satellite Weather"),
                                                    candidate: device) {
                    SDRplayAntennaPicker(antenna: $antenna).disabled(receiver.active)
                }
            }

            DisclosureGroup(isExpanded: $settingsExpanded) {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Aim a 1.69 GHz dish or grid antenna at GOES-East or GOES-West with a clear view of the sky. Use a filtered low-noise amplifier near the feed with its compatible power supply.")
                    Text("Allow time for a complete image to arrive. Stopping reception hands the receiver back to Skywave.")
                    HStack {
                        Button("Choose SatDump…", action: chooseSatDump).disabled(receiver.active)
                        if executable == nil {
                            Link("Download SatDump", destination: GOESSatDump.downloadURL)
                        } else {
                            Text("SatDump available").foregroundStyle(.green)
                        }
                        Spacer()
                        if usesSDRplay {
                            Text("Automatic RF gain").foregroundStyle(.secondary)
                        } else {
                            Slider(value: $gain, in: 0...50, step: 1) { Text("Gain") }
                                .frame(width: 170).disabled(receiver.active)
                            Text("\(Int(gain)) dB").monospacedDigit()
                        }
                    }
                    HStack {
                        Link("NOAA receiver specifications", destination: GOESSatDump.noaaURL)
                        if let folder = receiver.folder {
                            Button("Show Image Folder in Finder") { NSWorkspace.shared.open(folder) }
                        }
                    }
                }
                .font(.callout).padding(.top, 7)
            } label: {
                if studio { StudioSectionHeader(title: "Receiver Setup", symbol: "slider.horizontal.3") }
                else { Text("Receiver Setup") }
            }
            if executable == nil {
                Label("Choose SatDump 1.2.2 in Receiver Setup to start live reception. Saved images can be opened directly.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if receiver.active { ProgressView().controlSize(.small) }
                Text(receiver.status).foregroundStyle(receiver.failed ? Color.orange : .secondary)
                Spacer()
                if receiver.folder != nil { Text(receiver.liveFolder ? "Receiver Archive" : "Local Image Folder").foregroundStyle(.secondary) }
            }.font(.callout)
        }
        .studioToolPanel(studio)
    }

    @ViewBuilder private var gallery: some View {
        if let frame {
            HStack {
                Picker("Image Series", selection: $series) {
                    ForEach(receiver.series.keys.sorted(), id: \.self) { Text($0).tag($0) }
                }
                .frame(maxWidth: studio ? 480 : nil, alignment: .leading)
                .fixedSize(horizontal: !studio, vertical: true)
                Spacer()
                Text(frame.timestampLabel).foregroundStyle(.secondary).font(.caption.monospacedDigit())
            }
            ZStack {
                Color(white: 0.09)
                if let preview {
                    Image(nsImage: preview).resizable().interpolation(.high).scaledToFit()
                        .accessibilityLabel("Weather image, \(series)")
                } else {
                    Label(previewFailed ? "Image could not be opened" : "Loading image…", systemImage: "photo").foregroundStyle(.white)
                }
            }
            .frame(minHeight: studio ? 150 : 300, maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: 10))
            .studioMapCanvas(studio)
            .task(id: frame) {
                let rendered = await Task.detached(priority: .userInitiated) { frame.thumbnail() }.value
                guard !Task.isCancelled else { return }
                preview = rendered.map { NSImage(cgImage: $0, size: .zero) }
                previewFailed = rendered == nil
            }
            HStack {
                Button { playing = false; frameIndex -= 1 } label: { Image(systemName: "backward.end.fill") }
                    .accessibilityLabel("Previous image").disabled(frameIndex == 0)
                Button(playing ? "Pause" : "Play Time-Lapse", systemImage: playing ? "pause.fill" : "play.fill") { playing.toggle() }
                    .disabled(frames.count < 2)
                Button { playing = false; frameIndex += 1 } label: { Image(systemName: "forward.end.fill") }
                    .accessibilityLabel("Next image").disabled(frameIndex >= frames.count - 1)
                if frames.count > 1 {
                    Slider(value: Binding(get: { Double(frameIndex) }, set: { playing = false; frameIndex = Int($0) }),
                           in: 0...Double(frames.count - 1), step: 1) { Text("Frame") }
                }
                Spacer()
                Text("\(frameIndex + 1) / \(frames.count)").monospacedDigit()
                Button("Latest") { playing = false; frameIndex = frames.count - 1 }
            }
            .studioToolPanel(studio, padding: 8)
        } else {
            ContentUnavailableView(receiver.active ? "Waiting for Satellite Imagery" : "No Satellite Images",
                systemImage: "globe.americas.fill",
                description: Text(receiver.active ? "Images appear as soon as a complete file is decoded." : "Start reception with an L-band antenna, or open a folder of previously decoded images."))
                .frame(maxWidth: .infinity, minHeight: studio ? 150 : 280, maxHeight: .infinity)
                .studioToolPanel(studio)
        }
    }

    private func chooseSatDump() {
        let panel = NSOpenPanel()
        panel.title = "Choose SatDump 1.2.2"
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let selected = GOESSatDump.resolve(url) else {
            receiver.showError("Choose the SatDump 1.2.2 application with its GOES and RTL-SDR decoders.")
            return
        }
        satDumpPath = selected.path
        receiver.clearError()
    }

    private func openImageFolder() {
        let panel = NSOpenPanel()
        panel.title = "Open a folder of decoded satellite images"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = receiver.folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        playing = false
        receiver.open(url)
    }
}

private enum GOESSatDump {
    static let frequency: UInt32 = 1_694_100_000

    static let downloadURL = URL(string: "https://github.com/SatDump/SatDump/releases/tag/1.2.2")!
    static let noaaURL = URL(string: "https://www.goes-r.gov/users/hrit-links.html")!
    private static let goesPlugin = "libgoes_support.dylib"
    private static let plugins = [goesPlugin, "librtlsdr_sdr_support.dylib"]

    static func resolve(_ candidate: URL) -> URL? {
        let url = candidate.pathExtension.lowercased() == "app"
            ? candidate.appendingPathComponent("Contents/MacOS/satdump") : candidate
        guard url.lastPathComponent == "satdump", FileManager.default.isExecutableFile(atPath: url.path),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              plugins.allSatisfy({ FileManager.default.isReadableFile(atPath: pluginDirectory(url).appendingPathComponent($0).path) }) else { return nil }
        return url
    }

    static func executable(preferredPath: String) -> URL? {
        if !preferredPath.isEmpty, let selected = resolve(URL(fileURLWithPath: preferredPath)) { return selected }
        let home = FileManager.default.homeDirectoryForCurrentUser
        var candidates: [URL] = []
        if let root = Bundle.main.skywaveDecoderTools {
            candidates += [root.appendingPathComponent("SatDump.app"), root.appendingPathComponent("goes-runtime/SatDump.app"),
                           root.deletingLastPathComponent().appendingPathComponent("goes-runtime/SatDump.app")]
        }
        candidates.append(home.appendingPathComponent("Applications/SatDump.app"))
        #if DEBUG
        var ancestor = Bundle.main.bundleURL.deletingLastPathComponent()
        for _ in 0..<8 {
            candidates.append(ancestor.appendingPathComponent(".build/goes-runtime/SatDump.app"))
            let next = ancestor.deletingLastPathComponent()
            if next == ancestor { break }
            ancestor = next
        }
        #endif
        candidates.append(URL(fileURLWithPath: "/Applications/SatDump.app"))
        return candidates.lazy.compactMap(resolve).first
    }

    static func arguments(output: URL, gain: Int, trackingFile: URL, piped: Bool = false) -> [String] {
        let source = piped ? ["--source", "file", "--file_path", "/dev/stdin", "--baseband_type", "cu8"]
                           : ["--source", "rtlsdr", "--gain", String(gain)]
        return ["live", "goes_hrit", output.path] + source + ["--samplerate", "2400000",
                "--frequency", String(frequency), "--tle_override", trackingFile.path, "--timeout", "14400"]
    }

    static func prepare(executable: URL, directory: URL, piped: Bool = false) throws -> URL {
        let manager = FileManager.default
        let localPlugins = directory.appendingPathComponent("plugins", isDirectory: true)
        try manager.createDirectory(at: localPlugins, withIntermediateDirectories: true)
        // The legacy CLI checks its working directory for plugins and settings first.
        // The pipe uses the built-in file source. Keep other source plugins out of this session.
        for plugin in piped ? [goesPlugin] : plugins {
            try manager.createSymbolicLink(at: localPlugins.appendingPathComponent(plugin),
                withDestinationURL: pluginDirectory(executable).appendingPathComponent(plugin))
        }
        let directories = ["recording_path", "live_processing_path", "default_input_directory", "default_output_directory",
                           "default_image_output_directory", "default_projection_output_directory"]
        let settings: [String: Any] = [
            "satdump_directories": Dictionary(uniqueKeysWithValues: directories.map { ($0, ["value": directory.path]) }),
            "satdump_general": ["log_to_file": ["value": false], "log_level": ["value": "info"]]
        ]
        try JSONSerialization.data(withJSONObject: settings).write(to: directory.appendingPathComponent("settings.json"), options: .atomic)
        // A fixed GOES dish needs no orbital tracking data.
        let trackingFile = directory.appendingPathComponent("tracking-disabled.txt")
        try Data().write(to: trackingFile, options: .atomic)
        return trackingFile
    }

    private static func pluginDirectory(_ executable: URL) -> URL {
        executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/plugins", isDirectory: true)
    }
}

@MainActor
private final class GOESWeatherReceiver: ObservableObject {
    @Published private(set) var status = "Ready to view local images or start reception."
    @Published private(set) var failed = false
    @Published private(set) var active = false
    @Published private(set) var log = ""
    @Published private(set) var series: [String: [GOESFrame]] = [:]
    @Published private(set) var folder: URL?
    @Published private(set) var liveFolder = false
    private var decoder: Process?
    private var sampleFeed: IQPipeFeed?
    private var feedTask: Task<Void, Never>?
    private var stopRequested = false
    private var refreshing = false

    private let archive: URL

    init(archive: URL? = nil) {
        self.archive = archive ?? URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/GOES Satellite Weather", isDirectory: true)
    }

    func openArchive() {
        if folder == nil, FileManager.default.fileExists(atPath: archive.path) {
            setFolder(archive, live: true)
        }
    }

    func open(_ folder: URL) {
        clearError()
        status = "Viewing saved images from \(folder.lastPathComponent)."
        setFolder(folder, live: false)
    }

    static func supports(_ device: RadioDevice, in session: RadioSession) -> Bool {
        device.family == .sdrplay || session.radio.snapshot().devices.filter { $0.family == .rtlSDR }.count == 1
    }

    func start(executable: URL, gain: Int, session: RadioSession, receiverID: UInt32? = nil,
               antenna: ReceiverAntenna = .a) {
        guard !active else { return }
        guard let device = session.receiverForExternalReception("GOES Satellite Weather", requestedID: receiverID, compatible: { Self.supports($0, in: session) }) else {
            showError("Connect an SDRplay receiver or one RTL-SDR for satellite reception.")
            return
        }
        active = true
        stopRequested = false
        failed = false
        log = ""
        status = "Preparing \(device.name) for GOES reception…"
        Task { [self] in
            guard await session.releaseForExternalReceiver("GOES Satellite Weather", receiverID: device.id,
                                                           frequency: GOESSatDump.frequency,
                                                           compatible: { Self.supports($0, in: session) }) else {
                active = false
                showError("The receiver is busy. Stop the current scan or receiver mode and try again.")
                return
            }
            guard !stopRequested else {
                session.restoreAfterExternalReceiver("GOES Satellite Weather")
                active = false
                status = "Reception stopped."
                return
            }
            let output = archive.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let process = Process()
            let pipe = Pipe()
            let identity = ObjectIdentifier(process)
            process.executableURL = executable
            process.currentDirectoryURL = output
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = pipe
            process.terminationHandler = { process in
                let code = process.terminationStatus
                pipe.fileHandleForReading.readabilityHandler = nil
                Task { @MainActor in await self.finished(identity: identity, code: code, session: session) }
            }
            pipe.fileHandleForReading.readabilityHandler = { [weak self] reader in
                let data = reader.availableData
                guard !data.isEmpty else { reader.readabilityHandler = nil; return }
                let chunk = String(decoding: data, as: UTF8.self)
                Task { @MainActor in self?.appendLog(chunk, identity: identity) }
            }
            do {
                let source: (pipe: Pipe, feed: IQPipeFeed, radio: ReceiverRadio)?
                if device.family == .sdrplay {
                    let input = Pipe()
                    guard let radio = session.radio as? ReceiverRadio,
                          fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                        throw RadioError.message("Couldn’t open the GOES sample pipe.")
                    }
                    source = (input, IQPipeFeed(), radio)
                    process.standardInput = input
                } else {
                    source = nil
                }
                let trackingFile = try GOESSatDump.prepare(executable: executable, directory: output, piped: source != nil)
                process.arguments = GOESSatDump.arguments(output: output, gain: gain, trackingFile: trackingFile, piped: source != nil)
                decoder = process
                try process.run()
                if let source {
                    sampleFeed = source.feed
                    feedTask = Task.detached(priority: .utility) {
                        source.feed.stream(radio: source.radio, device: device.id, antenna: antenna,
                                           to: source.pipe.fileHandleForWriting) {
                            try $0.configure(frequency: GOESSatDump.frequency, sampleRate: 2_400_000)
                        }
                        if source.feed.error != nil {
                            await self.interruptDecoder(identity: identity)
                        }
                    }
                }
                setFolder(archive, live: true)
                status = "SatDump is running. Waiting for images from the 1694.1 MHz downlink. Reception stops after four hours."
            } catch {
                SkywaveLog.failure(.decoder, "Could not start the satellite decoder.", error)
                decoder = nil
                pipe.fileHandleForReading.readabilityHandler = nil
                process.terminationHandler = nil
                session.restoreAfterExternalReceiver("GOES Satellite Weather")
                active = false
                showError("Could not start SatDump. \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        guard active, !stopRequested else { return }
        stopRequested = true
        status = "Stopping satellite reception…"
        sampleFeed?.cancel()
        if let decoder { interruptDecoder(identity: ObjectIdentifier(decoder)) }
    }

    private func interruptDecoder(identity: ObjectIdentifier) {
        guard let decoder, ObjectIdentifier(decoder) == identity, decoder.isRunning else { return }
        decoder.interrupt()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard self?.decoder === decoder, decoder.isRunning else { return }
            decoder.terminate()
            try? await Task.sleep(for: .seconds(4))
            guard self?.decoder === decoder, decoder.isRunning else { return }
            kill(decoder.processIdentifier, SIGKILL)
        }
    }

    private func finished(identity: ObjectIdentifier, code: Int32, session: RadioSession) async {
        guard let decoder, ObjectIdentifier(decoder) == identity else { return }
        SkywaveLog.decoderExit("Satellite decoder", status: code, signaled: decoder.terminationReason == .uncaughtSignal,
                               expected: stopRequested || code == 0)
        decoder.terminationHandler = nil
        sampleFeed?.cancel()
        await feedTask?.value
        let sampleError = sampleFeed?.error
        sampleFeed = nil
        feedTask = nil
        self.decoder = nil
        active = false
        session.restoreAfterExternalReceiver("GOES Satellite Weather")
        if !stopRequested, let sampleError {
            showError(sampleError)
        } else if stopRequested || code == 0 {
            status = "Reception stopped. Decoded images are saved locally."
        } else {
            showError("SatDump exited (\(code)). Check the decoder output, SatDump version, and receiver connection.")
        }
        refresh()
    }

    private func appendLog(_ chunk: String, identity: ObjectIdentifier) {
        guard let decoder, ObjectIdentifier(decoder) == identity else { return }
        let clean = chunk.replacingOccurrences(of: "\u{001B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
        log = String((log + clean).suffix(3_500))
    }

    func showError(_ message: String) { failed = true; status = message }
    func clearError() {
        if failed { status = "Ready to view local images or start reception." }
        failed = false
    }

    private func setFolder(_ folder: URL, live: Bool) {
        if self.folder != folder { series = [:] }
        self.folder = folder
        liveFolder = live
        refresh()
    }

    func refresh() {
        guard let folder, !refreshing else { return }
        refreshing = true
        Task {
            let images = await Task.detached(priority: .utility) { GOESFrame.scan(folder) }.value
            refreshing = false
            guard self.folder == folder else { refresh(); return }
            if images != series { series = images }
        }
    }
}

private struct GOESFrame: Equatable, Sendable {
    let url: URL
    let timestamp: Date
    let hasImageTime: Bool
    let modified: Date

    var timestampLabel: String {
        "\(hasImageTime ? "Image time" : "File modified")  \(timestamp.formatted(date: .abbreviated, time: .standard))"
    }

    func thumbnail() -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_600
        ] as CFDictionary)
    }

    static func scan(_ root: URL) -> [String: [GOESFrame]] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [:] }
        let pattern = #/^G(\d{2})_([A-Za-z0-9]+)_(\d{8}T\d{6}Z)$/#
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        var groups: [String: [GOESFrame]] = [:]
        for case let url as URL in items {
            guard ["png", "jpeg", "jpg", "gif", "tiff", "tif"].contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let modified = values.contentModificationDate, let size = values.fileSize, size > 0,
                  Date().timeIntervalSince(modified) > 1 else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let match = name.wholeMatch(of: pattern)
            let path = url.deletingLastPathComponent().pathComponents
            let area = path.last { ["Full Disk", "Mesoscale 1", "Mesoscale 2", "CONUS"].contains($0) }
            let imageTime = match.flatMap { format.date(from: String($0.3)) }
            let label: String
            if let match {
                let band = Int(match.2) != nil ? "Band \(match.2)" : String(match.2)
                label = ["GOES-\(match.1)", area, band].compactMap { $0 }.joined(separator: " · ")
            } else {
                label = "Saved Images · \(url.deletingLastPathComponent().lastPathComponent)"
            }
            groups[label, default: []].append(GOESFrame(url: url, timestamp: imageTime ?? modified,
                hasImageTime: imageTime != nil, modified: modified))
        }
        return groups.mapValues { frames in
            Array(frames.sorted {
                if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
                return $0.url.path < $1.url.path
            }.suffix(180))
        }
    }
}
