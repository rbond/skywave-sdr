import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct WeatherFaxView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var receiverChoice = ServiceReceiverChoice()
    @ObservedObject var session: RadioSession
    @State private var stationID = WeatherFaxStation.allCases[0].id
    @State private var carrier = WeatherFaxStation.allCases[0].carriers[0]
    @State private var pixels = Data()
    @State private var image: NSImage?
    @State private var decoder: WeatherFaxDecoder?
    @State private var run: UUID?
    @State private var status = "Choose a station and frequency."
    @State private var scheduled: Task<Void, Never>?
    @State private var scheduledTime: Date?
    @State private var scheduledStop: Task<Void, Never>?
    @State private var liveCaptureName = ""
    @State private var receivingImage = false

    @State private var guideExpanded = false
    private let archive: URL

    init(session: RadioSession, archive: URL? = nil, guideExpanded: Bool = false) {
        self.session = session
        self.archive = archive ?? URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/Weather Fax", isDirectory: true)
        _guideExpanded = State(initialValue: guideExpanded)
    }

    private var station: WeatherFaxStation { WeatherFaxStation.allCases.first { $0.id == stationID } ?? WeatherFaxStation.allCases[0] }
    private var listening: Bool { session.receiverActivities.contains(.weatherFax) }
    private var device: RadioDevice? {
        session.receiverForDigitalReception(.weatherFax, frequency: carrier - 1_900, mode: .amateurUSB,
                                            requestedID: receiverChoice.requestedID)
    }
    private var setupLocked: Bool { listening || scheduled != nil }
    private var rowCount: Int { pixels.count / WeatherFaxDecoder.width }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 12) {
            HStack {
                if studio {
                    StudioMapTitle(title: "Shortwave Weather Fax", symbol: "photo.on.rectangle",
                                   subtitle: "NOAA marine charts · HF radio",
                                   status: listening ? "Listening" : scheduled == nil ? "Standby" : "Scheduled",
                                   active: listening)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Shortwave Weather Fax", systemImage: "photo.on.rectangle").font(.title2.bold())
                        Text("Receive NOAA marine charts over HF radio").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(listening ? "Stop Listening" : "Start Listening",
                       systemImage: listening ? "stop.fill" : "dot.radiowaves.left.and.right") {
                    if listening { session.stopWeatherFax() }
                    else {
                        receiverChoice.run(on: device, session: session) { id in start(receiverID: id) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!listening && (device == nil || scheduled != nil))
            }
            broadcastControls
            if let image {
                ScrollView([.vertical, .horizontal]) {
                    Image(nsImage: image).resizable().interpolation(.medium).scaledToFit()
                        .frame(maxWidth: 850)
                        .accessibilityLabel("Received shortwave weather fax")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .studioInsetBackground(studio, opacity: 0.12, radius: 8)
            } else {
                ContentUnavailableView(listening ? "Waiting for a Chart" : "No Chart Yet",
                    systemImage: "photo.on.rectangle",
                    description: Text("Skywave looks for the broadcast’s phasing signal and draws the chart as it arrives."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .studioToolPanel(studio)
            }
            HStack {
                Text("\(rowCount) lines · 120 lines/min · IOC 576").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Start Image Now") { decoder?.startImageManually() }.disabled(!listening)
                Button("Save Chart…", action: exportImage).disabled(rowCount == 0)
                Button("Open Archive") { NSWorkspace.shared.open(archive) }
                    .disabled(!FileManager.default.fileExists(atPath: archive.path))
            }
            .studioToolPanel(studio, padding: 8)
            DisclosureGroup(isExpanded: $guideExpanded) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Use an HF receive loop or a shortwave wire antenna. Check the broadcast schedule for active carriers. Lower frequencies often work better after dark.")
                    Text("Scheduled reception needs this window open and the Mac awake. It checks that the tuner is free and listens for up to 30 minutes.")
                    if let link = URL(string: "https://ocean.weather.gov/fax_schedules.php") {
                        Link("NOAA broadcast and product schedules", destination: link)
                    }
                }
                .font(.callout).foregroundStyle(.secondary).padding(.top, 6)
            } label: {
                if studio {
                    StudioSectionHeader(title: "Antenna and reception guide", symbol: "antenna.radiowaves.left.and.right")
                } else { Text("Antenna and reception guide") }
            }
            .studioToolPanel(studio, padding: 8)
        }
        .padding(studio ? 16 : 18)
        .frame(minWidth: 830, minHeight: 590)
        .onChange(of: session.weatherFaxStatus) { _, value in
            if run != nil && !receivingImage { status = value }
        }
        .onChange(of: listening) { _, listening in
            if !listening {
                if run != nil { status = session.weatherFaxStatus }
                run = nil
                decoder = nil
                receivingImage = false
                scheduledStop?.cancel()
                scheduledStop = nil
            }
        }
        .onDisappear {
            cancelSchedule()
            scheduledStop?.cancel()
            session.stopWeatherFax()
        }
        .studioToolWindow()
    }

    private var broadcastControls: some View {
        VStack(alignment: .leading, spacing: studio ? 9 : 12) {
            ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: session.assignedReceiver(for: .weatherFax))
                .disabled(scheduled != nil)
            HStack {
                Picker("Station", selection: $stationID) {
                    ForEach(WeatherFaxStation.allCases) { item in
                        Text("\(item.name) · \(item.call)").tag(item.id)
                    }
                }
                .disabled(setupLocked)
                .onChange(of: stationID) { _, _ in carrier = station.carriers[0] }
                Picker("Carrier", selection: $carrier) {
                    ForEach(station.carriers, id: \.self) { value in Text(frequency(value)).tag(value) }
                }
                .disabled(setupLocked)
                Spacer()
                Text("USB dial \(frequency(carrier - 1_900))")
                    .font(studio ? .callout.monospacedDigit().weight(.semibold) : .caption.monospacedDigit())
                    .foregroundStyle(studio ? StudioDeskColors.highlight : Color.secondary)
            }
            if studio { Divider() }
            HStack {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let next = scheduledTime ?? station.nextBroadcast(after: context.date)
                    Text("\(scheduledTime == nil ? "Next scheduled start" : "Listening scheduled") · \(utc(next))")
                        .font(.callout.monospacedDigit())
                }
                Spacer()
                Button(scheduled == nil ? "Listen at Next Broadcast" : "Cancel Schedule",
                       systemImage: scheduled == nil ? "clock" : "xmark.circle") {
                    if scheduled == nil { schedule() } else { cancelSchedule() }
                }
                .disabled(listening)
            }
            Text(status)
                .font(.callout).foregroundStyle(.secondary)
        }
        .studioToolPanel(studio)
    }

    private func frequency(_ hz: UInt32) -> String { String(format: "%.4f MHz", Double(hz) / 1e6) }

    private func utc(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "MMM d, HH:mm 'UTC'"
        return formatter.string(from: date)
    }

    private func start(receiverID: UInt32?, scheduledCapture: Bool = false) {
        let token = UUID()
        let next = WeatherFaxDecoder { event in
            Task { @MainActor in
                if run == token { handle(event) }
            }
        }
        guard session.startWeatherFax(frequency: carrier - 1_900, receiverID: receiverID, onAudio: { samples, _ in next.append(samples) }) else {
            status = session.weatherFaxStatus
            return
        }
        liveCaptureName = station.call
        run = token
        decoder = next
        status = session.weatherFaxStatus
        if scheduledCapture {
            scheduledStop = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(1_800)) } catch { return }
                if run == token { session.stopWeatherFax() }
            }
        }
    }

    private func schedule() {
        let next = station.nextBroadcast(after: .now)
        scheduledTime = next
        let delay = max(0, next.timeIntervalSinceNow - 10)
        scheduled = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            scheduled = nil
            scheduledTime = nil
            guard let device else {
                status = "Scheduled capture skipped because no compatible receiver was available."
                return
            }
            if device.id == session.listeningReceiver?.id, session.radio.snapshot().running {
                status = "Scheduled capture skipped because its receiver was in use."
                return
            }
            start(receiverID: device.id, scheduledCapture: true)
        }
        status = "Scheduled for \(utc(next)). Leave this window open."
    }

    private func cancelSchedule() {
        if scheduled != nil { status = "Scheduled reception canceled." }
        scheduled?.cancel()
        scheduled = nil
        scheduledTime = nil
    }

    private func handle(_ event: WeatherFaxDecoder.Event) {
        switch event {
        case .started:
            pixels = Data()
            image = nil
            receivingImage = true
            status = "Receiving chart…"
        case .rows(let rows):
            pixels.append(rows)
            if let graphic = chartImage() { image = NSImage(cgImage: graphic, size: .zero) }
        case .completed:
            receivingImage = false
            guard let png = pngData() else { return }
            let date = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
            let file = archive.appendingPathComponent("\(liveCaptureName)-\(date)-\(UUID().uuidString.prefix(6)).png")
            do {
                try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
                try png.write(to: file, options: .atomic)
                status = "Saved chart to the Weather Fax archive."
            } catch {
                status = "Couldn’t save the chart. \(error.localizedDescription)"
            }
        }
    }

    private func chartImage() -> CGImage? {
        guard rowCount > 0, let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: WeatherFaxDecoder.width, height: rowCount, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: WeatherFaxDecoder.width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func pngData() -> Data? {
        chartImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    private func exportImage() {
        guard let png = pngData() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Weather Fax.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try png.write(to: url, options: .atomic) }
        catch { status = "Couldn’t export the chart. \(error.localizedDescription)" }
    }
}
