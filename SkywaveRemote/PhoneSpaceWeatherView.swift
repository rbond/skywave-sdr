import Charts
import SwiftUI

struct PhoneSpaceWeatherView: View {
    @ObservedObject var client: RemoteClient
    @StateObject private var store = PhoneSpaceWeatherStore()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.studioMapDetail) private var studio
    @State private var refreshRequest = 0
    @State private var showingWSPR = false
    private var active: Bool { scenePhase == .active && !showingWSPR }

    var body: some View {
        NavigationStack {
            ScrollView {
                PhoneSpaceWeatherDashboard(store: store,
                    openWSPR: client.connected && client.digitalSupported ? { showingWSPR = true } : nil)
                    .padding(studio ? 12 : 16)
            }
            .background((studio ? PhoneStudio.canvas : Color(uiColor: .systemGroupedBackground)).ignoresSafeArea())
            .navigationTitle("Space Weather")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Refresh", systemImage: "arrow.clockwise") { refreshRequest += 1 }
                        .disabled(store.refreshing || scenePhase != .active)
                        .accessibilityHint("Checks NOAA for updated space weather now.")
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(isPresented: $showingWSPR) {
                RemoteDigitalView(client: client, wsprMapOnly: true)
                    .navigationTitle("WSPR Map").navigationBarTitleDisplayMode(.inline)
            }
            .task(id: active ? refreshRequest : nil) {
                guard active else { return }
                await store.run()
            }
        }
    }
}

struct PhoneSpaceWeatherDashboard: View {
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: PhoneSpaceWeatherStore
    let openWSPR: (() -> Void)?
    private var snapshot: PhoneSpaceWeatherSnapshot { store.snapshot }
    private var weather: NOAASpaceWeather { snapshot.weather }
    private var accent: Color { studio ? PhoneStudio.accent : .blue }
    private var caution: Color { scheme == .dark ? .orange : Color(red: 0.65, green: 0.28, blue: 0) }
    private var allFailed: Bool { store.failed.count == PhoneWeatherFeed.allCases.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if snapshot.lastUpdated == nil {
                if allFailed && !store.refreshing {
                    ContentUnavailableView("NOAA data unavailable", systemImage: "wifi.exclamationmark",
                        description: Text("Check your internet connection and tap Refresh to try again."))
                } else {
                    ProgressView("Checking NOAA feeds…").frame(maxWidth: .infinity, minHeight: 180)
                }
            } else {
                scales
                metrics
                forecast
                xrays
                bulletins
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Link("NOAA Space Weather Prediction Center", destination: URL(string: "https://www.spaceweather.gov/")!)
                .font(.subheadline.weight(.medium)).foregroundStyle(accent)
            if let updated = snapshot.lastUpdated {
                if store.refreshing {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Refreshing…")
                    }
                }
                if store.lastChecked == nil || allFailed {
                    Text("Cached \(utc(updated))")
                } else if let checked = store.lastChecked {
                    Text("Last checked \(utc(checked))")
                }
                if allFailed {
                    Label("Couldn’t reach NOAA. Showing saved readings.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(caution)
                } else if !store.failed.isEmpty {
                    let names = PhoneWeatherFeed.allCases.filter(store.failed.contains).map(\.name)
                    Label("Couldn’t update \(names.joined(separator: ", ")).", systemImage: "exclamationmark.circle")
                        .foregroundStyle(caution)
                }
            }
            if let openWSPR {
                Button("Open WSPR Map", systemImage: "map", action: openWSPR)
                    .buttonStyle(.bordered).font(.subheadline)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private var scales: some View {
        panel {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                heading("NOAA Scales", "gauge.with.dots.needle.50percent")
                if !typeSize.isAccessibilitySize { Spacer() }
                Link("Scale guide", destination: URL(string: "https://www.spaceweather.gov/noaa-scales-explanation")!)
                    .font(.subheadline).foregroundStyle(accent)
            }
            if let time = weather.scales?.time {
                Text("Observed \(utc(time))").font(.caption).foregroundStyle(.secondary)
            }
            feedStatus(.data(.scales))
            scale("Radio blackout", "R", weather.scales?.R.number)
            Divider()
            scale("Solar radiation storm", "S", weather.scales?.S.number)
            Divider()
            scale("Geomagnetic storm", "G", weather.scales?.G.number)
        }
    }

    private func scale(_ title: String, _ code: String, _ level: Int?) -> some View {
        let severity = ["Below scale threshold", "Minor", "Moderate", "Strong", "Severe", "Extreme"]
        let color: Color = (level ?? 0) >= 3 ? caution : accent
        return HStack(spacing: 12) {
            Text(level.map { $0 == 0 ? code : code + String($0) } ?? "—")
                .font(.headline.monospacedDigit()).foregroundStyle(color)
                .frame(minWidth: 44, minHeight: 38)
                .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(level.map { severity[$0] } ?? "Awaiting data").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var metrics: some View {
        let solar = weather.solar
        let ap = snapshot.ap
        let kp = snapshot.kp
        let pair = typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return VStack(spacing: 12) {
            pair {
                metric("Solar flux (10.7 cm)", solar?.flux?.formatted(.number.precision(.fractionLength(0))),
                       "sfu", solar?.day, .data(.solar), daily: true)
                metric("Sunspot number", solar?.sunspots?.formatted(), "", solar?.day, .data(.solar), daily: true)
            }
            pair {
                metric("Planetary A (Ap)", ap.map { NOAASpaceWeather.Index.ap.label($0.value) },
                       "", ap?.time, .index(.ap), daily: true)
                metric("Observed Kp", kp.map { NOAASpaceWeather.Index.kp.label($0.value) },
                       "/ 9", kp?.time, .index(.kp))
            }
            pair {
                metric("Solar wind speed", weather.wind?.value.formatted(.number.precision(.fractionLength(0))),
                       "km/s", weather.wind?.time, .data(.wind))
                metric("Magnetic field Bz", weather.field?.value.formatted(.number.precision(.fractionLength(1))),
                       "nT", weather.field?.time, .data(.field))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func metric(_ title: String, _ value: String?, _ unit: String, _ time: Date?,
                        _ feed: PhoneWeatherFeed, daily: Bool = false) -> some View {
        panel(fillHeight: true) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value ?? "—").font(.title2.monospacedDigit().bold())
                    .foregroundStyle(studio && value != nil ? accent : .primary)
                if value != nil, !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(.secondary) }
            }
            if let time, value != nil {
                Text(utc(time, daily: daily)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("No reading").font(.caption).foregroundStyle(.secondary)
            }
            feedStatus(feed)
        }.accessibilityElement(children: .combine)
    }

    private var forecast: some View {
        panel {
            heading("Kp Forecast · 3 Days", "chart.bar")
            feedStatus(.data(.forecast))
            if !weather.forecast.isEmpty {
                Chart {
                    ForEach(weather.forecast) { sample in
                        LineMark(x: .value("Time", sample.time), y: .value("Predicted Kp", sample.value))
                            .foregroundStyle(accent)
                            .symbol(.circle).symbolSize(16)
                    }
                    RuleMark(y: .value("Storm threshold", 5))
                        .lineStyle(StrokeStyle(dash: [4, 4])).foregroundStyle(.orange)
                }
                .chartYScale(domain: 0...9)
                .chartXAxis { timeAxis(weather.forecast, includeDate: true) }
                .frame(height: 160)
                Text("Dashed line · Kp 5 storm threshold · UTC").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var xrays: some View {
        panel {
            heading("GOES X-ray Flux · 6 Hours", "chart.xyaxis.line")
            feedStatus(.data(.xrays))
            if let latest = weather.xrays.last {
                Text("X-ray level \(NOAASpaceWeather.xrayClass(latest.value)) · \(utc(latest.time))")
                    .font(.subheadline.monospacedDigit())
                Chart(weather.xrays) { sample in
                    LineMark(x: .value("Time", sample.time), y: .value("Flux", sample.value))
                        .foregroundStyle(.orange)
                }
                .chartYScale(type: .log)
                .chartXAxis { timeAxis(weather.xrays, includeDate: false) }
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let flux = value.as(Double.self) { Text(String(format: "%.2g", flux)) }
                        }
                    }
                }
                .frame(height: 160)
                Text("0.1–0.8 nm · W/m², logarithmic scale · UTC").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func timeAxis(_ samples: [NOAASpaceWeather.Reading], includeDate: Bool) -> some AxisContent {
        // Keep both endpoints visible even when NOAA supplies a shorter forecast.
        let intervals = min(samples.count - 1, typeSize.isAccessibilitySize ? 1 : 3)
        let times = (0...intervals).map { samples[$0 * (samples.count - 1) / max(intervals, 1)].time }
        return AxisMarks(values: times) { value in
            AxisGridLine()
            AxisTick()
            AxisValueLabel(anchor: value.index == 0 ? .topLeading : value.index == intervals ? .topTrailing : .top) {
                if let date = value.as(Date.self) {
                    let stamp = date.ISO8601Format()
                    let time = String(stamp.dropFirst(11).prefix(5))
                    Text(includeDate ? "\(stamp.dropFirst(5).prefix(5))\n\(time)" : time)
                }
            }
        }
    }

    private var bulletins: some View {
        panel {
            heading("Recent NOAA Bulletins", "doc.text")
            feedStatus(.bulletins)
            if snapshot.bulletins.isEmpty {
                Text("No bulletins available.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("Listed by issue time. Some events may have ended.").font(.caption).foregroundStyle(.secondary)
                ForEach(snapshot.bulletins) { bulletin in
                    Divider()
                    DisclosureGroup {
                        Text(bulletin.message)
                            .font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(bulletin.title).font(.subheadline.weight(.medium))
                            if let time = bulletin.time { Text(utc(time)).font(.caption).foregroundStyle(.secondary) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                    }
                }
            }
        }
    }

    @ViewBuilder private func feedStatus(_ feed: PhoneWeatherFeed) -> some View {
        if store.failed.contains(feed) {
            if let time = snapshot.lastSuccess[feed] {
                if !allFailed || time != snapshot.lastUpdated {
                    Text("Cached \(utc(time))").font(.caption).foregroundStyle(caution)
                }
            } else {
                Text("Unavailable").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func heading(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.headline)
            .foregroundStyle(studio ? accent : .primary).accessibilityAddTraits(.isHeader)
    }

    private func panel<Content: View>(fillHeight: Bool = false, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .studioDetailPanel(studio, padding: 12)
            .padding(studio ? 0 : 12)
            .background {
                if !studio { RoundedRectangle(cornerRadius: 14).fill(.background) }
            }
    }

    private func utc(_ date: Date, daily: Bool = false) -> String {
        let stamp = date.ISO8601Format()
        if daily { return String(stamp.prefix(10)) + " UTC" }
        return String(stamp.prefix(16)).replacingOccurrences(of: "T", with: " ") + " UTC"
    }
}
