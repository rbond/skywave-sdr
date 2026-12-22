import SwiftUI

/// Import the *settings*, leaving an active Desk session, its training
/// preferences and its reports alone. No radio or stream is started here.
enum DiscoveryPlanSource: String, CaseIterable {
    case channels = "Channels"
    case discovery = "Band Discovery"
    case overnight = "Overnight"
    case patrol = "Band Patrol"

    @MainActor func makePlan(session: RadioSession, device: RadioDevice, now: Date = .now,
                             preset: [PatrolBand]? = nil) throws -> ActivityMonitorPlan {
        let fleet = session.discoveryFleet
        let hunt = fleet.hunts[device.physicalIdentity]
        let options = fleet.monitoringOptions(for: device)
        let timer = hunt?.overnight
        let parked = session.deskSession(for: device)?.radio
        let desk = session.listeningReceiver?.physicalIdentity == device.physicalIdentity ? session.radio : nil
        let tuning = (parked ?? desk)?.settings()
        var plan = ActivityMonitorPlan()
        plan.receiverID = device.physicalIdentity
        plan.receiverName = device.discoveryLabel
        if self == .channels || self == .discovery {
            plan.isBandDiscovery = self == .discovery
            return plan
        }
        plan.startedBy = rawValue
        plan.keepAwake = timer?.keepAwake ?? false
        plan.threshold = hunt?.sensitivity.threshold ?? 12
        // The editor displays minutes. Hidden seconds would cause a false
        // conflict with a second plan starting at the displayed end time.
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: .minute, for: now)?.start ?? now
        plan.onceStart = start
        if let timer, !timer.until {
            guard (1...1440).contains(timer.minutes) else { throw RadioError.message("Choose 1–1,440 minutes in Overnight.") }
            plan.onceEnd = start.addingTimeInterval(Double(timer.minutes) * 60)
        } else {
            // A timer left open since yesterday still has a useful local end
            // time. Show its next occurrence in the draft for review.
            let end = timer?.endTime
            if let end, end > now {
                plan.onceEnd = calendar.dateInterval(of: .minute, for: end)?.start ?? end
            } else {
                let clock = end.map { calendar.dateComponents([.hour, .minute], from: $0) }
                plan.onceEnd = calendar.nextDate(after: now, matching: clock ?? .init(hour: 7, minute: 0), matchingPolicy: .nextTime)
            }
        }
        plan.name = rawValue
        var number = 2
        while session.activityMonitors.plans.contains(where: { $0.name.localizedCaseInsensitiveCompare(plan.name) == .orderedSame }) {
            plan.name = rawValue + " " + String(number)
            number += 1
        }

        switch self {
        case .channels, .discovery: break
        case .patrol:
            let bands = preset ?? options.patrolBands ?? PatrolBand.shortwave
            let shortwave = preset != nil || options.usesShortwavePatrol
            // Older custom patrols followed the current Desk mode, which was
            // never saved with the rows. Fallbacks are always paused for review.
            let deskMode = tuning?.mode
            let mode: ReceiverMode = shortwave ? .shortwaveAM :
                (deskMode?.supportsWideCapture == true && deskMode != .hdRadio ? deskMode ?? .amateurFM : .amateurFM)
            plan.isBandDiscovery = true
            plan.shortwaveHunting = shortwave || hunt?.shortwaveEnabled(mode) == true
            for (i, band) in bands.enumerated() {
                guard let range = band.range, band.validTime, (1...1440).contains(band.minutes) else {
                    throw RadioError.message("Check the range and visit time in patrol row \(i + 1).")
                }
                plan.ranges.append(.init(lower: range.lower, upper: range.upper, step: 0, mode: mode, patrol: band))
            }
        case .overnight:
            guard let tuning, tuning.frequency > 0, tuning.mode.supportsWideCapture else {
                plan.isBandDiscovery = true
                return plan
            }
            let dial = tuning.frequency, mode = tuning.mode
            let station = PinnedStation(frequency: dial, mode: mode, name: rawValue)
            if mode == .hdRadio {
                plan.channels = [station]
                return plan
            }
            plan.isBandDiscovery = true
            plan.shortwaveHunting = hunt?.shortwaveEnabled(mode)
            let center = dial + mode.tunerOffset
            let radius = BackgroundBandSlice.usableWidth(for: mode, on: device) / 2
            let low: UInt32, high: UInt32
            if let range = hunt?.range {
                low = range.lower
                high = range.upper
            } else if let viewport = WaterfallViewport(frequency: dial, offset: mode.tunerOffset, rate: mode.radioRate,
                mode: mode, bins: 256, zoom: 1, receiverRange: device.family.frequencyRange) {
                low = max(UInt32(viewport.available.lowerBound.rounded(.up)), max(center, radius) - radius)
                high = min(UInt32(viewport.available.upperBound.rounded(.down)), center + radius)
            } else {
                throw RadioError.message("Choose an Explorer range or tune a supported band in Receiver Desk first.")
            }
            guard low < high else { throw RadioError.message("Choose an Explorer range that this SDR can receive.") }
            // A wider Explorer range gets the same automatic slicing as a
            // new band plan. Preserve the Desk dial whenever it covers it.
            var fixed: PatrolBand?
            if (low...high).contains(dial), center <= low + radius, center + radius >= high {
                fixed = PatrolBand(low: String(format: "%.6f", Double(low) / 1e6),
                                   high: String(format: "%.6f", Double(high) / 1e6),
                                   listen: station.frequencyMHz)
            }
            plan.ranges = [.init(lower: low, upper: high, step: 0, mode: mode, patrol: fixed)]
        }
        return plan
    }
}

extension ActivityMonitorManager {
    /// Only patrol rows were persisted by Signal Discovery. Keep the originals
    /// intact and mark each receiver once, including after a user deletes the copy.
    func migratePatrols(_ devices: [RadioDevice], session: RadioSession, preferences: UserDefaults) {
        for device in devices {
            let key = "MonitoringPatrolMigration.1." + device.discoveryKey
            guard !preferences.bool(forKey: key) else { continue }
            let options = session.discoveryFleet.monitoringOptions(for: device)
            guard let bands = options.patrolBands, !bands.isEmpty else {
                preferences.set(true, forKey: key)
                continue
            }
            if plans.contains(where: { plan in
                plan.receiverID == device.physicalIdentity && plan.startedBy == DiscoveryPlanSource.patrol.rawValue &&
                    plan.ranges.compactMap(\.patrol) == bands
            }) {
                preferences.set(true, forKey: key)
                continue
            }
            do {
                var copy = try DiscoveryPlanSource.patrol.makePlan(session: session, device: device)
                // No calendar dates were stored in the old preset. Keep the
                // local windows and let the user decide when to enable it.
                copy.onceStart = nil
                copy.onceEnd = nil
                copy.keepAwake = false
                try save(copy)
                preferences.set(true, forKey: key)
            } catch {
                // Invalid, overlapping or hardware-specific legacy rows must
                // remain recoverable through New Plan → Band Patrol.
                patrolMigrationIssue = device.discoveryLabel + " · Review saved ranges in New plan → Band Patrol. " + error.localizedDescription
            }
        }
    }
}

struct DiscoveryPlanMenu: View {
    @ObservedObject var session: RadioSession
    @State private var issue: String?

    var body: some View {
        let devices = session.availableReceivers
        Menu("New plan", systemImage: "plus") {
            ForEach(DiscoveryPlanSource.allCases, id: \.self) { source in
                Menu(source.rawValue) {
                    ForEach(devices, id: \.physicalIdentity) { device in
                        Button(device.discoveryLabel) { create(source, device) }
                    }
                }
            }
            Divider()
            Menu("Shortwave presets") {
                ForEach(devices, id: \.physicalIdentity) { device in
                    Menu(device.discoveryLabel) {
                        Button("Five shortwave bands") { create(.patrol, device, bands: PatrolBand.shortwave) }
                        Button("Two-minute test") { create(.patrol, device, bands: PatrolBand.test, test: true) }
                    }
                }
            }
        }
        .fixedSize().disabled(devices.isEmpty)
        .help("Choose a monitoring preset and receiver. Review the draft before enabling it.")
        .alert("Couldn’t prepare this plan", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }

    private func create(_ source: DiscoveryPlanSource, _ device: RadioDevice, bands: [PatrolBand]? = nil, test: Bool = false) {
        do {
            var draft = try source.makePlan(session: session, device: device, preset: bands)
            if test {
                let start = Calendar.current.dateInterval(of: .minute, for: .now)!.end
                draft.onceStart = start
                draft.onceEnd = start.addingTimeInterval(120)
            }
            session.activityMonitors.request = .init(draft: draft)
        } catch { issue = error.localizedDescription }
    }
}

struct MonitorDiscoveryBandButton: View {
    let session: RadioSession
    let hunt: SignalHunt
    @Environment(\.openWindow) private var openWindow
    @State private var issue: String?

    var body: some View {
        Button("Monitor this band", systemImage: "waveform.badge.magnifyingglass") {
            guard let device = hunt.device ?? session.listeningReceiver else { return }
            do {
                var draft = try DiscoveryPlanSource.overnight.makePlan(session: session, device: device)
                guard !draft.ranges.isEmpty || !draft.channels.isEmpty else {
                    throw RadioError.message("Select this SDR in Receiver Desk and tune an audio frequency first.")
                }
                draft.startedBy = nil
                draft.onceStart = nil
                draft.onceEnd = nil
                draft.keepAwake = false
                let label = draft.ranges.first.map { SignalReference.hz(Double($0.lower)) + " – " + SignalReference.hz(Double($0.upper)) }
                draft.name = label ?? draft.channels.first?.frequencyLabel ?? "Band Discovery"
                session.activityMonitors.request = .init(draft: draft)
                openWindow(id: "background-monitoring")
            } catch { issue = error.localizedDescription }
        }
        .help("Prepare a plan for this receiver and Explorer range. Stop Desk playback before the plan starts.")
        .alert("Couldn’t prepare this band", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
}

/// A Desk-based timed session retains its own capture settings and archive.
/// The shared workspace can inspect or stop it without moving the dial.
struct DeskMonitoringCard: View {
    let session: RadioSession
    let hunt: SignalHunt
    let run: OvernightSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(run.patrol == nil ? "Overnight" : "Band Patrol", systemImage: "moon.stars")
                    .font(.title3.bold())
                Text("Receiver Desk").foregroundStyle(.secondary)
                Spacer()
                Button("Morning report") {
                    session.activityMonitors.request = .init(tab: .morning, morning: run.morning)
                }
                Button("End & save report") { hunt.endOvernight(reason: "Ended manually") }
            }
            Text(run.receiver + " · " + (run.setup?.label ?? "Profile not recorded")).lineLimit(1)
            let target = hunt.overnight.patrol?.active?.range.label ?? run.monitoredRange?.label ?? run.dialLabel
            Text(target + " · " + hunt.overnight.health.rawValue).font(.callout)
            HStack {
                Text("Ends " + run.deadline.formatted(date: .abbreviated, time: .shortened))
                Spacer()
                Text("\(run.signals.count) signals · \(run.clips) clips · \(run.gapCount) gaps")
            }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}
