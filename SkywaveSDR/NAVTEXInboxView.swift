import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class NAVTEXInbox: ObservableObject {
    @Published private(set) var messages: [NAVTEXMessage] = []
    @Published private(set) var status: String?
    private var loaded = false
    private static let limit = 500
    nonisolated private static let byteLimit = 8 * 1024 * 1024
    private let archive: URL

    init(archive: URL = URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/NAVTEX Inbox.json")) {
        self.archive = archive
    }

    func load() {
        guard !loaded else { return }
        loaded = true
        guard FileManager.default.fileExists(atPath: archive.path) else { return }
        do {
            let data = try Self.read(archive)
            messages = Array(try JSONDecoder().decode([NAVTEXMessage].self, from: data).prefix(Self.limit))
        } catch {
            status = "Couldn’t read the saved NAVTEX inbox. \(error.localizedDescription)"
        }
    }

    @discardableResult
    func add(_ incoming: [NAVTEXMessage]) -> Int {
        load()
        var changed = 0
        for message in incoming {
            if messages.contains(where: {
                $0.source == message.source && $0.header == message.header && $0.body == message.body &&
                abs($0.receivedAt.timeIntervalSince(message.receivedAt)) < 72 * 3600
            }) { continue }

            // Parallel decoders can finish the same radio burst a few symbols apart.
            if message.source == .radio, let duplicate = messages.firstIndex(where: {
                $0.source == .radio && $0.header == message.header &&
                abs($0.receivedAt.timeIntervalSince(message.receivedAt)) < 3
            }) {
                guard message.damagedCharacters < messages[duplicate].damagedCharacters else { continue }
                messages.remove(at: duplicate)
            }
            messages.insert(message, at: 0)
            changed += 1
        }
        guard changed > 0 else { return 0 }
        if messages.count > Self.limit { messages.removeLast(messages.count - Self.limit) }
        if incoming.contains(where: { $0.source != .sample }) { save() }
        return changed
    }

    func loadSample() {
        let example = """
            ZCZC CA23
            SAMPLE NAVIGATIONAL WARNING
            A LIGHTED BUOY IS REPORTED OFF STATION.
            NNNN
            ZCZC CE24
            SAMPLE MARINE FORECAST
            WEST WIND 10 TO 15 KT. SEAS 3 TO 5 FT.
            NNNN
            """
        let added = add(NAVTEXFramer.parse(example, source: .sample))
        status = added > 0 ? "Loaded two sample messages." : "The sample messages are already in the inbox."
    }

    func importText(_ url: URL) async {
        status = "Reading saved NAVTEX text…"
        let authorized = url.startAccessingSecurityScopedResource()
        defer { if authorized { url.stopAccessingSecurityScopedResource() } }
        do {
            let parsed = try await Task.detached(priority: .utility) {
                let data = try Self.read(url)
                guard let text = String(data: data, encoding: .utf8) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                return NAVTEXFramer.parse(text)
            }.value
            guard !parsed.isEmpty else {
                status = "No complete NAVTEX messages found. The file should contain ZCZC headers and NNNN endings."
                return
            }
            let added = add(parsed)
            if added == 0 { status = "The imported messages are already in the inbox." }
            else if status == "Reading saved NAVTEX text…" { status = "Imported \(added) messages." }
        } catch {
            status = "Couldn’t import that text file. \(error.localizedDescription)"
        }
    }

    func report(_ message: String) { status = message }

    nonisolated private static func read(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: byteLimit + 1) ?? Data()
        guard data.count <= byteLimit else { throw CocoaError(.fileReadTooLarge) }
        return data
    }

    private func save() {
        do {
            let folder = archive.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let saved = messages.filter { $0.source != .sample }
            try JSONEncoder().encode(saved).write(to: archive, options: .atomic)
        } catch {
            status = "Couldn’t save the NAVTEX inbox. \(error.localizedDescription)"
        }
    }
}

@MainActor
struct NAVTEXInboxView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }

    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.highZ
    @ObservedObject var session: RadioSession
    @StateObject private var inbox: NAVTEXInbox

    init(session: RadioSession, inbox: NAVTEXInbox? = nil) {
        self.session = session
        _inbox = StateObject(wrappedValue: inbox ?? NAVTEXInbox())
    }

    @State private var run: UUID?
    @State private var selected: UUID?
    @State private var search = ""
    @State private var station = ""
    @State private var category = ""
    @State private var importing = false
    @State private var guideExpanded = false

    private var listening: Bool { session.receiverActivities.contains(.navtex) }
    private var device: RadioDevice? {
        session.receiverForDigitalReception(.navtex, frequency: NAVTEXDecoder.dialFrequency, mode: .amateurUSB,
                                  requestedID: receiverChoice.requestedID, antenna: antenna)
    }
    private var usesSDRplay: Bool {
        let receiver = listening ? session.assignedReceiver(for: .navtex) : device
        return receiver?.family == .sdrplay
    }
    private var visible: [NAVTEXMessage] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return inbox.messages.filter { message in
            (station.isEmpty || message.station == station) &&
            (category.isEmpty || message.category == category) &&
            (term.isEmpty || [message.header, message.category, message.body].contains {
                $0.localizedCaseInsensitiveContains(term)
            })
        }
    }
    private var message: NAVTEXMessage? {
        visible.first(where: { $0.id == selected }) ?? visible.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header.studioToolPanel(studio)
            filters
            HSplitView {
                List(visible, selection: $selected) { item in row(item).tag(item.id) }
                    .studioDetailList(studio)
                    .studioToolPanel(studio, padding: 5)
                    .overlay {
                        if visible.isEmpty {
                            ContentUnavailableView(
                                inbox.messages.isEmpty ? "No Marine Messages" : "No Matches",
                                systemImage: "tray",
                                description: Text(inbox.messages.isEmpty
                                    ? "Listen for a broadcast or load sample messages."
                                    : "Try a different search or filter."))
                        }
                    }
                    .frame(minWidth: 290, idealWidth: 330)
                detail.padding(.leading, studio ? 6 : 0).frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }
            guide
        }
        .padding(studio ? 12 : 20)
        .frame(minWidth: 790, minHeight: 575)
        .onAppear { inbox.load() }
        .onDisappear { stop() }
        .onChange(of: listening) { _, listening in
            if !listening { run = nil }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { result in
            switch result {
            case .success(let url): Task { await inbox.importText(url) }
            case .failure(let error): inbox.report(error.localizedDescription)
            }
        }
        .studioToolWindow()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if studio {
                    StudioMapTitle(title: "Marine Warning Inbox", symbol: "tray.full",
                                   subtitle: "518 kHz · International NAVTEX · \(visible.count) of \(inbox.messages.count) messages",
                                   status: listening ? "Listening" : "Idle", active: listening)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Marine Warning Inbox", systemImage: "tray.full")
                            .font(.title2.bold())
                        Text("518 kHz  ·  International NAVTEX  ·  Direct reception")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Import Text…", systemImage: "square.and.arrow.down") { importing = true }
                Button(listening ? "Stop Listening" : "Start Listening",
                       systemImage: listening ? "stop.fill" : "dot.radiowaves.left.and.right") {
                    if listening { stop() }
                    else {
                        let input = antenna
                        receiverChoice.run(on: device, session: session) { start(receiverID: $0, antenna: input) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!listening && device == nil)
            }
            HStack(spacing: 14) {
                ServiceReceiverPicker(session: session, choice: $receiverChoice,
                                      assigned: session.assignedReceiver(for: .navtex))
                if usesSDRplay {
                    Picker("Input", selection: $antenna) {
                        Text("High-Z (recommended)").tag(ReceiverAntenna.highZ)
                        Text(ReceiverAntenna.a.label).tag(ReceiverAntenna.a)
                        Text(ReceiverAntenna.b.label).tag(ReceiverAntenna.b)
                    }
                    .fixedSize()
                    .disabled(listening)
                    .help("High-Z covers 518 kHz. The RSP2pro rates ports A and B from 1.5 MHz.")
                }
            }
            if usesSDRplay && antenna != .highZ {
                Text("518 kHz is below the rated range of Antenna A and B. Try High-Z for NAVTEX.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Text(session.navtexReceiverStatus)
                .font(.callout)
                .foregroundStyle(.secondary)
            if let status = inbox.status {
                Text(status).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var filters: some View {
        HStack {
            TextField("Search messages", text: $search, prompt: Text("Search warnings and forecasts"))
                .textFieldStyle(.roundedBorder)
            Picker("Station", selection: $station) {
                Text("All Stations").tag("")
                ForEach(Set(inbox.messages.map(\.station)).sorted(), id: \.self) { code in
                    Text("Station \(code)").tag(code)
                }
            }
            .fixedSize()
            Picker("Category", selection: $category) {
                Text("All Categories").tag("")
                ForEach(Set(inbox.messages.map(\.category)).sorted(), id: \.self) { label in
                    Text(label).tag(label)
                }
            }
            .fixedSize()
            Menu("Examples") {
                Button("Load Sample Messages", action: inbox.loadSample)
            }
            .fixedSize()
        }
    }

    private func row(_ item: NAVTEXMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(item.header).font(.callout.monospaced().bold())
                Text(item.category).font(.callout).lineLimit(1)
                Spacer()
                Text(item.source.rawValue).font(.caption).foregroundStyle(.secondary)
            }
            Text(item.body.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 3)
    }

    private var detail: some View {
        ScrollView {
            if let message {
                VStack(alignment: .leading, spacing: 10) {
                    if studio {
                        StudioToolHeading(title: message.category, symbol: "envelope.open")
                    } else { Text(message.category).font(.title3.bold()) }
                    Text("\(message.header)  ·  Station \(message.station)  ·  Message \(message.sequence)")
                        .font(.callout.monospaced())
                    Text("\(message.source.rawValue)  \(message.receivedAt.formatted(date: .abbreviated, time: .standard))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if message.damagedCharacters > 0 {
                        Label("\(message.damagedCharacters) unreadable characters marked with �",
                              systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    Divider()
                    Text(message.body)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
            } else {
                ContentUnavailableView("Select a Message", systemImage: "doc.text.magnifyingglass")
            }
        }
        .studioInsetBackground(studio, opacity: 0.14, radius: 8)
    }

    private var guide: some View {
        DisclosureGroup(isExpanded: $guideExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Use an active receive loop rated down to 518 kHz or a medium-wave loop near a window. Rotate the loop to reduce noise and keep it away from chargers, LED lights, and the Mac. A marine VHF whip is designed for a much higher frequency.")
                Text("NAVTEX stations transmit on schedules, with gaps between broadcasts. Leave the receiver tuned during your station’s slot. The inbox saves complete messages locally.")
                if let url = URL(string: "https://www.navcen.uscg.gov/navtex-maritime-safety-broadcasts") {
                    Link("U.S. Coast Guard station codes and broadcast information", destination: url)
                }
            }
            .font(.callout)
            .padding(.top, 8)
        } label: {
            Label("Antenna and reception guide", systemImage: "antenna.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
        }
        .padding(10)
        .studioInsetBackground(studio, opacity: 0.25, radius: 8)
    }

    private func start(receiverID: UInt32?, antenna: ReceiverAntenna) {
        let id = UUID()
        let decoder = NAVTEXDecoder { decoded in
            Task { @MainActor in
                guard run == id, listening else { return }
                inbox.add([decoded])
            }
        }
        if session.startNAVTEXListening(receiverID: receiverID, antenna: antenna, onAudio: { samples, time in
            decoder.append(samples, endingAt: time)
        }) { run = id }
    }

    private func stop() {
        run = nil
        session.stopNAVTEXListening()
    }
}
