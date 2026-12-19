import SwiftUI

struct TVSatelliteView: View {
    let library: SatelliteLibrary
    let downloading: Bool
    let status: String
    let download: () -> Void

    @SceneStorage("skywave.tv.satellite.id") private var satelliteID: Int?
    @State private var selectedSite: SatelliteObserver?
    @State private var showCatalog = false
    @State private var showSites = false
    @State private var forecast: TVSatelliteForecast?
    @State private var problem: String?

    private var target: TVSatelliteTarget? {
        guard let record = TVSatelliteTarget.preferred(in: library, id: satelliteID) else { return nil }
        return .init(record: record, site: selectedSite ?? library.observer)
    }

    var body: some View {
        let choice = target
        VStack(spacing: 22) {
            if let choice {
                HStack(spacing: 26) {
                    TVChoiceButton(title: choice.record.name, icon: "moon.stars.fill") {
                        showCatalog = true
                    }.frame(maxWidth: 420)
                    TVChoiceButton(title: choice.site?.name ?? "Choose site", icon: "location.fill") {
                        showSites = true
                    }.frame(maxWidth: 395)
                    Spacer(minLength: 8)
                    syncStatus
                    syncButton
                }
                .buttonStyle(TVButtonStyle())
                .focusSection()

                TimelineView(.periodic(from: .now, by: 1)) { timer in
                    let data = forecast?.target == choice ? forecast : nil
                    TVOrbitDashboard(target: choice, data: data, error: problem, now: timer.date)
                }
            } else {
                Spacer()
                Image(systemName: "moon.stars.fill").font(.system(size: 78)).foregroundStyle(Color.tvSky)
                Text("Track a satellite").font(.system(size: 48, weight: .bold))
                Text("Refresh the satellite catalog in Satellite Pass Planner on your Mac.\nSave an observing location there for local pass times, then sync to this TV.")
                    .font(.system(size: 28)).multilineTextAlignment(.center).foregroundStyle(.secondary)
                syncButton.buttonStyle(TVButtonStyle())
                syncStatus
                Spacer()
            }
        }
        .fullScreenCover(isPresented: $showCatalog) {
            TVSatelliteCatalog(library: library, selected: choice?.record.id) { satellite, site in
                satelliteID = satellite.id
                if let site { selectedSite = site }
                showCatalog = false
            }
        }
        .fullScreenCover(isPresented: $showSites) {
            TVSatelliteSites(sites: TVSatelliteTarget.sites(in: library), selection: choice?.site) { site in
                selectedSite = site
                showSites = false
            }
        }
        .task(id: choice) {
            forecast = nil
            problem = nil
            guard let choice else { return }
            while !Task.isCancelled {
                do {
                    let next = try await choice.forecast(at: Date())
                    try Task.checkCancellation()
                    forecast = next
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    guard !Task.isCancelled else { return }
                    forecast = nil
                    problem = error.localizedDescription
                    return
                }
            }
        }
    }

    private var syncButton: some View {
        Button(action: download) {
            Label(downloading ? "Syncing" : "Sync from Mac", systemImage: "arrow.triangle.2.circlepath")
        }.disabled(downloading)
    }

    private var syncStatus: some View {
        Text(status).font(.system(size: 23)).foregroundStyle(.secondary)
            .lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.trailing)
    }
}

private struct TVSatelliteCatalog: View {
    let library: SatelliteLibrary
    let selected: Int?
    let choose: (SatelliteRecord, SatelliteObserver?) -> Void
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private struct Entry {
        let record: SatelliteRecord
        var site: SatelliteObserver?
        var passTime: Date?
    }

    var body: some View {
        let matches = library.catalog.filter { search.isEmpty || $0.matchesSearch(search) }
        let byID = Dictionary(uniqueKeysWithValues: matches.map { ($0.id, $0) })
        let saved = library.saved.filter { byID[$0.satellite.id] != nil && $0.pass.end > Date() }
            .sorted { $0.pass.start < $1.pass.start }
        let shortcuts = saved.prefix(8).compactMap { pass in
            byID[pass.satellite.id].map { Entry(record: $0, site: pass.observer, passTime: pass.pass.start) }
        }
        let entries = (byID[25544].map { [Entry(record: $0)] } ?? []) + shortcuts
            + matches.filter { $0.id != 25544 }.map { Entry(record: $0) }
        TVPanel(title: "Choose a satellite", close: { dismiss() }) {
            TextField("Satellite name, alias or NORAD number", text: $search).autocorrectionDisabled()
            if entries.isEmpty {
                Text("No matches. Try a different name or NORAD number.")
            }
            TVChoiceList(count: entries.count) { range in
                ForEach(range, id: \.self) { index in
                    let entry = entries[index]
                    let record = entry.record
                    if let site = entry.site, let passTime = entry.passTime {
                        TVChoiceRow(title: record.name,
                                    detail: "Saved  ·  \(site.name)  ·  \(site.format(passTime, time: .shortened))  \(site.timeZoneIdentifier ?? "UTC")") {
                            choose(record, site)
                        }
                    } else {
                        TVChoiceRow(title: record.id == 25544 ? "International Space Station  ·  ISS" : record.name,
                                    detail: "\(record.category)   ·   NORAD \(String(record.id))", selected: selected == record.id) {
                            choose(record, nil)
                        }
                    }
                }
            }.id(search)
        }
    }
}

private struct TVSatelliteSites: View {
    let sites: [SatelliteObserver]
    let selection: SatelliteObserver?
    let choose: (SatelliteObserver) -> Void
    @State private var grid = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let candidate = SatelliteObserver.maidenhead(grid)
        TVPanel(title: "Observing location", close: { dismiss() }) {
            Text("Choose a site saved on your Mac or enter a Maidenhead grid. Grid predictions use the center of the square and UTC.")
                .font(.system(size: 27)).foregroundStyle(.secondary)
            HStack(spacing: 32) {
                TextField("4, 6 or 8 characters", text: $grid).autocorrectionDisabled()
                Button("Use grid") { if let candidate { choose(candidate) } }
                    .buttonStyle(TVButtonStyle()).disabled(candidate == nil)
            }
            TVChoiceList(count: sites.count, size: 4, startAt: sites.firstIndex { $0 == selection } ?? 0) { range in
                ForEach(sites[range], id: \.self) { site in
                    TVChoiceRow(title: site.name, detail: [site.gridSquare, site.timeZoneIdentifier ?? "UTC"]
                        .compactMap { $0 }.joined(separator: "   ·   "), selected: site == selection) {
                        choose(site)
                    }
                }
            }
        }
    }
}

private struct TVOrbitDashboard: View {
    let target: TVSatelliteTarget
    let data: TVSatelliteForecast?
    let error: String?
    let now: Date

    var body: some View {
        let engine = try? target.predictor()
        let point = try? engine?.point(at: now)
        let light = try? engine?.visibility(at: now)
        HStack(spacing: 26) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("NORAD \(String(target.record.id))").foregroundStyle(Color.tvSky)
                    if let point {
                        Text(String(format: "%+.2f°  /  %+.2f°", point.latitude, point.longitude))
                            .monospacedDigit().foregroundStyle(.secondary)
                            .accessibilityLabel("Latitude \(point.latitude), longitude \(point.longitude)")
                    }
                    Spacer()
                    if let light {
                        Label(light.illumination.rawValue, systemImage: light.illumination == .sunlit ? "sun.max.fill" : "moon.fill")
                    }
                }.font(.system(size: 25, weight: .medium))
                TVSatelliteMap(track: data?.track ?? [], point: point, site: target.site, now: now)
                    .aspectRatio(2, contentMode: .fit)
                    .overlay {
                        if let error {
                            Text(error).font(.system(size: 27, weight: .semibold)).multilineTextAlignment(.center)
                                .frame(maxWidth: 760).padding(24).background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 18))
                        }
                    }
                HStack(spacing: 18) {
                    if target.site != nil { Label("Site", systemImage: "circle.fill").foregroundStyle(.orange) }
                    Text("┄  Past").foregroundStyle(.secondary)
                    Text("━  Predicted track").foregroundStyle(Color.tvMint)
                    Spacer()
                    if let epoch = target.record.elements.epoch {
                        let old = abs(epoch.timeIntervalSince(now)) > 3 * 86_400
                        Text(old ? "Orbit over 3 days old · Refresh on Mac" : "Orbit epoch  \(epoch.formatted(date: .abbreviated, time: .omitted))")
                            .foregroundStyle(old ? Color.orange : Color.secondary)
                    }
                }.font(.system(size: 23, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            VStack(alignment: .leading, spacing: 22) {
                if let site = target.site, let point {
                    localPanel(site, point)
                } else if point == nil {
                    Label("Position unavailable", systemImage: "exclamationmark.triangle")
                    Text("Refresh Satellite Catalog on the Mac, then sync again.").foregroundStyle(.secondary)
                } else {
                    Label("Local pass times", systemImage: "location.circle")
                    Text("Choose a site above to see the next pass, elevation and direction from your location.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 27))
            .padding(32)
            .frame(width: 540)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 26))
        }
    }

    @ViewBuilder
    private func localPanel(_ site: SatelliteObserver, _ point: SatelliteTrackPoint) -> some View {
        let passes = data?.passes.filter { $0.end > now } ?? []
        if let first = passes.first {
            let active = first.start <= now
            let continuing = active && first.endsAfterWindow
            title(continuing ? "Above 10°" : active ? "Drops below 10° in" : "Rises above 10° in")
            Text(continuing ? "In view" : TVSatelliteForecast.countdown((active ? first.end : first.start).timeIntervalSince(now)))
                .font(.system(size: 66, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(Color.tvMint)
        } else {
            title("Local pass forecast")
            if let data {
                Text("No pass above 10° before \(site.format(data.end, time: .shortened))")
                    .font(.system(size: 32, weight: .medium))
            } else {
                Text(error == nil ? "Calculating…" : "Unavailable")
            }
        }
        Divider()
        title("From your site now")
        HStack(spacing: 22) {
            measurement("Azimuth", String(format: "%.1f°", point.azimuth))
            measurement("Elevation", String(format: "%.1f°", point.elevation))
            measurement("Range", String(format: "%.0f km", point.rangeKm))
        }
        Divider()
        title("Passes   ·   \(site.timeZoneIdentifier?.replacingOccurrences(of: "_", with: " ") ?? "UTC")")
        ForEach(passes.prefix(3)) { pass in
            HStack {
                Text(pass.start <= now ? "In progress" : site.format(pass.start, date: .numeric, time: .shortened))
                Spacer()
                Text(pass.startsBeforeWindow || pass.endsAfterWindow
                     ? "Partial pass" : String(format: "%.0f° peak", pass.maximumElevation))
                    .foregroundStyle(Color.tvSky)
            }.font(.system(size: 25, weight: .medium)).lineLimit(1).minimumScaleFactor(0.75)
        }
        Spacer(minLength: 0)
        Text("SatNOGS  /  SatelliteKit  /  Natural Earth")
            .font(.system(size: 20)).foregroundStyle(.secondary)
    }

    private func measurement(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 22)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 30, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 22, weight: .semibold))
            .tracking(1.4).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.secondary)
    }
}
