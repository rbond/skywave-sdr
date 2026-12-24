import AppKit
import CoreLocation
import MapKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct WSPRView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var guideExpanded = false
    @State private var receiverChoice = ServiceReceiverChoice()
    @AppStorage("WSPRReceiverSource") private var inputSource = DigitalReceiverSource.sdr
    @AppStorage("KenwoodDigitalPort") private var kenwoodPortID = ""
    @AppStorage("KenwoodDigitalAudio") private var kenwoodAudioID = ""
    @StateObject private var kenwoodInput = KenwoodDigitalInput()
    @ObservedObject var session: RadioSession
    var historyURL: () throws -> URL = WSPRFiles.historyURL
    @AppStorage("WSPRReceiverGrid") private var receiverGrid = ""
    @AppStorage("WSPRDecoderPath") private var decoderPath = ""
    @State private var antenna = ReceiverAntenna.a
    @State private var band: WSPRBand = .meters20
    @State private var spots: [WSPRSpot] = []
    @State private var loadedHistory = false
    @StateObject private var training = DecoderTraining()
    @State private var decoderURL: URL?
    @State private var liveRun: UUID?
    @State private var resultStatus: String?
    @State private var historyError: String?
    @State private var importing = false
    @State private var importID: UUID?
    @State private var camera: MapCameraPosition = .rect(.world)
    @State private var selection: String?
    @State private var sourceFilter: WSPRSpot.Source?
    @State private var sort: Sort = .recent

    private enum Sort: String, CaseIterable, Identifiable {
        case recent = "Recent", strongest = "Best SNR", farthest = "Farthest"
        var id: Self { self }
    }

    private static let historyLimit = 10_000
    private static let utcTime = WSPRSpot.utcFormatter("HH:mm 'UTC'")
    private static let utcDate = WSPRSpot.utcFormatter("MMM d, HH:mm 'UTC'")
    private var usesKenwood: Bool { inputSource == .kenwood }
    private var running: Bool { usesKenwood ? kenwoodInput.active : session.receiverActivities.contains(.wspr) }
    private var receiving: Bool { usesKenwood ? kenwoodInput.receiving : running }
    private var receptionLabel: String {
        if receiving { return "Listening" }
        if running { return "Starting" }
        return importBusy ? "Importing" : "Idle"
    }
    private var canStart: Bool { usesKenwood ? !kenwoodPortID.isEmpty && !kenwoodAudioID.isEmpty && kenwoodInput.startBlocker(portID: kenwoodPortID) == nil && KenwoodDigitalInput.supports(band.rawValue) : receiver != nil }
    private var receiver: RadioDevice? {
        guard !usesKenwood else { return nil }
        return session.receiverForDigitalReception(.wspr, frequency: band.rawValue, mode: .amateurUSB,
                                             requestedID: receiverChoice.requestedID, antenna: antenna)
    }
    private var showsAntennaPicker: Bool {
        guard !usesKenwood else { return false }
        return receiverChoice.showsSDRplayInput(in: session, assigned: session.assignedReceiver(for: .wspr),
                                                candidate: receiver)
    }
    private var importBusy: Bool { importID != nil }
    private var origin: WSPRGrid? { WSPRGrid(receiverGrid.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private var visibleSpots: [WSPRSpot] { spots.filter { sourceFilter == nil || $0.source == sourceFilter } }
    private var mappedSpots: [WSPRSpot] { WSPRMapLayout.plottedSpots(visibleSpots, selectedID: selection) }

    private var stations: [WSPRSpot] {
        var seen = Set<String>()
        let candidates = sort == .strongest ? visibleSpots.sorted { $0.snr > $1.snr } : visibleSpots
        let unique = candidates.filter { seen.insert($0.stationKey).inserted }
        switch sort {
        case .recent, .strongest: return unique
        case .farthest:
            return unique.map { ($0, distance(to: $0) ?? -1) }
                .sorted { $0.1 > $1.1 }.map(\.0)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.vertical) {
                content(mapHeight: max(300, geometry.size.height * 0.55))
                    .frame(minHeight: geometry.size.height, alignment: .top)
            }
        }
        .frame(minWidth: 880, minHeight: 575)
        .task { setup() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .wav]) { result in
            do { importFile(try result.get()) }
            catch { resultStatus = error.localizedDescription }
        }
        .onChange(of: running) { _, running in
            if !running { liveRun = nil }
        }
        .onChange(of: sourceFilter) { _, _ in selection = nil }
        .onChange(of: selection) { _, station in
            if let station { focusStation(station) }
        }
        .onDisappear {
            stop()
            importID = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in stop() }
        .studioToolWindow()
    }

    private func content(mapHeight: CGFloat) -> some View {
        let displayedStations = stations
        return VStack(alignment: .leading, spacing: studio ? 9 : 12) {
            header
            VStack(alignment: .leading, spacing: studio ? 6 : 12) {
                controls
                if studio { Divider() }
                status
            }
            .studioToolPanel(studio)
            .fixedSize(horizontal: false, vertical: true)
            WSPRAntennaGuide(expanded: $guideExpanded)
            HStack(spacing: studio ? 10 : 14) {
                map.studioMapCanvas(studio)
                stationList(displayedStations)
                    .studioToolPanel(studio)
                    .frame(width: studio ? 336 : 306)
            }
            .frame(height: mapHeight)
            HStack {
                if studio {
                    StudioMapMetric(title: "spots", value: visibleSpots.count, symbol: "waveform")
                    StudioMapMetric(title: "mapped", value: mappedSpots.count, symbol: "mappin.and.ellipse")
                } else {
                    Text("\(visibleSpots.count) spots · \(displayedStations.count) stations · \(mappedSpots.count) mapped")
                        .monospacedDigit()
                }
                Spacer()
                Text("Map markers show the center of each reported grid.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(studio ? 14 : 18)
    }

    private var header: some View {
        HStack {
            if studio {
                StudioMapTitle(title: "WSPR Propagation Map", symbol: "globe.americas.fill",
                               subtitle: "\(band.label) · \(band.dialLabel) USB · 2 min UTC slots",
                               status: receptionLabel, active: receiving || importBusy)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label("WSPR Propagation Map", systemImage: "globe.americas.fill").font(.title2.bold())
                    Text("Map amateur radio beacons heard by your antenna.").foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Import Spots or WAV", systemImage: "square.and.arrow.down") { importing = true }
                .disabled(importBusy)
            Button(running ? "Stop Listening" : "Start Listening",
                   systemImage: running ? "stop.fill" : "dot.radiowaves.left.and.right") {
                if running { stop() }
                else if usesKenwood { start(receiverID: nil, antenna: antenna) }
                else {
                    let input = antenna
                    receiverChoice.run(on: receiver, session: session) { start(receiverID: $0, antenna: input) }
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(studio ? (running ? Color.red : StudioDeskColors.accent) : nil)
            .disabled(!running && (!canStart || decoderURL == nil))
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Source", selection: $inputSource) {
                    ForEach(DigitalReceiverSource.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize().disabled(running)
                if !usesKenwood {
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: session.assignedReceiver(for: .wspr))
                }
                if showsAntennaPicker {
                    SDRplayAntennaPicker(antenna: $antenna, supportsHighZ: true)
                        .disabled(running)
                        .help("Stop listening to switch antenna inputs.")
                }
            }
            if usesKenwood { KenwoodDigitalControls(input: kenwoodInput, portID: $kenwoodPortID, audioID: $kenwoodAudioID) }
            HStack(spacing: 10) {
                Picker("Band", selection: $band) {
                    ForEach(WSPRBand.allCases) { band in Text(band.label).tag(band) }
                }
                .fixedSize()
                .disabled(running || importBusy)
                if !studio {
                    Text("\(band.dialLabel) USB").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                TextField("My grid", text: $receiverGrid, prompt: Text("e.g. FM05"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 145)
                    .help("Optional Maidenhead grid locator. Skywave uses it to calculate approximate distances locally.")
                Button("Fit Map", systemImage: "arrow.up.left.and.arrow.down.right", action: fitMap)
                    .disabled(mappedSpots.isEmpty && origin == nil)
            }
            if !usesKenwood, let receiver = session.assignedReceiver(for: .wspr) ?? receiver {
                ServiceReceiverGainControls(session: session, band: .wspr, receiver: receiver,
                                            tunerFrequency: band.rawValue + ReceiverMode.amateurUSB.tunerOffset,
                                            antenna: antenna, gain: Binding(
                                                get: { session.wsprGain(for: receiver) },
                                                set: { session.setWSPRGain($0, for: receiver) }
                                            ))
            }
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                let title = decoderURL == nil ? "Select WSJT-X to decode live signals or WAV recordings." : "WSJT-X decoder ready"
                if studio {
                    StudioStatus(label: title, color: decoderURL == nil ? .orange : .green)
                } else {
                    Image(systemName: decoderURL == nil ? "exclamationmark.circle" : "checkmark.circle.fill")
                        .foregroundStyle(decoderURL == nil ? Color.orange : Color.green)
                    Text(title).font(.callout)
                }
                Spacer()
                Button("Choose Decoder…", action: chooseDecoder).disabled(running || importBusy)
                if decoderURL == nil, let url = URL(string: "https://wsjt.sourceforge.io/downloads.html") {
                    Link("Get WSJT-X", destination: url)
                }
            }
            DecoderTrainingControl(training: training, running: running)
            Text(usesKenwood ? kenwoodInput.status : !running && session.scanning && receiver == nil
                 ? "Choose a free receiver to listen for WSPR." : session.wsprReceiverStatus)
                .font(.callout).foregroundStyle(.secondary)
            if let resultStatus { Text(resultStatus).font(.callout).foregroundStyle(.secondary) }
            if let historyError { Text(historyError).font(.caption).foregroundStyle(.orange) }
        }
    }

    private var map: some View {
        return Map(position: $camera, selection: $selection) {
            if let origin { Marker("My grid", systemImage: "house.fill", coordinate: origin.coordinate).tint(.orange) }
            ForEach(mappedSpots, id: \.stationKey) { spot in
                if let coordinate = coordinate(for: spot) {
                    Marker(spot.callsign, systemImage: "antenna.radiowaves.left.and.right", coordinate: coordinate)
                        .tint(spot.source == .live ? .teal : .indigo)
                        .tag(spot.stationKey)
                }
            }
            if let origin, let selectedSpot = mappedSpots.first(where: { $0.stationKey == selection }),
               let coordinate = coordinate(for: selectedSpot) {
                MapPolyline(coordinates: [origin.coordinate, coordinate], contourStyle: .geodesic)
                    .stroke(.cyan, lineWidth: 2)
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls {
            MapCompass()
            MapScaleView()
            MapZoomStepper()
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .topLeading) {
            if mappedSpots.isEmpty {
                Text("Grid locations appear after a decode or import.")
                    .font(.caption)
                    .padding(9)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                    .padding(9)
                    .allowsHitTesting(false)
            }
        }
    }

    private func stationList(_ stations: [WSPRSpot]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if studio {
                StudioMapListHeader(title: "Stations", count: stations.count, symbol: "antenna.radiowaves.left.and.right")
            }
            HStack {
                Picker("Source", selection: $sourceFilter) {
                    Text("All sources").tag(nil as WSPRSpot.Source?)
                    Text("Live").tag(WSPRSpot.Source.live as WSPRSpot.Source?)
                    Text("Imported").tag(WSPRSpot.Source.imported as WSPRSpot.Source?)
                }
                Picker("Sort", selection: $sort) {
                    ForEach(Sort.allCases) { value in Text(value.rawValue).tag(value) }
                }
            }
            .labelsHidden()
            if let strongest = visibleSpots.max(by: { $0.snr < $1.snr }) {
                Label("Best SNR · \(strongest.callsign) · \(strongest.snr) dB", systemImage: "waveform.path")
                    .font(.caption.weight(.semibold))
            }
            if origin != nil, let farthest = visibleSpots.compactMap({ spot in distance(to: spot).map { (spot, $0) } })
                .max(by: { $0.1 < $1.1 }) {
                Label("Farthest · \(farthest.0.callsign) · \(Int(farthest.1).formatted()) km", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.caption.weight(.semibold))
            }
            if stations.isEmpty {
                ContentUnavailableView("No WSPR spots", systemImage: "waveform.path",
                                       description: Text("Start listening, or open a WSJT-X ALL_WSPR.TXT log."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(stations) { spot in stationRow(spot) }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func stationRow(_ spot: WSPRSpot) -> some View {
        Button {
            if selection == spot.stationKey { focusStation(spot.stationKey) }
            else { selection = spot.stationKey }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(spot.callsign == "..." ? "Unresolved callsign" : spot.callsign).fontWeight(.semibold)
                    Text(spot.locator ?? "No grid").foregroundStyle(.secondary)
                    Spacer()
                    Text("\(spot.snr) dB").monospacedDigit()
                        .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                }
                HStack(spacing: 6) {
                    Text(Self.utcDate.string(from: spot.time))
                    Text("·")
                    Text(String(format: "%.6f MHz", spot.frequency))
                    if let distance = distance(to: spot) { Text("· \(Int(distance).formatted()) km") }
                    Spacer(minLength: 0)
                }
                Text("\(spot.power) dBm · \(spot.source == .live ? "Live" : "Imported")")
            }
            .font(.caption)
            .padding(8)
            .foregroundStyle(.primary)
            .background {
                let shape = RoundedRectangle(cornerRadius: 7)
                if studio {
                    let selected = selection == spot.stationKey
                    shape.fill(selected ? StudioDeskColors.accent.opacity(0.14) : StudioDeskColors.workArea)
                        .overlay(shape.strokeBorder(selected ? StudioDeskColors.accent : StudioDeskColors.border))
                } else {
                    shape.fill(selection == spot.stationKey ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.07))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == spot.stationKey ? .isSelected : [])
    }

    private func coordinate(for spot: WSPRSpot) -> CLLocationCoordinate2D? {
        spot.locator.flatMap(WSPRGrid.init)?.coordinate
    }

    private func fitMap() {
        selection = nil
        let plotted = WSPRMapLayout.plottedSpots(visibleSpots, selectedID: nil)
        guard let rect = WSPRMapLayout.fittingRect(for: plotted, origin: origin) else {
            camera = .rect(.world)
            return
        }
        camera = .rect(rect)
    }

    private func focusStation(_ id: String) {
        guard let spot = mappedSpots.first(where: { $0.stationKey == id }),
              let coordinate = coordinate(for: spot) else { return }
        camera = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 1_300_000,
                                           longitudinalMeters: 1_300_000))
    }

    private func distance(to spot: WSPRSpot) -> Double? {
        guard let origin, let location = spot.locator.flatMap(WSPRGrid.init) else { return nil }
        return CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            .distance(from: CLLocation(latitude: location.latitude, longitude: location.longitude)) / 1_000
    }

    private func setup() {
        if !decoderPath.isEmpty {
            decoderURL = WSPRDecoder.executable(at: URL(fileURLWithPath: decoderPath))
        }
        if decoderURL == nil { decoderURL = WSPRDecoder.findInstalled() }
        guard !loadedHistory else { return }
        loadedHistory = true
        antenna = session.selectedAntenna
        do {
            let url = try historyURL()
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try WSPRFiles.read(url, maxBytes: 8_000_000)
                spots = try JSONDecoder().decode([WSPRSpot].self, from: data)
            }
        } catch { historyError = "WSPR history could not be read. \(error.localizedDescription)" }
        // Frame saved stations once when opening; subsequent decodes leave the camera alone.
        fitMap()
    }

    private func chooseDecoder() {
        let panel = NSOpenPanel()
        panel.title = "Choose WSJT-X or its wsprd decoder"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        guard let executable = WSPRDecoder.executable(at: selected) else {
            resultStatus = "The selected item does not contain a runnable wsprd decoder."
            return
        }
        decoderURL = executable
        decoderPath = executable.path
        resultStatus = nil
    }

    private func start(receiverID: UInt32?, antenna: ReceiverAntenna) {
        guard let decoderURL else { return }
        do {
            let decoder = try WSPRDecoder(executable: decoderURL)
            let id = UUID()
            let frequency = band.rawValue
            let source = DecoderTrainingSource.live(receiver, in: session)
            let capture = WSPRCapture { recording in
                decoder.submit(recording, frequency: frequency, source: .live) { result in
                    Task { @MainActor in
                        guard liveRun == id, !usesKenwood || kenwoodInput.receiving else { return }
                        if case .success(let spots) = result {
                            let hits = spots.filter { $0.source == .live }.map { FTDecode.fromWSPR($0, dial: frequency) }
                            if !usesKenwood { session.noteWSPRDecodes(hits) }
                            training.receive(recording, decoded: hits, mode: .wspr, dial: frequency,
                                source: source, store: session.discoveryFleet.journal.training)
                        }
                        apply(result, time: recording.start)
                        if case .failure = result { stop() }
                    }
                }
            }
            let receiveAudio: @Sendable ([Float], Date) -> Void = { samples, time in
                capture.append(samples, endingAt: time)
            }
            let started: Bool
            if usesKenwood {
                kenwoodInput.start(session: session, owner: .wspr, mode: "WSPR", frequency: frequency,
                                   portID: kenwoodPortID, audioID: kenwoodAudioID, receive: receiveAudio)
                started = kenwoodInput.active
            } else {
                started = session.startWSPRListening(frequency: frequency, receiverID: receiverID, antenna: antenna, onAudio: receiveAudio)
            }
            if started {
                liveRun = id
                resultStatus = "First results arrive after the receiver completes a full UTC slot."
            } else { resultStatus = nil }
        } catch { resultStatus = error.localizedDescription }
    }

    private func stop() {
        liveRun = nil
        if usesKenwood { kenwoodInput.stop() } else { session.stopWSPRListening() }
    }

    private func importFile(_ url: URL) {
        let isWave = url.pathExtension.lowercased() == "wav"
        if isWave, decoderURL == nil {
            resultStatus = "Choose the WSJT-X decoder before importing a recording."
            return
        }
        let id = UUID()
        importID = id
        resultStatus = isWave ? "Decoding the recording…" : "Reading WSPR spots…"
        let selectedDecoder = decoderURL
        let frequency = band.rawValue
        Task {
            let loaded = await Task.detached(priority: .utility) {
                Result {
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    if isWave { return Import.wave(try WSPRRecording.readWave(url)) }
                    let data = try WSPRFiles.read(url, maxBytes: 32_000_000)
                    let parsed = WSPRSpot.parse(String(decoding: data, as: UTF8.self), source: .imported)
                    guard !parsed.isEmpty else { throw WSPRError.message("No WSPR spots found in the selected text log.") }
                    return Import.spots(parsed)
                }
            }.value
            guard importID == id else { return }
            do {
                switch try loaded.get() {
                case .spots(let imported):
                    apply(.success(imported), time: nil)
                    importID = nil
                case .wave(let recording):
                    guard let selectedDecoder else { throw WSPRError.message("Choose a decoder and retry.") }
                    let decoder = try WSPRDecoder(executable: selectedDecoder)
                    decoder.submit(recording, frequency: frequency, source: .imported) { result in
                        Task { @MainActor in
                            guard importID == id else { return }
                            apply(result, time: recording.start)
                            importID = nil
                        }
                    }
                }
            } catch {
                resultStatus = error.localizedDescription
                importID = nil
            }
        }
    }

    private enum Import: Sendable {
        case spots([WSPRSpot])
        case wave(WSPRRecording)
    }

    private func apply(_ result: Result<[WSPRSpot], Error>, time: Date?) {
        switch result {
        case .failure(let error):
            resultStatus = error.localizedDescription
        case .success(let decoded):
            let slot = time.map { " · \(Self.utcTime.string(from: $0))" } ?? ""
            var ids = Set(spots.map(\.id))
            let newSpots = decoded.filter { ids.insert($0.id).inserted }
            resultStatus = "\(decoded.count) decoded · \(newSpots.count) new\(slot)"
            guard !newSpots.isEmpty else { return }
            spots = Array((spots + newSpots).sorted { $0.time > $1.time }.prefix(Self.historyLimit))
            do {
                let url = try historyURL()
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(spots).write(to: url, options: .atomic)
                historyError = nil
            } catch { historyError = "WSPR history could not be saved. \(error.localizedDescription)" }
        }
    }
}

struct WSPRAntennaGuide: View {
    @Environment(\.studioMapDetail) private var studio
    @Binding var expanded: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Use a wire dipole cut for the band you select, or an HF receive loop rated for that band. For 20 meters, a dipole is roughly 33 feet end to end.")
                Text("Try 20 or 30 meters to start. Keep the antenna away from switching power supplies and USB hubs. A VHF attic antenna is unlikely to hear weak HF beacons well.")
                    .foregroundStyle(.secondary)
                Text("WSPR decodes begin on even UTC minutes. Set macOS to use automatic date and time, and leave the receiver running through at least one full two-minute slot.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.top, 8)
            .padding(.leading, studio ? 6 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Antenna and reception guide", systemImage: "antenna.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
        }
        .padding(studio ? 0 : 10)
        .background(.quaternary.opacity(studio ? 0 : 0.25), in: RoundedRectangle(cornerRadius: 9))
        .studioToolPanel(studio, padding: 9)
    }
}
