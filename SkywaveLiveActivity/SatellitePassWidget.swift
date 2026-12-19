import SwiftUI
import WidgetKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct SatellitePassWidgetEntry: TimelineEntry {
    let date: Date
    let passes: [SatelliteWidgetPass]
    var message: String? = nil
    var weatherAttribution: PlanningWeatherAttribution? = nil
}

struct SatellitePassWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> SatellitePassWidgetEntry { Self.example }
    func getSnapshot(in context: Context, completion: @escaping (SatellitePassWidgetEntry) -> Void) {
        if context.isPreview { completion(Self.example); return }
        completion(load(family: context.family).first!)
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SatellitePassWidgetEntry>) -> Void) {
        let family = context.family
        Task { completion(await timeline(family: family)) }
    }
    private func timeline(family: WidgetFamily) async -> Timeline<SatellitePassWidgetEntry> {
        guard family == .systemLarge else { return Timeline(entries: load(family: family), policy: .never) }
        let now = Date()
        guard var snapshot = try? SatelliteWidgetFile.read(directory: SatelliteWidgetFile.sharedDirectory()),
              let first = snapshot.upcoming(at: now).first, let site = first.map?.observer else {
            return Timeline(entries: load(family: family), policy: .never)
        }
        guard first.start < now.addingTimeInterval(10 * 86400) else {
            // Revisit a distant saved pass when hourly forecasts can cover it,
            // even if the main app has not been opened in the meantime.
            return Timeline(entries: entries(snapshot, now: now, family: family),
                            policy: .after(first.start.addingTimeInterval(-9 * 86400)))
        }
        var reload = now.addingTimeInterval(900)
        if first.weather?.isFresh(at: now) != true || snapshot.weatherAttribution == nil {
            do {
                let forecast = try await ApplePlanningWeatherClient().forecast(latitude: site.latitude, longitude: site.longitude, now: now)
                for index in snapshot.passes.indices {
                    guard let map = snapshot.passes[index].map,
                          PlanningWeatherForecast.key(latitude: map.observer.latitude, longitude: map.observer.longitude) == PlanningWeatherForecast.key(latitude: site.latitude, longitude: site.longitude) else { continue }
                    snapshot.passes[index].weather = forecast.summary(at: max(snapshot.passes[index].start, now), now: now)
                }
                snapshot.weatherAttribution = forecast.attribution
                reload = max(now.addingTimeInterval(300), forecast.expiresAt)
            } catch {
                // Failed weather never prevents the offline map/pass timeline.
                reload = now.addingTimeInterval(3600)
            }
        }
        return Timeline(entries: entries(snapshot, now: now, family: family), policy: .after(reload))
    }
    private func load(family: WidgetFamily) -> [SatellitePassWidgetEntry] {
        let now = Date()
        do {
            guard let snapshot = try SatelliteWidgetFile.read(directory: SatelliteWidgetFile.sharedDirectory()) else {
                return [.init(date: now, passes: [], message: "Open Skywave once to load your saved passes.")]
            }
            return entries(snapshot, now: now, family: family)
        } catch { return [.init(date: now, passes: [], message: "Open Skywave to refresh saved passes.")] }
    }
    private func entries(_ snapshot: SatelliteWidgetSnapshot, now: Date, family: WidgetFamily) -> [SatellitePassWidgetEntry] {
            snapshot.transitionDates(from: now).map { date in
                // Carry geometry only for the one map the large size displays.
                // Small/medium timelines stay compact and metadata-only.
                let passes = snapshot.upcoming(at: date).prefix(family == .systemMedium ? 2 : 1).map { pass in
                    var row = pass
                    if family != .systemLarge { row.map = nil }
                    if row.weather?.isFresh(at: date) != true { row.weather = nil }
                    return row
                }
                return .init(date: date, passes: passes, weatherAttribution: family == .systemLarge ? snapshot.weatherAttribution : nil)
            }
    }
    static var example: SatellitePassWidgetEntry {
        let now = Date()
        return .init(date: now, passes: [
            .init(id: UUID(), satellite: "ISS", site: "Field site", timeZoneIdentifier: "America/Chicago",
                  start: now.addingTimeInterval(1800), end: now.addingTimeInterval(2400), maximumElevation: 64,
                  map: .init(observer: .init(latitude: 30.5, longitude: -90.9), track: [
                    .init(latitude: 10, longitude: -105), .init(latitude: 22, longitude: -98),
                    .init(latitude: 34, longitude: -89), .init(latitude: 45, longitude: -76)])),
            .init(id: UUID(), satellite: "SO-50", site: "Field site", timeZoneIdentifier: "America/Chicago",
                  start: now.addingTimeInterval(5400), end: now.addingTimeInterval(6000), maximumElevation: 38)
        ])
    }
}

struct SatelliteSavedPassesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SatelliteWidgetFile.kind, provider: SatellitePassWidgetProvider()) { entry in
            SatellitePassWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    PhoneGlanceStyle.studio ? PhoneGlanceStyle.canvas : Color(red: 0.025, green: 0.06, blue: 0.09)
                }
        }
        .configurationDisplayName("Saved Satellite Passes")
        .description("Your next saved satellite passes, with site-local times. Tap a pass to open it offline.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct SatellitePassWidgetView: View {
    let entry: SatellitePassWidgetEntry
    @Environment(\.widgetFamily) private var family
    var body: some View { SatellitePassWidgetContent(entry: entry, family: family) }
}

struct SatellitePassWidgetContent: View {
    private var accent: Color {
        #if os(iOS)
        PhoneGlanceStyle.studio ? PhoneGlanceStyle.accent : .cyan
        #else
        .cyan
        #endif
    }
    let entry: SatellitePassWidgetEntry
    let family: WidgetFamily
    private var limit: Int { family == .systemMedium ? 2 : 1 }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Saved Passes", systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption.weight(.semibold)).foregroundStyle(accent)
            if entry.passes.isEmpty {
                Spacer(minLength: 0)
                Text(entry.message ?? "No upcoming saved passes").font(.subheadline.weight(.semibold))
                Text("Open Skywave to save a pass.").font(.caption2).foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
            } else if family == .systemSmall, let pass = entry.passes.first {
                small(pass)
            } else if family == .systemLarge, let pass = entry.passes.first {
                large(pass)
            } else {
                ForEach(Array(entry.passes.prefix(limit))) { pass in
                    Link(destination: pass.url) { row(pass) }.buttonStyle(.plain)
                    if pass.id != entry.passes.prefix(limit).last?.id { Divider() }
                }
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(family == .systemMedium ? SatelliteWidgetLink.listURL : entry.passes.first?.url ?? SatelliteWidgetLink.listURL)
    }

    private func large(_ pass: SatelliteWidgetPass) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(pass.satellite).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                Text(pass.start <= entry.date ? "IN PROGRESS" : "NEXT PASS")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(accent)
            }
            Text("\(pass.timestamp(pass.start)) · \(pass.zoneLabel(at: pass.start))")
                .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            Text("\(pass.site) · \(Int(pass.maximumElevation))° max")
                .font(.caption2).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            if let weather = pass.weather, weather.isFresh(at: entry.date), let attribution = entry.weatherAttribution {
                HStack(spacing: 4) {
                    Text(weather.hour.compactLabel).font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    Link(destination: attribution.legalURL) {
                        #if os(iOS)
                        if let image = UIImage(data: attribution.mark) { Image(uiImage: image).resizable().scaledToFit().frame(width: 51, height: 12) }
                        #else
                        if let image = NSImage(data: attribution.mark) { Image(nsImage: image).resizable().scaledToFit().frame(width: 51, height: 12) }
                        #endif
                    }.accessibilityLabel("Apple Weather data sources")
                }
            }
            if let map = pass.map {
                SatelliteWidgetGroundTrack(map: map).frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "map").font(.largeTitle).foregroundStyle(accent)
                    Text("Open Skywave once to load this pass’s map.").font(.caption).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("Pass track · Tap for live tracking").font(.caption2).foregroundStyle(.white.opacity(0.7))
        }.frame(maxHeight: .infinity, alignment: .top)
    }

    private func small(_ pass: SatelliteWidgetPass) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(pass.satellite).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            Text(pass.start <= entry.date ? "IN PROGRESS" : "NEXT PASS")
                .font(.system(size: 9, weight: .bold)).foregroundStyle(accent)
            Text(pass.site).font(.caption2).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            Text(pass.timestamp(pass.start)).font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
            Text("\(pass.zoneLabel(at: pass.start)) · \(Int(pass.maximumElevation))° max")
                .font(.caption2).foregroundStyle(.white.opacity(0.7)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
    private func row(_ pass: SatelliteWidgetPass) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(pass.satellite).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(pass.site) · \(Int(pass.maximumElevation))° max").font(.caption2).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                if pass.start <= entry.date { Text("IN PROGRESS").font(.system(size: 9, weight: .bold)).foregroundStyle(accent) }
                Text(pass.timestamp(pass.start)).font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
                Text(pass.zoneLabel(at: pass.start)).font(.caption2).foregroundStyle(.white.opacity(0.7))
            }
        }.accessibilityElement(children: .combine)
    }
}
