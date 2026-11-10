import Charts
import SwiftUI

@MainActor
private final class SpaceWeatherStore: ObservableObject {
    @Published private(set) var weather = NOAASpaceWeather()
    @Published private(set) var failed: Set<NOAASpaceWeather.Feed> = []
    @Published private(set) var lastChecked: Date?
    @Published private(set) var refreshing = false

    func refresh() async {
        refreshing = true
        defer { refreshing = false }
        let responses = await withTaskGroup(of: (NOAASpaceWeather.Feed, Data?).self) { group in
            for feed in NOAASpaceWeather.Feed.allCases {
                group.addTask {
                    let request = URLRequest(url: feed.url, timeoutInterval: 15)
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200 else { return (feed, nil) }
                    return (feed, data)
                }
            }
            var results: [(NOAASpaceWeather.Feed, Data?)] = []
            for await response in group { results.append(response) }
            return results
        }
        guard !Task.isCancelled else { return }
        var updated = weather
        var missing: Set<NOAASpaceWeather.Feed> = []
        for (feed, data) in responses {
            guard let data else { missing.insert(feed); continue }
            do { try updated.update(feed, with: data) }
            catch { missing.insert(feed) }
        }
        weather = updated
        failed = missing
        lastChecked = .now
    }
}

struct SpaceWeatherView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var alerts: SpaceWeatherAlerts
    @StateObject private var store = SpaceWeatherStore()
    @State private var refreshRequest = 0

    private var weather: NOAASpaceWeather { store.weather }
    private static let utc = TimeZone(secondsFromGMT: 0)!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                alertControls
                if let issue = failureNote {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.orange)
                }
                scales
                metrics
                HStack(alignment: .top, spacing: 12) {
                    forecast
                    xrays
                }
                bulletins
            }
            .padding(22)
        }
        .frame(minWidth: 850, minHeight: 570)
        .task(id: refreshRequest) {
            var manual = refreshRequest > 0
            while !Task.isCancelled {
                let forceAlerts = manual
                async let refreshAlerts: Void = alerts.refresh(force: forceAlerts)
                await store.refresh()
                await refreshAlerts
                manual = false
                do { try await Task.sleep(for: .seconds(SpaceWeatherAlerts.interval)) }
                catch { return }
            }
        }
    }

    private var alertControls: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle("Notify me about NOAA geomagnetic storms (G1+)", isOn: Binding(
                        get: { alerts.enabled },
                        set: { value in Task { await alerts.setEnabled(value) } }
                    ))
                    .disabled(alerts.changing)
                    Spacer()
                    Button("Send Test Notification") { Task { await alerts.sendTest() } }
                        .disabled(!alerts.monitoring)
                }
                Divider()
                indexAlert(.ap)
                indexAlert(.kp)
                Text("Skywave checks NOAA every 5 minutes while any alert is enabled and the app is running. Index alerts are limited to one per reporting period.")
                    .font(.caption).foregroundStyle(.secondary)
                if let status = alerts.status {
                    Text(status).font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(4)
        } label: {
            Label("Space Weather Alerts", systemImage: "bell")
        }
    }

    private func indexAlert(_ index: NOAASpaceWeather.Index) -> some View {
        let threshold = Binding(
            get: { alerts.threshold(for: index) },
            set: { alerts.setThreshold($0, for: index) }
        )
        return HStack {
            Toggle("\(index.name) alert", isOn: Binding(
                get: { alerts.enabledIndices.contains(index) },
                set: { value in Task { await alerts.setIndexEnabled(index, value) } }
            ))
            .disabled(alerts.changing)
            Text(index == .ap ? "Completed UTC day" : "Three-hour period")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            if index == .ap {
                Text("At or above")
                TextField("Ap threshold (1–400)", value: threshold, format: .number.grouping(.never))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 58)
                    .help("Enter a planetary A index threshold from 1 to 400.")
                Stepper("Ap threshold", value: threshold, in: index.thresholdRange).labelsHidden()
            } else {
                Picker("At or above", selection: threshold) {
                    ForEach(index.thresholdRange, id: \.self) { value in
                        Text(index.label(index.value(forThreshold: value))).tag(value)
                    }
                }
                .fixedSize()
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("Space Weather Now", systemImage: "sun.max")
                    .font(.title2.bold())
                Spacer()
                Button("Open WSPR Map") { openWindow(id: "wspr") }
                Button("Refresh", systemImage: "arrow.clockwise") { refreshRequest += 1 }
                    .disabled(store.refreshing)
            }
            HStack(spacing: 8) {
                Link("NOAA Space Weather Prediction Center", destination: URL(string: "https://www.spaceweather.gov/")!)
                if store.refreshing {
                    ProgressView().controlSize(.small)
                    Text("Checking feeds…")
                } else if let checked = store.lastChecked {
                    Text("· Last checked \(utcTime(checked))")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private var failureNote: String? {
        let failed = NOAASpaceWeather.Feed.allCases.filter(store.failed.contains)
        let failedIndices = NOAASpaceWeather.Index.allCases.filter(alerts.failedIndices.contains)
        guard !failed.isEmpty || alerts.failed || !failedIndices.isEmpty else { return nil }
        if failed.count == NOAASpaceWeather.Feed.allCases.count, alerts.failed,
           failedIndices.count == NOAASpaceWeather.Index.allCases.count {
            return "Couldn’t reach NOAA data. Any displayed values are from earlier updates."
        }
        let names = (failed.map(\.rawValue) + failedIndices.map(\.name) + (alerts.failed ? ["NOAA bulletins"] : []))
            .joined(separator: ", ")
        return "Couldn’t refresh \(names). Check the timestamps on any previously loaded values."
    }

    private var scales: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("NOAA Space Weather Scales").font(.headline)
                Spacer()
                if let time = weather.scales?.time {
                    Text("Latest observed · \(utcTime(time))").font(.caption).foregroundStyle(.secondary)
                }
                Link("Scale guide", destination: URL(string: "https://www.spaceweather.gov/noaa-scales-explanation")!)
                    .font(.caption)
            }
            HStack(spacing: 12) {
                scaleCard("Radio blackout", prefix: "R", number: weather.scales?.R.number)
                scaleCard("Solar radiation storm", prefix: "S", number: weather.scales?.S.number)
                scaleCard("Geomagnetic storm", prefix: "G", number: weather.scales?.G.number)
            }
        }
    }

    private func scaleCard(_ title: String, prefix: String, number: Int?) -> some View {
        let description: String
        switch number {
        case 0: description = "Below scale threshold"
        case 1: description = "Minor"
        case 2: description = "Moderate"
        case 3: description = "Strong"
        case 4: description = "Severe"
        case 5: description = "Extreme"
        default: description = "Awaiting data"
        }
        return HStack(spacing: 12) {
            Text(number.map { $0 == 0 ? "—" : prefix + String($0) } ?? "—")
                .font(.title2.monospacedDigit().bold())
                .foregroundStyle((number ?? 0) >= 3 ? Color.orange : Color.cyan)
                .frame(minWidth: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(description).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
    }

    private var metrics: some View {
        let solarDay = weather.solar?.day.formatted(.iso8601.year().month().day().dateSeparator(.dash))
        let ap = alerts.indexReadings[.ap]
        let kp = alerts.indexReadings[.kp]
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                metric("Solar flux (10.7 cm)", number(weather.solar?.flux, digits: 0), unit: "sfu",
                       timestamp: solarDay)
                metric("Sunspot number", weather.solar?.sunspots?.formatted(), unit: "", timestamp: solarDay)
                metric("Planetary A (Ap)", ap.map { NOAASpaceWeather.Index.ap.label($0.value) }, unit: "",
                       timestamp: ap.map { $0.time.formatted(.iso8601.year().month().day().dateSeparator(.dash)) + " UTC" })
                metric("Observed planetary Kp", kp.map { NOAASpaceWeather.Index.kp.label($0.value) }, unit: "/ 9",
                       timestamp: kp.map { utcTime($0.time) })
            }
            GridRow {
                metric("GOES X-ray level", weather.xrays.last.map { NOAASpaceWeather.xrayClass($0.value) }, unit: "",
                       timestamp: weather.xrays.last.map { utcTime($0.time) })
                metric("Solar wind speed", number(weather.wind?.value, digits: 0), unit: "km/s",
                       timestamp: weather.wind.map { utcTime($0.time) })
                metric("Magnetic field Bz", number(weather.field?.value, digits: 1), unit: "nT",
                       timestamp: weather.field.map { utcTime($0.time) })
            }
        }
    }

    private func metric(_ title: String, _ value: String?, unit: String, timestamp: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value ?? "—").font(.title2.monospacedDigit().bold())
                if value != nil, !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(.secondary) }
            }
            Text(timestamp ?? "Awaiting data").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 9))
    }

    private var forecast: some View {
        GroupBox("Kp Forecast · 3 Days") {
            if weather.forecast.isEmpty {
                chartPlaceholder
            } else {
                Chart {
                    ForEach(weather.forecast) { sample in
                        LineMark(x: .value("Time", sample.time), y: .value("Predicted Kp", sample.value))
                            .foregroundStyle(.cyan)
                    }
                    RuleMark(y: .value("Storm threshold", 5))
                        .lineStyle(StrokeStyle(dash: [4, 4]))
                        .foregroundStyle(.orange)
                }
                .chartYScale(domain: 0...9)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel {
                            if let time = value.as(Date.self) {
                                Text(time.formatted(.iso8601.month().day().dateSeparator(.dash)))
                            }
                        }
                    }
                }
                .frame(height: 150)
            }
            Text("Orange line · Kp 5 storm threshold. Dates are UTC.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
    }

    private var xrays: some View {
        GroupBox("GOES X-ray Flux · Last 6 Hours") {
            if weather.xrays.isEmpty {
                chartPlaceholder
            } else {
                Chart(weather.xrays) { sample in
                    LineMark(x: .value("Time", sample.time), y: .value("Flux", sample.value))
                        .foregroundStyle(.orange)
                }
                .chartYScale(type: .log)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel {
                            if let time = value.as(Date.self) {
                                Text(time.formatted(.iso8601.time(includingFractionalSeconds: false)
                                    .timeSeparator(.colon).timeZone(separator: .omitted)).prefix(5))
                            }
                        }
                    }
                }
                .frame(height: 150)
            }
            Text("0.1–0.8 nm · W/m², logarithmic scale · UTC")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
    }

    private var chartPlaceholder: some View {
        Text("Awaiting NOAA data").foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 150)
    }

    private var bulletins: some View {
        GroupBox("Recent NOAA Bulletins") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Bulletins are listed by issue time and may describe events that have ended.")
                    Spacer()
                    if let checked = alerts.lastChecked { Text("Last fetched \(utcTime(checked))") }
                }
                .font(.caption).foregroundStyle(.secondary)
                if alerts.bulletins.isEmpty {
                    Text("No bulletins available.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(alerts.bulletins) { bulletin in
                    DisclosureGroup {
                        Text(bulletin.message)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 5)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bulletin.title).font(.callout.weight(.medium))
                            if let time = bulletin.time {
                                Text(utcTime(time)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func utcTime(_ date: Date) -> String {
        let style = Date.ISO8601FormatStyle(timeZone: Self.utc).year().month().day().time(includingFractionalSeconds: false)
            .dateSeparator(.dash).timeSeparator(.colon).dateTimeSeparator(.space)
        return String(date.formatted(style).prefix(16)) + " UTC"
    }

    private func number(_ value: Double?, digits: Int) -> String? {
        value?.formatted(.number.precision(.fractionLength(digits)))
    }
}
