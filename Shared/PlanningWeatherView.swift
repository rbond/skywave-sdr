import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct PlanningWeatherAttributionView: View {
    let attribution: PlanningWeatherAttribution
    var body: some View {
        Link(destination: attribution.legalURL) {
            HStack(spacing: 8) {
                #if os(iOS)
                if let image = UIImage(data: attribution.mark) { Image(uiImage: image).resizable().scaledToFit().frame(width: 76, height: 16) }
                #else
                if let image = NSImage(data: attribution.mark) { Image(nsImage: image).resizable().scaledToFit().frame(width: 76, height: 16) }
                #endif
                Text("Data sources").font(.caption2).foregroundStyle(.white)
            }.padding(.horizontal, 8).padding(.vertical, 4).background(Color(red: 0.025, green: 0.06, blue: 0.09), in: RoundedRectangle(cornerRadius: 6))
        }.accessibilityLabel("Apple Weather attribution and data sources")
    }
}

struct SatellitePassWeatherView: View {
    let observer: SatelliteObserver
    let pass: SatellitePass
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject private var weather: PlanningWeatherStore
    @MainActor init(observer: SatelliteObserver, pass: SatellitePass, weather: PlanningWeatherStore? = nil) {
        self.observer = observer; self.pass = pass; self.weather = weather ?? .shared
    }
    private var key: String { PlanningWeatherForecast.key(latitude: observer.latitude, longitude: observer.longitude) }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 10) {
                Label("Weather at pass time", systemImage: "cloud.sun").font(.title3.bold())
                    .foregroundStyle(studio ? SatelliteColors.accent(studio) : Color.primary)
                Text("Forecast for \(observer.name) · \(observer.timeZoneLabel)").font(.caption).foregroundStyle(.secondary)
                if pass.end <= context.date {
                    Text("This pass has finished. Historical weather is not loaded.").foregroundStyle(.secondary)
                } else if let forecast = weather.value(latitude: observer.latitude, longitude: observer.longitude),
                          let summary = forecast.summary(at: max(pass.start, context.date), now: context.date) {
                    let hour = summary.hour
                    Label(hour.condition, systemImage: hour.symbol).font(.headline)
                    Text(hour.compactLabel).font(.callout)
                    Text("Cloud cover \(Int((hour.cloudCover * 100).rounded()))%\(hour.gustMPS.map { " · Gusts " + PlanningWeatherHour.speed($0) } ?? "")")
                    Text("Hourly forecast: \(observer.format(hour.date, time: .shortened)) · Updated \(observer.format(forecast.fetchedAt, date: .omitted, time: .shortened)) · Valid until \(observer.format(forecast.expiresAt, date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Ground conditions for outing planning. Cloud cover adds context for optical viewing; this does not predict radio reception.")
                        .font(.caption).foregroundStyle(.secondary)
                    PlanningWeatherAttributionView(attribution: forecast.attribution)
                } else {
                    Text(weather.problems[key] ?? "Refresh for this site's forecast. Passes beyond the available hourly forecast need checking closer to the date.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if pass.end > context.date {
                    if weather.value(latitude: observer.latitude, longitude: observer.longitude) != nil,
                       let problem = weather.problems[key] { Text(problem).font(.caption).foregroundStyle(.orange) }
                    Button("Refresh Weather", systemImage: "arrow.clockwise") {
                        Task { await weather.refresh(latitude: observer.latitude, longitude: observer.longitude, force: true) }
                    }.disabled(weather.loading.contains(key))
                    if weather.loading.contains(key) { ProgressView("Loading forecast…") }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(.secondary.opacity(studio ? 0 : 0.06), in: RoundedRectangle(cornerRadius: 12))
                .studioDetailPanel(studio, padding: 0)
        }
        .task(id: observer) {
            if pass.end > Date() { await weather.refresh(latitude: observer.latitude, longitude: observer.longitude) }
        }
    }
}
