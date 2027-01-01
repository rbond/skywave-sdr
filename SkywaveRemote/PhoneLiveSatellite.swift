import SwiftUI

struct PhoneLiveSatellite<Catalog: View>: View {
    @ObservedObject var store: SatellitePlannerStore
    @ObservedObject var passAlerts: SatellitePassAlerts
    @Binding var previewID: UUID?
    let macConnected: Bool
    let canDownload: Bool
    let downloading: Bool
    let download: (() -> Void)?
    let editLocation: () -> Void
    let notifications: () -> Void
    @ViewBuilder let catalog: () -> Catalog
    @State private var expanded = false

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            PhoneLive.title("Pass planner").fixedSize(horizontal: true, vertical: false)
                            Spacer()
                            locationButton.fixedSize(horizontal: true, vertical: false)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            PhoneLive.title("Pass planner")
                            locationButton
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .id("pass-header")
                    TimelineView(.periodic(from: .now, by: 60)) { clock in
                        VStack(alignment: .leading, spacing: 0) {
                            savedPasses(at: clock.date) { saved in
                                previewID = saved.id
                                reader.scrollTo("pass-header", anchor: .top)
                            }
                        }
                    }
                    Text("Plan a pass").font(.headline).accessibilityAddTraits(.isHeader)
                        .padding(.top, 18).padding(.bottom, 10)
                    VStack(alignment: .leading, spacing: 0) {
                        NavigationLink {
                            catalog()
                        } label: {
                            Label("Satellite catalog & tools", systemImage: "books.vertical")
                        }
                        Divider()
                        NavigationLink {
                            SatelliteRecommendationsView(store: store, tonight: true)
                        } label: {
                            Label("What Can I Work Tonight?", systemImage: "moon.stars")
                        }
                        Divider()
                        NavigationLink {
                            SatelliteRecommendationsView(store: store)
                        } label: {
                            Label("Ranked Passes", systemImage: "list.number")
                        }
                        Divider()
                        Button("Pass Notifications", systemImage: "bell", action: notifications)
                        Divider()
                        Button(downloading ? "Downloading…" : "Download from Mac", systemImage: "arrow.down.circle") { download?() }
                            .disabled(!macConnected || !canDownload || downloading)
                    }
                    .buttonStyle(PlannerRowButton())
                    .livePanel()
                    if store.busy || downloading { ProgressView().padding(.top, 10) }
                    Text(store.message).font(.footnote).foregroundStyle(PhoneLive.secondary).padding(.top, 10)
                    if !macConnected {
                        Text("Saved passes work offline. Connect to your Mac for catalog downloads.")
                            .font(.footnote).foregroundStyle(PhoneLive.secondary).padding(.top, 6)
                    } else if !canDownload {
                        Text("Update Skywave on the Mac to download satellite plans.")
                            .font(.footnote).foregroundStyle(PhoneLive.secondary).padding(.top, 6)
                    }
                }
                .padding(.horizontal, 14).padding(.bottom)
            }
        }
        .background(PhoneLive.canvas)
    }

    private var locationButton: some View {
        Button(action: editLocation) {
            HStack(spacing: 5) {
                Label(store.library.observer?.name ?? "Set location", systemImage: "mappin")
                Image(systemName: "chevron.down").font(.caption)
            }
            .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
        }
        .buttonStyle(.plain).foregroundStyle(PhoneLive.accent)
        .accessibilityHint("Choose the observing site for new predictions")
    }

    @ViewBuilder
    private func savedPasses(at now: Date, select: @escaping (SatelliteSavedPass) -> Void) -> some View {
        let ordered = store.library.saved.sorted { $0.pass.start < $1.pass.start }
        let upcoming = ordered.filter { $0.pass.end > now }
        let recent = upcoming + ordered.filter { $0.pass.end <= now }.reversed()
        let selected = ordered.first { $0.id == previewID } ?? upcoming.first
        let shortList: [SatelliteSavedPass] = {
            if let selected, !recent.prefix(3).contains(where: { $0.id == selected.id }) {
                return Array(recent.prefix(2)) + [selected]
            }
            return Array(recent.prefix(3))
        }()
        let zone = selected.map { store.observerForDisplay($0.observer).zone($0.pass.start) }
        if let selected {
            LivePassCard(saved: selected, site: store.observerForDisplay(selected.observer), now: now,
                         alerts: passAlerts, store: store)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label("No upcoming passes saved", systemImage: "bookmark").font(.headline)
                Text("Choose a satellite, open a prediction and tap Save for Offline Use. You can also download passes from your Mac.")
                    .font(.subheadline).foregroundStyle(PhoneLive.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).livePanel(padding: 16)
        }
        if !ordered.isEmpty {
            HStack {
                Text("Saved passes").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(zone.map { "Site time · " + $0 } ?? "Site time").font(.footnote).foregroundStyle(PhoneLive.secondary)
            }
            .padding(.top, 16).padding(.bottom, 10)
            LazyVStack(spacing: 0) {
                ForEach(expanded ? recent : shortList) { saved in
                    let active = saved.id == selected?.id
                    Button { select(saved) } label: {
                        LiveSavedPassRow(saved: saved, site: store.observerForDisplay(saved.observer),
                                         now: now, active: active, zone: zone)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityHint("Preview this pass above")
                    .contextMenu {
                        Button("Delete Saved Pass", role: .destructive) { store.removeSaved(saved.id) }
                    }
                }
            }
            .livePanel()
            if recent.count > 3 {
                Button(expanded ? "Show fewer passes" : "Show all \(recent.count) saved passes") { expanded.toggle() }
                    .font(.subheadline).frame(minHeight: 44)
            }
        }
    }
}

private struct PlannerRowButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 14).foregroundStyle(PhoneLive.accent)
            .contentShape(Rectangle()).opacity(!enabled ? 0.5 : configuration.isPressed ? 0.65 : 1)
    }
}

private extension SatellitePass {
    func bearing(_ point: SatelliteTrackPoint?) -> String {
        guard let point else { return "–" }
        let compass = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        return compass[Int((point.azimuth / 22.5).rounded()) % compass.count]
    }
    var course: String { "\(bearing(track.first)) → \(bearing(track.last))" }
    var lengthLabel: String {
        duration < 60 ? "\(Int(duration.rounded())) s" : "\(Int((duration / 60).rounded())) min"
    }
    var startTitle: String { startsBeforeWindow ? "Start" : "Rise" }
    var endTitle: String { endsAfterWindow ? "End" : "Set" }
}

private extension SatelliteObserver {
    func sameDay(_ date: Date, as other: Date) -> Bool {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        return calendar.isDate(date, inSameDayAs: other)
    }

    func day(_ date: Date, relativeTo now: Date) -> String {
        sameDay(date, as: now) ? "Today" : format(date, time: .omitted)
    }

    func clock(_ date: Date) -> String {
        date.formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                                timeZone: timeZone, calendar: .current))
    }

    func zone(_ date: Date) -> String {
        timeZone.abbreviation(for: date) ?? timeZoneLabel
    }
}

private struct LiveSavedPassRow: View {
    let saved: SatelliteSavedPass
    let site: SatelliteObserver
    let now: Date
    let active: Bool
    let zone: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let pass = saved.pass
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 11))
        layout {
            Image("SatelliteIcon").resizable().scaledToFit().frame(width: 19, height: 19)
                .foregroundStyle(PhoneLive.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(saved.satellite.name).font(.subheadline.weight(.semibold))
                Text("\(pass.course) · \(pass.lengthLabel)").font(.caption)
                    .foregroundStyle(PhoneLive.secondary)
                if pass.end <= now || !site.sameDay(pass.start, as: now) {
                    Text((pass.end <= now ? "Past · " : "") + site.day(pass.start, relativeTo: now))
                        .font(.caption).foregroundStyle(PhoneLive.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
                let suffix = zone == site.zone(pass.start) ? "" : " " + site.zone(pass.start)
                Text(site.clock(pass.start) + suffix).font(.footnote.monospaced().weight(.semibold))
                Text("\(Int(pass.maximumElevation.rounded()))° peak").font(.caption)
            }
            .foregroundStyle(active ? PhoneLive.accent : PhoneLive.secondary)
            if !typeSize.isAccessibilitySize {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(active ? PhoneLive.accent : PhoneLive.secondary)
            }
        }
        .foregroundStyle(active ? PhoneLive.accent : PhoneLive.text)
        .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 52)
        .background(active ? PhoneLive.selection : PhoneLive.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(PhoneLive.border).frame(height: 1) }
        .overlay(alignment: .leading) { if active { Rectangle().fill(PhoneLive.accent).frame(width: 3) } }
        .contentShape(Rectangle())
    }
}

private struct LivePassCard: View {
    let saved: SatelliteSavedPass
    let site: SatelliteObserver
    let now: Date
    @ObservedObject var alerts: SatellitePassAlerts
    @ObservedObject var store: SatellitePlannerStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var reminderProblem: String?
    private var pass: SatellitePass { saved.pass }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image("SatelliteIcon").resizable().scaledToFit().padding(8).frame(width: 38, height: 38)
                    .foregroundStyle(PhoneLive.accent).background(PhoneLive.selection, in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(saved.satellite.name).font(.headline)
                    Text("\(site.day(pass.start, relativeTo: now)) · \(pass.lengthLabel) · \(pass.course)")
                        .font(.footnote).foregroundStyle(PhoneLive.secondary)
                    if store.library.observer?.sameSite(as: site) != true {
                        Text("Saved for \(site.name)").font(.caption).foregroundStyle(PhoneLive.amber)
                    }
                }
                Spacer(minLength: 0)
                reminder
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            LivePassPlot(pass: pass).frame(height: 205)
            Divider()
            times.padding(.horizontal, 14).padding(.vertical, 12)
            Divider()
            NavigationLink {
                SatellitePassView(satellite: saved.satellite, observer: saved.observer, pass: pass,
                                  minimumElevation: saved.minimumElevation, store: store)
            } label: {
                let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    if let link = saved.satellite.downlinks.first {
                        Label(downlink(link), systemImage: "antenna.radiowaves.left.and.right")
                            .font(.footnote.monospaced()).foregroundStyle(PhoneLive.text)
                    }
                    if typeSize < .xxLarge { Spacer(minLength: 0) }
                    HStack { Text("Pass details"); Image(systemName: "chevron.right").font(.caption) }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(PhoneLive.accent)
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .livePanel()
        .alert("Pass reminder", isPresented: Binding(get: { reminderProblem != nil }, set: { if !$0 { reminderProblem = nil } })) {
            Button("OK") { reminderProblem = nil }
        } message: { Text(reminderProblem ?? "") }
    }

    private func downlink(_ link: SatelliteDownlink) -> String {
        func mhz(_ hz: Double) -> String {
            String(format: hz.truncatingRemainder(dividingBy: 1_000) == 0 ? "%.3f" : "%.6f", hz / 1_000_000)
        }
        let range = link.isPassband ? link.upperHz.map { "–" + mhz($0) } ?? "" : ""
        return "\(mhz(link.frequencyHz))\(range) MHz · \(link.mode)"
    }

    private var reminder: some View {
        let selected = alerts.reminderSelected(for: saved.id)
        let scheduled = alerts.scheduledIDs.contains(saved.id)
        let passed = pass.start.addingTimeInterval(-3600) <= now
        return Button {
            guard pass.start.addingTimeInterval(-3600) > Date() else {
                reminderProblem = "This pass begins less than an hour from now or has already started."
                return
            }
            Task {
                await alerts.setPassEnabled(saved.id, !selected)
                if !selected && !alerts.scheduledIDs.contains(saved.id) { reminderProblem = alerts.status }
            }
        } label: {
            Image(systemName: passed ? "bell.slash" : scheduled ? "bell.badge.fill" : selected ? "bell.fill" : "bell")
                .foregroundStyle(passed ? PhoneLive.secondary : PhoneLive.accent)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(alerts.changing)
        .accessibilityLabel(passed ? "Reminder time passed" : selected ? "Turn off one-hour reminder" : "Remind me one hour before")
        .accessibilityValue(scheduled ? "Scheduled" : selected ? "Selected" : "Off")
    }

    private var times: some View {
        let vertical = typeSize >= .xxLarge
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))
        return layout {
            time("\(pass.startTitle) · \(pass.bearing(pass.track.first))", pass.start)
            Divider()
            time("Peak · \(Int(pass.maximumElevation.rounded()))°", pass.peak, color: PhoneLive.amber)
            Divider()
            time("\(pass.endTitle) · \(pass.bearing(pass.track.last))", pass.end)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func time(_ label: String, _ date: Date, color: Color = PhoneLive.text) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(PhoneLive.secondary)
            Text(site.clock(date)).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(color)
            if !site.sameDay(date, as: pass.start) {
                Text(site.format(date, time: .omitted)).font(.caption).foregroundStyle(PhoneLive.secondary)
            }
            if site.zone(date) != site.zone(pass.start) {
                Text(site.zone(date)).font(.caption).foregroundStyle(PhoneLive.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// North-up, true azimuth. Saved samples already include both cutoff crossings.
/// Use their projected positions so the track remains available offline.
private struct LivePassPlot: View {
    let pass: SatellitePass

    var body: some View {
        Canvas { context, size in
            guard let start = pass.track.first, let end = pass.track.last,
                  let peak = pass.track.max(by: { $0.elevation < $1.elevation }) else { return }
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = max(0, min(center.x, center.y) - 19)
            func polar(_ degrees: Double, radius r: Double) -> CGPoint {
                let angle = degrees * .pi / 180
                return CGPoint(x: center.x + r * sin(angle), y: center.y - r * cos(angle))
            }
            func position(_ point: SatelliteTrackPoint) -> CGPoint {
                polar(point.azimuth, radius: radius * (90 - max(0, point.elevation)) / 90)
            }
            func disc(_ center: CGPoint, _ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
            let grid = PhoneLive.accent.opacity(0.27)
            context.fill(disc(center, radius), with: .color(PhoneLive.accent.opacity(0.07)))
            for i in 1...3 {
                context.stroke(disc(center, radius * Double(i) / 3), with: .color(grid), lineWidth: 0.8)
            }
            var ticks = Path()
            for i in stride(from: 0, to: 360, by: 5) {
                ticks.move(to: polar(Double(i), radius: i.isMultiple(of: 30) ? 0 : radius - 3))
                ticks.addLine(to: polar(Double(i), radius: radius))
            }
            context.stroke(ticks, with: .color(grid), lineWidth: 0.6)
            for (idx, label) in ["N", "E", "S", "W"].enumerated() {
                context.draw(Text(label).font(.system(size: 10, weight: .semibold)).foregroundColor(PhoneLive.secondary),
                             at: polar(Double(idx * 90), radius: radius + 10))
            }
            for degree in [30, 60] {
                let ring = radius * (90 - Double(degree)) / 90
                context.draw(Text("\(degree)°").font(.system(size: 10)).foregroundColor(PhoneLive.secondary),
                             at: CGPoint(x: center.x + 12, y: center.y + ring - 5))
            }
            var track = Path()
            track.move(to: position(start))
            for point in pass.track.dropFirst() { track.addLine(to: position(point)) }
            context.stroke(track, with: .color(PhoneLive.accent), lineWidth: 2.3)
            // Follow the projected track instead of interpolating across true north.
            if let tail = track.trimmedPath(from: 0, to: 0.68).currentPoint,
               let tip = track.trimmedPath(from: 0, to: 0.74).currentPoint,
               hypot(tip.x - tail.x, tip.y - tail.y) > 5 {
                let angle = atan2(tip.y - tail.y, tip.x - tail.x)
                var arrow = Path()
                arrow.move(to: tip)
                for offset in [-0.49, 0.49] {
                    arrow.addLine(to: CGPoint(x: tip.x - 9 * cos(angle + offset), y: tip.y - 9 * sin(angle + offset)))
                }
                arrow.closeSubpath()
                context.fill(arrow, with: .color(PhoneLive.accent))
            }
            context.fill(disc(position(start), 4), with: .color(PhoneLive.mint))
            context.fill(disc(position(end), 4), with: .color(PhoneLive.nav))
            context.stroke(disc(position(end), 4), with: .color(PhoneLive.accent), lineWidth: 1.8)
            context.fill(disc(position(peak), 13), with: .color(PhoneLive.amber.opacity(0.18)))
            context.stroke(disc(position(peak), 13), with: .color(PhoneLive.amber.opacity(0.5)))
            context.fill(disc(position(peak), 4.5), with: .color(PhoneLive.amber))
            let top = position(peak)
            var symbol = context.resolve(Image("SatelliteIcon"))
            symbol.shading = .color(PhoneLive.amber)
            context.draw(symbol, in: CGRect(x: top.x - 10, y: top.y + (top.y < 40 ? 16 : -36), width: 20, height: 20))
        }
        .background(RadialGradient(colors: [PhoneLive.selection, PhoneLive.canvas],
                                   center: .center, startRadius: 0, endRadius: 195))
        .overlay(alignment: .bottomLeading) {
            Text("● \(pass.startTitle)").font(.caption2).foregroundStyle(PhoneLive.mint).padding(12)
        }
        .overlay(alignment: .topTrailing) {
            Text("\(pass.endTitle) ○").font(.caption2).foregroundStyle(PhoneLive.accent).padding(12)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Predicted sky plot, north up. \(pass.startTitle) \(pass.bearing(pass.track.first)), peak \(Int(pass.maximumElevation.rounded())) degrees, \(pass.endTitle) \(pass.bearing(pass.track.last)).")
    }
}
