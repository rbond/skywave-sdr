import SwiftUI
import Combine

struct NWSLocationWeatherView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }

    @ObservedObject private var locations: SatellitePlannerStore
    @StateObject private var weather: NWSLocationWeatherStore
    @State private var selected = "planning"
    @State private var locationSheet = false
    @State private var now = Date()
    private let clock = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    @MainActor init(locations: SatellitePlannerStore? = nil, weather: NWSLocationWeatherStore? = nil) {
        self.locations = locations ?? .shared; _weather = StateObject(wrappedValue: weather ?? .init())
    }
    private var observer: SatelliteObserver? {
        if selected == "planning" { return locations.library.observer }
        return locations.library.savedLocations.first { $0.id.uuidString == selected }?.observer
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if studio {
                    StudioToolHeading(title: "NWS Location Weather", symbol: "cloud.sun.bolt",
                                      subtitle: observer?.name ?? "U.S. forecasts and official alerts")
                } else {
                    Label("NWS Location Weather", systemImage: "cloud.sun.bolt").font(.title2.bold())
                }
                Spacer()
                Button("Saved Locations", systemImage: "location") { locationSheet = true }
                Button("Refresh", systemImage: "arrow.clockwise") { if let observer { Task { await weather.load(observer: observer) } } }
                    .disabled(observer == nil || weather.loading)
            }
            .padding(studio ? 0 : 16)
            .studioToolPanel(studio)
            .padding(studio ? 12 : 0)
            List {
                Section(header: sectionTitle("Location", "mappin.and.ellipse")) {
                    Picker("Weather site", selection: $selected) {
                        Text(locations.library.observer.map { "Planning site: " + $0.name } ?? "No planning site selected").tag("planning")
                        ForEach(locations.library.savedLocations) { Text($0.observer.name).tag($0.id.uuidString) }
                    }
                    if let observer {
                        Text("\(observer.latitude.formatted(.number.precision(.fractionLength(4)))), \(observer.longitude.formatted(.number.precision(.fractionLength(4)))) · Site time zone: \(weather.briefing?.observer.timeZoneLabel ?? observer.timeZoneLabel)")
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text("Choose or create a saved location to load U.S. forecasts and alerts.").foregroundStyle(.secondary) }
                    Text("National Weather Service · U.S. coverage · Selecting a weather site leaves satellite planning unchanged.")
                        .font(.caption).foregroundStyle(.secondary)
                    if weather.loading { ProgressView("Refreshing NWS briefing…") }
                }
                if let briefing = weather.briefing {
                    briefingContent(briefing)
                }
                Section(header: sectionTitle("Official sources", "link")) {
                    if let briefing = weather.briefing { Link("NWS forecast for this location", destination: briefing.forecastURL) }
                    Link("National Weather Service", destination: URL(string: "https://www.weather.gov/")!)
                    Link("NWS Radar", destination: URL(string: "https://radar.weather.gov/")!)
                    Text("Refresh requires internet access. This window does not send weather notifications or monitor alerts while closed; NOAA Weather Radio and existing official alert services remain separate.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .studioDetailList(studio)
        }
        .frame(minWidth: 720, minHeight: 580)
        .sheet(isPresented: $locationSheet) { SatelliteLocationsView(store: locations) }
        .task(id: observer) {
            if let observer { await weather.load(observer: observer) }
            else { weather.clear() }
        }
        .onReceive(clock) { now = $0 }
        .studioToolWindow()
    }
    private func sectionTitle(_ title: String, _ icon: String) -> some View {
        Group {
            if studio {
                Label(title, systemImage: icon).font(.headline).foregroundStyle(StudioDeskColors.highlight)
            } else { Text(title) }
        }
    }

    @ViewBuilder private func briefingContent(_ briefing: NWSWeatherBriefing) -> some View {
        Section(header: sectionTitle("Briefing update", "clock")) {
            Text("Fetched \(briefing.observer.format(briefing.fetchedAt)) · \(briefing.observer.timeZoneLabel)")
            if now.timeIntervalSince(briefing.fetchedAt) > 900 { Text("This briefing is more than 15 minutes old. Refresh for current conditions and alert status.").foregroundStyle(.orange) }
            ForEach(Array(briefing.problems.enumerated()), id: \.offset) { _, problem in Text(problem).foregroundStyle(.orange) }
        }
        Section(header: sectionTitle("Nearby station observation", "thermometer.medium")) {
            if let observation = briefing.observation {
                Text("\(observation.name) (\(observation.station))").font(.headline)
                Text("Observed \(briefing.observer.format(observation.date))")
                Text(observation.condition)
                if let temperature = observation.temperatureC {
                    Text(Measurement(value: temperature, unit: UnitTemperature.celsius).formatted(.measurement(width: .abbreviated, usage: .weather,
                        numberFormatStyle: .number.precision(.fractionLength(0))))).font(.title2)
                }
                if let wind = observation.windMPS {
                    Text("Wind \(PlanningWeatherHour.speed(wind))\(observation.gustMPS.map { " · Gusts " + PlanningWeatherHour.speed($0) } ?? "")")
                }
                if now.timeIntervalSince(observation.date) > 3600 { Text("Older station observation; check its timestamp.").foregroundStyle(.orange) }
            } else { Text("No recent station observation available.").foregroundStyle(.secondary) }
        }
        Section(header: sectionTitle("Official NWS alerts", "bell")) {
            if let alerts = briefing.alerts {
                let active = alerts.filter { $0.expires > now }
                if active.isEmpty {
                    Text(now.timeIntervalSince(briefing.fetchedAt) > 900 ? "Cached alert status is old. Refresh to check current alerts." : "No active NWS alerts returned for this location at the last successful check.").foregroundStyle(.secondary)
                }
                ForEach(active) { alert in
                    DisclosureGroup {
                        Text("National Weather Service · \(alert.office)").font(.headline)
                        Text(alert.area)
                        if let date = alert.effective { Text("Effective \(briefing.observer.format(date))") }
                        Text("Expires \(briefing.observer.format(alert.expires))")
                        Text(alert.description).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .studioToolPanel(studio)
                        if !alert.instruction.isEmpty { Text(alert.instruction).textSelection(.enabled) }
                        Link("Official alert record", destination: alert.url)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            if studio { Label(alert.headline, systemImage: "bell.badge").font(.headline) }
                            else { Text(alert.headline).font(.headline) }
                            Text("\(alert.severity) · National Weather Service · \(alert.office)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } else { Text("Alert status unavailable. Refresh before treating this briefing as current.").foregroundStyle(.orange) }
        }
        Section(header: sectionTitle("Next 24 hours · hourly forecast", "cloud.sun")) {
            ForEach(Array(briefing.hours.filter { $0.end > now }.prefix(24))) { hour in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(briefing.observer.format(hour.start, time: .shortened)).font(.headline)
                        Text(hour.forecast)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(hour.temperatureLabel).font(studio ? .headline.monospacedDigit() : .body)
                        Text("\(hour.direction) \(hour.wind)")
                        Text(hour.rainChance.map { "Rain \(Int($0.rounded()))%" } ?? "Rain chance unavailable")
                    }
                }
                .studioToolPanel(studio)
            }
            if briefing.hours.isEmpty { Text("Hourly forecast unavailable.").foregroundStyle(.secondary) }
        }
    }
}
