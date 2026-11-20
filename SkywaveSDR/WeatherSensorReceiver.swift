import Combine
import Darwin
import Foundation

enum WeatherSensorBand: Int, CaseIterable, Identifiable {
    case uhf433 = 433_920_000
    case uhf915 = 915_000_000

    var id: Self { self }
    var label: String { self == .uhf433 ? "433.92 MHz" : "915 MHz" }
    var whip: String { self == .uhf433 ? "17 cm (6.8 in)" : "8 cm (3.2 in)" }
}

enum WeatherSensorMetric: String, CaseIterable, Identifiable {
    case temperature = "Temperature"
    case humidity = "Humidity"
    case wind = "Wind"
    case gust = "Gust"
    case windDirection = "Wind Direction"
    case rainfall = "Rain Total"
    case rainRate = "Rain Rate"
    case pressure = "Pressure"
    case soilMoisture = "Soil Moisture"
    case uvIndex = "UV Index"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .temperature: "thermometer.medium"
        case .humidity, .soilMoisture: "humidity"
        case .wind, .gust: "wind"
        case .windDirection: "location.north"
        case .rainfall, .rainRate: "cloud.rain"
        case .pressure: "gauge.with.dots.needle.50percent"
        case .uvIndex: "sun.max"
        }
    }

    private var usesUSUnits: Bool { Locale.current.measurementSystem == .us }

    var unit: String {
        switch self {
        case .temperature: usesUSUnits ? "°F" : "°C"
        case .humidity, .soilMoisture: "%"
        case .wind, .gust: usesUSUnits ? "mph" : "km/h"
        case .windDirection: "°"
        case .rainfall: usesUSUnits ? "in" : "mm"
        case .rainRate: usesUSUnits ? "in/h" : "mm/h"
        case .pressure: "hPa"
        case .uvIndex: "UVI"
        }
    }

    func displayValue(_ value: Double) -> Double {
        switch self {
        case .temperature: usesUSUnits ? value * 1.8 + 32 : value
        case .wind, .gust: value * (usesUSUnits ? 2.23694 : 3.6)
        case .rainfall, .rainRate: usesUSUnits ? value / 25.4 : value
        default: value
        }
    }

    func formatted(_ value: Double) -> String {
        let precision = switch self {
        case .humidity, .windDirection, .soilMoisture: 0
        case .rainfall, .rainRate: usesUSUnits ? 2 : 1
        default: 1
        }
        return displayValue(value).formatted(.number.precision(.fractionLength(precision))) + " " + unit
    }
}

enum WeatherSensorSource: String, Hashable {
    case live = "Live"
    case imported = "Imported"
    case demo = "Sample data"
}

enum WeatherSensorReceptionStatus: String {
    case live = "Live"
    case stale = "Stale"
    case stopped = "Stopped"
    case imported = "Imported"
    case sample = "Sample data"
}

struct WeatherSensorReading {
    struct Key: Hashable {
        let band: WeatherSensorBand
        let source: WeatherSensorSource
        let model: String
        let sensorID: String
        let channel: String?
    }

    let key: Key
    let time: Date
    let values: [WeatherSensorMetric: Double]
    let battery: Double?
}

struct WeatherSensorSeries: Identifiable {
    struct Point: Identifiable {
        let id = UUID()
        let time: Date
        let value: Double
    }

    let id: WeatherSensorReading.Key
    var history: [WeatherSensorMetric: [Point]] = [:]
    var lastSeen: Date
    var battery: Double?
    private var batteryTime: Date = .distantPast

    var staleAt: Date { lastSeen.addingTimeInterval(10 * 60) }

    func receptionStatus(listeningOn band: WeatherSensorBand?, at now: Date) -> WeatherSensorReceptionStatus {
        switch id.source {
        case .live where band != id.band: .stopped
        case .live: now >= staleAt ? .stale : .live
        case .imported: .imported
        case .demo: .sample
        }
    }

    init(_ reading: WeatherSensorReading) {
        id = reading.key
        lastSeen = reading.time
        add(reading)
    }

    mutating func add(_ reading: WeatherSensorReading) {
        lastSeen = max(lastSeen, reading.time)
        if let battery = reading.battery, reading.time >= batteryTime {
            self.battery = battery
            batteryTime = reading.time
        }
        for (metric, value) in reading.values {
            var points = history[metric] ?? []
            if points.contains(where: { $0.time == reading.time && $0.value == value }) { continue }
            let point = Point(time: reading.time, value: value)
            if let index = points.firstIndex(where: { $0.time > point.time }) {
                points.insert(point, at: index)
            } else {
                points.append(point)
            }
            if points.count > 240 { points.removeFirst(points.count - 240) }
            history[metric] = points
        }
    }
}

enum WeatherSensorPackets {
    static func decode(_ bytes: Data, band: WeatherSensorBand, source: WeatherSensorSource,
                       receivedAt: Date = .now) -> WeatherSensorReading? {
        guard bytes.count <= 16_384,
              let packet = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              let model = label(packet["model"]), let sensorID = label(packet["id"]) else { return nil }

        func number(_ key: String) -> Double? {
            let value = (packet[key] as? NSNumber)?.doubleValue ?? (packet[key] as? String).flatMap(Double.init)
            return value?.isFinite == true ? value : nil
        }

        let temperature = number("temperature_C") ?? number("temperature_F").map { ($0 - 32) / 1.8 }
        let wind = number("wind_avg_m_s") ?? number("wind_avg_km_h").map { $0 / 3.6 }
            ?? number("wind_avg_mi_h").map { $0 * 0.44704 }
        let gust = number("wind_max_m_s") ?? number("wind_max_km_h").map { $0 / 3.6 }
            ?? number("wind_max_mi_h").map { $0 * 0.44704 }
        let fields: [(WeatherSensorMetric, Double?, ClosedRange<Double>)] = [
            (.temperature, temperature, -100...100),
            (.humidity, number("humidity"), 0...100),
            (.wind, wind, 0...150),
            (.gust, gust, 0...150),
            (.windDirection, number("wind_dir_deg"), 0...360),
            (.rainfall, number("rain_mm") ?? number("rain_in").map { $0 * 25.4 }, 0...1_000_000),
            (.rainRate, number("rain_rate_mm_h") ?? number("rain_rate_in_h").map { $0 * 25.4 }, 0...3_000),
            (.pressure, number("pressure_hPa"), 200...1_200),
            (.soilMoisture, number("moisture"), 0...100),
            (.uvIndex, number("uvi") ?? number("uv_index"), 0...30)
        ]
        var values: [WeatherSensorMetric: Double] = [:]
        for (metric, value, range) in fields {
            if let value, range.contains(value) { values[metric] = value }
        }
        guard !values.isEmpty else { return nil }

        // Live runs request Unix time. Imported logs may use ISO 8601 or rtl_433's local timestamp.
        let time: Date
        if let seconds = number("time"), (946_684_800...4_102_444_800).contains(seconds) {
            time = Date(timeIntervalSince1970: seconds)
        } else if let date = packet["time"] as? String {
            time = (try? Date(date, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
                ?? (try? Date(date, strategy: .iso8601))
                ?? localDate(date)
                ?? receivedAt
        } else {
            time = receivedAt
        }
        let battery = number("battery_ok").flatMap { (0...1).contains($0) ? $0 : nil }
        let key = WeatherSensorReading.Key(band: band, source: source, model: model,
                                           sensorID: sensorID, channel: label(packet["channel"]))
        return WeatherSensorReading(key: key, time: time, values: values, battery: battery)
    }

    private static func localDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: value)
    }

    private static func label(_ field: Any?) -> String? {
        let text = (field as? String) ?? (field as? NSNumber)?.stringValue
        guard let text, !text.isEmpty, text.count <= 96,
              text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return text
    }
}

@MainActor
final class WeatherSensorReceiver: ObservableObject {
    static let receiverOwner = "Backyard Weather Sensors"

    @Published private(set) var sensors: [WeatherSensorReading.Key: WeatherSensorSeries] = [:]
    @Published private(set) var status = "Choose your sensor’s frequency or load sample readings."
    @Published private(set) var busy = false
    @Published private(set) var listeningBand: WeatherSensorBand?
    @Published private(set) var problem = false

    private var process: Process?
    private var sampleFeed: IQPipeFeed?
    private var stopRequested = false

    static func executable(preferredPath: String) -> URL? {
        if !preferredPath.isEmpty {
            return FileManager.default.isExecutableFile(atPath: preferredPath) ? URL(fileURLWithPath: preferredPath) : nil
        }
        let localRelativePath = "weather-sensors/build/src/rtl_433"
        var paths: [String] = []
        if let directory = Bundle.main.skywaveDecoderTools {
            paths.append(directory.appendingPathComponent(localRelativePath).path)
        }
        paths += ["/opt/homebrew/bin/rtl_433", "/usr/local/bin/rtl_433", "/opt/local/bin/rtl_433"]
        var parent = Bundle.main.bundleURL.deletingLastPathComponent()
        while parent.path != "/" {
            if parent.lastPathComponent == ".build" {
                paths.append(parent.appendingPathComponent("tools/" + localRelativePath).path)
                break
            }
            parent.deleteLastPathComponent()
        }
        return paths.first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }

    func start(band: WeatherSensorBand, decoder: URL, session: RadioSession, receiverID: UInt32? = nil,
               antenna: ReceiverAntenna = .a) async {
        guard !busy, !Task.isCancelled else { return }
        busy = true
        problem = false
        stopRequested = false
        status = "Connecting to the USB receiver…"
        let acquired = await session.releaseForExternalReceiver(Self.receiverOwner, receiverID: receiverID,
                                                                frequency: UInt32(band.rawValue))
        guard acquired else {
            finish("The USB receiver is busy or unavailable.", error: true)
            return
        }
        if stopRequested || Task.isCancelled {
            session.restoreAfterExternalReceiver(Self.receiverOwner)
            finish("Listening stopped.")
            return
        }

        let child = Process()
        let output = Pipe()
        guard let device = session.externalReceiver(for: Self.receiverOwner) else {
            session.restoreAfterExternalReceiver(Self.receiverOwner)
            finish("The USB receiver is unavailable.", error: true)
            return
        }
        let input: (pipe: Pipe, feed: IQPipeFeed, radio: ReceiverRadio)?
        if device.family == .sdrplay {
            let pipe = Pipe()
            guard let radio = session.radio as? ReceiverRadio,
                  fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                session.restoreAfterExternalReceiver(Self.receiverOwner)
                finish("Couldn’t open the RSP2pro sample pipe.", error: true)
                return
            }
            input = (pipe, IQPipeFeed(), radio)
            child.standardInput = pipe
        } else {
            input = nil
            child.standardInput = FileHandle.nullDevice
        }
        child.executableURL = decoder
        child.standardOutput = output
        child.standardError = output
        do {
            let source = input == nil ? ["-d", String(try session.rtlDeviceIndex(for: device))] : ["-r", "cs16:-"]
            child.arguments = ["-c", "0"] + source + ["-f", String(band.rawValue), "-s", "250000",
                              "-C", "si", "-M", "time:unix:usec", "-F", "json", "-F", "log"]
            try child.run()
        } catch {
            SkywaveLog.failure(.decoder, "Could not start the backyard sensor decoder.", error)
            session.restoreAfterExternalReceiver(Self.receiverOwner)
            finish("Couldn’t open rtl_433. \(error.localizedDescription)", error: true)
            return
        }

        process = child
        sampleFeed = input?.feed
        listeningBand = band
        let feedFinished = DispatchGroup()
        if let input {
            DispatchQueue.global(qos: .utility).async(group: feedFinished) {
                input.feed.stream(radio: input.radio, device: device.id, antenna: antenna,
                                  to: input.pipe.fileHandleForWriting) {
                    try $0.configureWeatherSensors(frequency: UInt32(band.rawValue))
                }
            }
        }
        status = "Listening at \(band.label) · waiting for supported sensors."
        DispatchQueue.global(qos: .utility).async {
            let stream = output.fileHandleForReading
            var pending = Data()
            var lastDiagnostic = ""
            while true {
                // Read each available batch without waiting for a full buffer or decoder exit.
                let chunk = stream.availableData
                guard !chunk.isEmpty else { break }
                pending.append(chunk)
                let lines = pending.split(separator: 10, omittingEmptySubsequences: false)
                let readings = lines.dropLast().compactMap { line -> WeatherSensorReading? in
                    let data = Data(line)
                    if let event = WeatherSensorPackets.decode(data, band: band, source: .live) { return event }
                    if data.first != 123, let text = String(data: data, encoding: .utf8),
                       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        lastDiagnostic = String(text.prefix(300))
                    }
                    return nil
                }
                pending = lines.last.map { Data($0.suffix(16_384)) } ?? Data()
                if !readings.isEmpty {
                    DispatchQueue.main.async {
                        self.ingest(readings)
                        if !self.stopRequested { self.status = "Receiving sensor packets at \(band.label)." }
                    }
                }
            }
            child.waitUntilExit()
            input?.feed.cancel()
            feedFinished.wait()
            let diagnostic = lastDiagnostic
            DispatchQueue.main.async {
                SkywaveLog.decoderExit("Backyard sensor decoder", status: child.terminationStatus,
                                       signaled: child.terminationReason == .uncaughtSignal, expected: self.stopRequested)
                session.restoreAfterExternalReceiver(Self.receiverOwner)
                if self.stopRequested {
                    self.finish("Listening stopped.")
                } else if let error = input?.feed.error {
                    self.finish(error, error: true)
                } else {
                    let detail = diagnostic.isEmpty ? "Exit status \(child.terminationStatus)." : diagnostic
                    self.finish("rtl_433 stopped. \(detail)", error: true)
                }
            }
        }
    }

    func stop() {
        guard busy, !stopRequested else { return }
        stopRequested = true
        listeningBand = nil
        status = "Stopping reception…"
        sampleFeed?.cancel()
        guard let child = process, child.isRunning else { return }
        child.interrupt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.process === child, child.isRunning { child.terminate() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.process === child, child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }

    func stopForApplicationTermination() {
        stopRequested = true
        listeningBand = nil
        sampleFeed?.cancel()
        guard let child = process, child.isRunning else { return }
        child.terminate()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.4
        while child.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if child.isRunning { kill(child.processIdentifier, SIGKILL) }
    }

    private func finish(_ message: String, error: Bool = false) {
        process = nil
        sampleFeed = nil
        listeningBand = nil
        busy = false
        stopRequested = false
        problem = error
        status = message
    }

    func showError(_ message: String) {
        problem = true
        status = message
    }

    func ingest(_ readings: [WeatherSensorReading]) {
        var updated = sensors
        for reading in readings {
            if updated[reading.key] != nil {
                updated[reading.key]?.add(reading)
            } else {
                if updated.count >= 120, let oldest = updated.min(by: { $0.value.lastSeen < $1.value.lastSeen }) {
                    updated.removeValue(forKey: oldest.key)
                }
                updated[reading.key] = WeatherSensorSeries(reading)
            }
        }
        sensors = updated
    }

    func importLog(_ url: URL, band: WeatherSensorBand) async {
        guard !busy else { return }
        busy = true
        problem = false
        status = "Reading sensor log…"
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let readings = try await Task.detached(priority: .utility) {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let limit = 4 * 1024 * 1024
                let contents = try file.read(upToCount: limit + 1) ?? Data()
                guard contents.count <= limit else {
                    throw CocoaError(.fileReadTooLarge)
                }
                return contents.split(separator: 10).compactMap {
                    WeatherSensorPackets.decode(Data($0), band: band, source: .imported)
                }
            }.value
            ingest(readings)
            finish(readings.isEmpty ? "No supported weather readings found in this JSON Lines log."
                : "Imported \(readings.count) readings for \(band.label).", error: readings.isEmpty)
        } catch {
            finish("Couldn’t import that log. Choose an rtl_433 JSON Lines file up to 4 MB.", error: true)
        }
    }

    func loadSample(band: WeatherSensorBand) {
        guard !busy else { return }
        sensors = sensors.filter { $0.key.source != .demo || $0.key.band != band }
        let key = WeatherSensorReading.Key(band: band, source: .demo, model: "Example Backyard Station",
                                           sensorID: "DEMO", channel: nil)
        let now = Date.now
        let readings = (0..<45).map { index -> WeatherSensorReading in
            let step = Double(index)
            let time = now.addingTimeInterval((step - 44) * 60)
            let values: [WeatherSensorMetric: Double] = [
                .temperature: 17 + step * 0.07 + sin(step / 8),
                .humidity: 62 - step * 0.25,
                .wind: 1.5 + sin(step / 4),
                .rainfall: 1.2
            ]
            return WeatherSensorReading(key: key, time: time, values: values, battery: 1)
        }
        ingest(readings)
        finish("Showing example readings for \(band.label).")
    }
}
