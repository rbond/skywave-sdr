import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct VDLMessage: Codable, Identifiable {
    let timestamp: Date
    let frequency: Double
    let aircraft: String
    let flight: String
    let tail: String
    let kind: String
    let body: String
    let source: String

    var id: String { "\(timestamp.timeIntervalSince1970)|\(frequency)|\(aircraft)|\(kind)|\(body)" }
    var title: String { [flight, tail, aircraft].first { !$0.isEmpty } ?? "Unknown aircraft" }

    static func decode(_ line: String, source: String) -> Self? {
        guard line.utf8.count < 64 * 1024, let data = line.data(using: .utf8),
              let item = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let seconds = item["timestamp"] as? Double, (0...5_000_000_000).contains(seconds),
              let frequency = item["freq"] as? Double, (118...138).contains(frequency) else { return nil }
        func field(_ name: String) -> String {
            String((item[name] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        }
        let address = field("hex")
        let aircraft = !address.isEmpty ? address :
            (item["icao"] as? Int).flatMap { (0...0xFFFFFF).contains($0) ? String(format: "%06X", $0) : nil } ?? ""
        let text = String((item["text"] as? String ?? "").prefix(6_000))
        let label = field("label")
        let route = [field("depa"), field("dsta")].filter { !$0.isEmpty }.joined(separator: " → ")
        let kind = !label.isEmpty ? "ACARS \(label)" : !route.isEmpty ? "Route report" : "VDL Mode 2"
        let body = [route, text].filter { !$0.isEmpty }.joined(separator: "\n")
        guard !aircraft.isEmpty || !field("flight").isEmpty || !body.isEmpty else { return nil }
        return Self(timestamp: Date(timeIntervalSince1970: seconds), frequency: frequency, aircraft: aircraft,
                    flight: field("flight"), tail: field("tail"), kind: kind, body: body, source: source)
    }
}

@MainActor
private final class VDLArchive: ObservableObject {
    @Published private(set) var messages: [VDLMessage] = []
    @Published private(set) var storageError: String?
    private var loaded = false
    private var lastSave = Date.distantPast
    private static let archive = URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/VDL Inbox.json")
    private static let limit = 1_000

    func load() {
        guard !loaded else { return }
        loaded = true
        guard FileManager.default.fileExists(atPath: Self.archive.path) else { return }
        do {
            let raw = try Data(contentsOf: Self.archive)
            messages = Array(try JSONDecoder().decode([VDLMessage].self, from: raw).prefix(Self.limit))
        } catch { storageError = "The saved aircraft messages could not be opened." }
    }

    func add(_ incoming: [VDLMessage]) {
        load()
        var keys = Set(messages.map(\.id))
        let new = incoming.filter { keys.insert($0.id).inserted }
        guard !new.isEmpty else { return }
        messages = Array((messages + new).sorted { $0.timestamp > $1.timestamp }.prefix(Self.limit))
        if Date().timeIntervalSince(lastSave) > 3 { save() }
    }

    func save() {
        guard loaded else { return }
        do {
            try FileManager.default.createDirectory(at: Self.archive.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(messages.filter { $0.source != "Sample" }).write(to: Self.archive, options: .atomic)
            lastSave = .now
            storageError = nil
        } catch { storageError = "The aircraft inbox could not be saved." }
    }
}

@MainActor
struct VDLInboxView: View {
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    private var device: RadioDevice? { session.receiverForService(receiverChoice.requestedID) { _ in true } }
    @ObservedObject var session: RadioSession
    @StateObject private var receiver = AviationDataReceiver()
    @StateObject private var archive = VDLArchive()
    @AppStorage("VDLHelperFolder") private var helperFolder = ""
    @State private var search = ""
    @State private var selection: String?
    @State private var chooseFolder = false
    @State private var importLog = false
    @State private var guide = false
    @State private var importStatus = ""
    @State private var registration: (address: UInt32, details: AircraftRegistration)?

    private var results: [VDLMessage] {
        guard !search.isEmpty else { return archive.messages }
        return archive.messages.filter { message in
            [message.aircraft, message.flight, message.tail, message.kind, message.body].contains {
                $0.localizedCaseInsensitiveContains(search)
            }
        }
    }

    private var currentMessage: VDLMessage? { results.first { $0.id == selection } ?? results.first }
    private var currentAddress: UInt32? {
        guard let message = currentMessage, message.source != "Sample", message.aircraft.count == 6 else { return nil }
        return UInt32(message.aircraft, radix: 16)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Aircraft Data Inbox", systemImage: "airplane").font(.title2.bold())
                    Text("VDL Mode 2 · 136.650, 136.700, 136.800 and 136.975 MHz")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Menu("Options") {
                    Button("Choose Decoder Folder…") { chooseFolder = true }.disabled(receiver.active)
                    Button("Import VDL JSON Lines…") { importLog = true }
                    Button("Load Sample Messages", action: loadSamples)
                }
                Button(receiver.active ? "Stop Listening" : "Start Listening") {
                    if receiver.active { receiver.stop() }
                    else if let device {
                        let input = antenna
                        receiverChoice.run(on: device, session: session) { id in
                            receiver.start(.datalink, folder: helperFolder, session: session, receiverID: id, antenna: input) { lines in
                                archive.add(lines.compactMap { VDLMessage.decode($0, source: "Received") })
                            }
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!receiver.active && (session.scanning || device == nil))
            }
            HStack(spacing: 14) {
                let assigned = session.externalReceiver(for: AviationDataMode.datalink.name)
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned)
                if (assigned ?? device)?.family == .sdrplay {
                    SDRplayAntennaPicker(antenna: $antenna).disabled(receiver.active)
                }
            }
            Text(receiver.status).font(.callout).foregroundStyle(.secondary)
            if !importStatus.isEmpty { Text(importStatus).font(.callout).foregroundStyle(.secondary) }
            if let error = archive.storageError { Text(error).font(.callout).foregroundStyle(.orange) }
            TextField("Search aircraft, message type or text", text: $search)
                .textFieldStyle(.roundedBorder)
            HSplitView {
                List(results, selection: $selection) { message in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(message.title).bold()
                            Spacer()
                            Text(message.timestamp.formatted(date: .omitted, time: .standard))
                        }
                        Text("\(message.kind) · \(message.source)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(message.id)
                }
                .overlay {
                    if results.isEmpty {
                        ContentUnavailableView("No Aircraft Messages", systemImage: "tray",
                                               description: Text("Start listening, import a log, or load sample messages."))
                    }
                }
                .frame(minWidth: 285)
                detail(currentMessage)
                    .frame(minWidth: 370, maxWidth: .infinity, maxHeight: .infinity)
            }
            DisclosureGroup("Antenna and reception guide", isExpanded: $guide) {
                Text("Try a vertically polarized VHF airband antenna that covers 137 MHz, mounted with a clear view toward nearby air traffic. Your attic antenna may work if it covers the band. One receiver can monitor either these VDL channels or the separate 1090 MHz aircraft map.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            }
        }
        .padding(18).frame(minWidth: 780, minHeight: 550)
        .onAppear {
            antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna
            archive.load()
        }
        .task(id: currentAddress) { await lookupRegistration(currentAddress) }
        .onDisappear { receiver.stop(); archive.save() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            receiver.stopForQuit()
            archive.save()
        }
        .fileImporter(isPresented: $chooseFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { helperFolder = url.path }
        }
        .fileImporter(isPresented: $importLog, allowedContentTypes: [.plainText, .json]) { result in
            if case .success(let url) = result { Task { await readLog(url) } }
        }
    }

    @ViewBuilder
    private func detail(_ message: VDLMessage?) -> some View {
        if let message {
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text(message.title).font(.title2.bold())
                    Text("\(message.kind) · \(message.frequency.formatted(.number.precision(.fractionLength(3)))) MHz")
                    let identity = [message.aircraft, message.tail, message.flight].filter { !$0.isEmpty }
                    Text(identity.joined(separator: "  ·  ")).font(.callout.monospaced())
                    if let address = currentAddress, let track = session.recentAircraft(at: address) {
                        Text("Previously heard on 1090 MHz\(track.callsign.map { " · " + $0 } ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let registration, registration.address == currentAddress {
                        let aircraft = registration.details
                        Text([aircraft.tailNumber, aircraft.manufacturer, aircraft.model].compactMap { $0 }.joined(separator: " · "))
                            .font(.callout)
                    }
                    Text("\(message.source) · \(message.timestamp.formatted(date: .abbreviated, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Text(message.body.isEmpty ? "This frame contains an identifier or signaling information." : message.body)
                        .font(.body.monospaced()).textSelection(.enabled)
                }
                .padding(15).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
        } else {
            ContentUnavailableView("Select a Message", systemImage: "envelope")
        }
    }

    private func lookupRegistration(_ address: UInt32?) async {
        registration = nil
        guard let address else { return }
        let match = await Task.detached(priority: .utility) { try? AircraftRegistry.lookup(address: address) }.value
        guard !Task.isCancelled, let match else { return }
        registration = (address, match)
    }

    private func loadSamples() {
        let demo = [
            #"{"timestamp":1760000400,"freq":136.975,"hex":"ABC123","tail":"N123EX","flight":"EX042","label":"Q0"}"#,
            #"{"timestamp":1760000398,"freq":136.650,"hex":"ABC123","flight":"EX042","depa":"KJFK","dsta":"KBOS"}"#
        ]
        archive.add(demo.compactMap { VDLMessage.decode($0, source: "Sample") })
        importStatus = "Loaded example data."
    }

    private func readLog(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let decoded = try await Task.detached(priority: .utility) {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let maxBytes = 8 * 1024 * 1024
                let bytes = try handle.read(upToCount: maxBytes + 1) ?? Data()
                guard bytes.count <= maxBytes, let text = String(data: bytes, encoding: .utf8) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return Array(text.split(whereSeparator: \.isNewline).suffix(2_000))
                    .compactMap { VDLMessage.decode(String($0), source: "Imported") }
            }.value
            archive.add(decoded)
            importStatus = decoded.isEmpty ? "No vdlm2dec messages were found." : "Read \(decoded.count) messages."
        } catch { importStatus = "Could not import this log. \(error.localizedDescription)" }
    }
}
