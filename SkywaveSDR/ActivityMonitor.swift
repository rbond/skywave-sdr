import Combine
import Foundation
import UserNotifications

struct ActivityMonitorRange: Codable, Equatable {
    var lower: UInt32
    var upper: UInt32
    var step: UInt32
    var mode: ReceiverMode
    var patrol: PatrolBand?
}

struct ActivityMonitorPlan: Codable, Identifiable {
    var id = UUID()
    var name = ""
    // The driver's numerical device index can change after a reconnect.
    var receiverID = ""
    var receiverName = ""
    var enabled = false
    var channels: [PinnedStation] = []
    var ranges: [ActivityMonitorRange] = []
    var startMinute: Int?
    var endMinute = 0
    var onceStart: Date?
    var onceEnd: Date?
    var keepAwake: Bool?
    var startedBy: String?
    var shortwaveHunting: Bool?
    // Older Band Discovery plans get the same protection as new ones.
    var filterDCSpikes: Bool?
    var detectsDCSpikes: Bool { isBandDiscovery && filterDCSpikes != false }
    var threshold: Float = 12
    var recordAudio = false
    var listenAlong: Bool?
    var captures: MonitorCaptureSettings?
    var notify = false
    // Missing on existing assignments. Their channels, steps and schedules
    // continue to use exactly the same tuning path after upgrading.
    var bandDiscovery: Bool?
    var isBandDiscovery: Bool {
        get { bandDiscovery == true }
        set { bandDiscovery = newValue ? true : nil }
    }

    var owner: String { "Monitor · " + name }

    static let maximumChannels = 1_024

    var stations: [PinnedStation] {
        get throws {
            var stations = channels
            let limit = Self.maximumChannels
            let tooMany = RadioError.message("Choose up to \(limit) channels including the ranges.")
            guard channels.count <= limit else { throw tooMany }
            for range in ranges {
                guard range.step > 0, range.lower <= range.upper else {
                    throw RadioError.message("Enter an ascending frequency range and a positive step.")
                }
                // Bound the expansion before iterating, even with a corrupt saved plan.
                let steps = Int((range.upper - range.lower) / range.step)
                guard steps < limit - stations.count else { throw tooMany }
                for index in 0...steps {
                    let frequency = range.lower + UInt32(index) * range.step
                    stations.append(PinnedStation(frequency: frequency, mode: range.mode, name: name))
                }
            }
            guard !stations.isEmpty else { throw RadioError.message("Add at least one channel or frequency range.") }
            var seen = Set<PinnedStation.ID>()
            return try stations.filter { station in
                guard PinnedStation.frequencyRange.contains(station.frequency),
                      station.mode != .adsb, station.mode != .ais else {
                    throw RadioError.message("Choose an audio mode and a frequency between 0.001 and 2000 MHz.")
                }
                if let issue = station.mode.dialIssue(at: station.frequency) { throw RadioError.message(issue) }
                return seen.insert(station.id).inserted
            }
        }
    }

    struct Target {
        let station: PinnedStation
        let slice: BackgroundBandSlice?
    }

    @MainActor func validate(in session: RadioSession, device: RadioDevice?) throws -> [PinnedStation] {
        try targets(in: session, device: device).map(\.station)
    }

    @MainActor func targets(in session: RadioSession, device: RadioDevice?) throws -> [Target] {
        guard !receiverID.isEmpty else { throw RadioError.message("Choose a receiver.") }
        guard !name.isEmpty, name.count <= 80 else { throw RadioError.message("Use an assignment name of 1–80 characters.") }
        try validateSchedule()
        try captures?.validate()
        if !isBandDiscovery && captures?.audioEnabled == true {
            throw RadioError.message("Use Transmission Inbox for channel audio.")
        }
        guard (3...40).contains(threshold) else { throw RadioError.message("Choose a sensitivity between 3 and 40 dB.") }
        return try validatedTargets(in: session, device: device)
    }

    // The active Desk may have switched to another SDR with a different input.
    // Use the same per-device input selection as a Skywave Remote listener.
    @MainActor static func input(for device: RadioDevice, in session: RadioSession) -> ReceiverAntenna {
        session.deskSession(for: device)?.antenna ?? session.selectedAntenna
    }

    @MainActor func validatedStations(in session: RadioSession, device: RadioDevice?) throws -> [PinnedStation] {
        try validatedTargets(in: session, device: device).map(\.station)
    }

    @MainActor private func validatedTargets(in session: RadioSession, device: RadioDevice?) throws -> [Target] {
        if isBandDiscovery {
            guard channels.isEmpty, !recordAudio else {
                throw RadioError.message("Use Channels for individual frequencies or Transmission Inbox recording.")
            }
            return try BackgroundBandSlice.slices(for: self, session: session, device: device).map {
                Target(station: $0.station, slice: $0)
            }
        }
        let list = try stations
        if let device {
            let antenna = Self.input(for: device, in: session)
            for station in list {
                if let issue = session.receptionIssue(station.frequency, mode: station.mode, receiver: device, antenna: antenna) {
                    throw RadioError.message(station.frequencyLabel + " · " + issue)
                }
            }
        }
        return list.map { Target(station: $0, slice: nil) }
    }
}

/// One notification per channel per 15 minutes, and at most one a minute
/// from a receiver even if its entire band becomes active at once.
struct ActivityMonitorAlertGate {
    private var latest: Date?
    private var stations: [PinnedStation.ID: Date] = [:]

    mutating func admit(_ station: PinnedStation.ID, at date: Date) -> Bool {
        if let latest, date.timeIntervalSince(latest) < 60 { return false }
        stations = stations.filter { date.timeIntervalSince($0.value) < 900 }
        guard stations[station] == nil else { return false }
        latest = date
        stations[station] = date
        return true
    }
}

@MainActor
final class ActivityMonitorManager: ObservableObject {
    @Published private(set) var plans: [ActivityMonitorPlan] = []
    @Published private(set) var status: [UUID: String] = [:]
    @Published private(set) var running: Set<UUID> = []
    @Published private(set) var operations: [UUID: MonitorOperation] = [:]
    // Only the settled visit is visible to passive observers. No engine is
    // acquired for the web, even when a saved assignment is enabled.
    struct LiveVisit {
        let radio: ReceiverRadio
        let range: SpectrumRange?
        let epoch: Int?
        var monitor: LiveMonitor?
    }
    private(set) var liveVisits: [String: LiveVisit] = [:]
    @Published private(set) var notificationIssue: String?
    let history: BackgroundMonitorStore
    let journalIndex: MonitorJournalIndex
    var unsavedPlan: ActivityMonitorPlan?
    @Published var request: BackgroundMonitorRequest?
    private static let key = "ActivityMonitorPlans"
    private weak var session: RadioSession?
    private let preferences: UserDefaults
    @Published private(set) var captureIssue: String?
    @Published var patrolMigrationIssue: String?
    private var inventory: AnyCancellable?
    private var started = false
    private var timer: Task<Void, Never>?
    private var workers: [UUID: Task<Void, Never>] = [:]
    private var retry: [UUID: ContinuousClock.Instant] = [:]
    private var nextDiscovery = ContinuousClock.now
    // Switching plans on one SDR keeps that receiver's notification cooldowns.
    private var alerts: [String: ActivityMonitorAlertGate] = [:]
    private var requestingPermission: Task<Void, Never>?

    init(session: RadioSession, preferences: UserDefaults) {
        self.session = session
        journalIndex = MonitorJournalIndex(session.discoveryFleet.journal)
        history = BackgroundMonitorStore(root: session.discoveryFleet.root, preferences: preferences)
        self.preferences = preferences
        if let data = preferences.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([ActivityMonitorPlan].self, from: data) {
            plans = saved
        }
    }

    func clearCaptureIssue() { captureIssue = nil }

    func activationIssue(for plan: ActivityMonitorPlan) -> String? {
        let now = Date()
        if plan.expired(at: now) { return "This one-time schedule has ended. Choose a new date to enable it." }
        if plan.isBandDiscovery, !plan.ranges.isEmpty, plan.nextStart(after: now) == nil {
            return "No band has a remaining window in this schedule."
        }
        if let other = plans.first(where: { $0.enabled && $0.id != plan.id && plan.overlaps($0, from: now) }) {
            return "Overlaps “\(other.name)” on this SDR. Change the times or pause that plan."
        }
        if let hunt = session?.discoveryFleet.hunts[plan.receiverID], hunt.overnight.running,
           let deadline = hunt.overnight.report?.deadline, let next = plan.nextStart(after: now), next < deadline {
            return "Overlaps a Signal Discovery session ending at " + deadline.formatted(date: .abbreviated, time: .shortened) + "."
        }
        return nil
    }

    func overlapOnDesk(_ device: RadioDevice, from now: Date, until deadline: Date) -> ActivityMonitorPlan? {
        plans.first {
            guard $0.enabled, $0.receiverID == device.physicalIdentity, let start = $0.nextStart(after: now) else { return false }
            return start < deadline
        }
    }

    func save(_ value: ActivityMonitorPlan) throws {
        guard let session else { return }
        var plan = value
        plan.name = plan.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let device = session.receiverDevices.first { $0.physicalIdentity == plan.receiverID }
        _ = try plan.validate(in: session, device: device)
        if plan.enabled, let issue = activationIssue(for: plan) { throw RadioError.message(issue) }
        if plans.contains(where: { $0.id != plan.id && $0.name.localizedCaseInsensitiveCompare(plan.name) == .orderedSame }) {
            throw RadioError.message("Choose a different name for this plan.")
        }
        var updated = plans
        if let index = updated.firstIndex(where: { $0.id == plan.id }) { updated[index] = plan }
        else { updated.append(plan) }
        try replace(updated, changed: plan.id)
        if plan.enabled && plan.notify { requestNotifications() }
    }

    func setEnabled(_ enabled: Bool, for id: UUID) throws {
        guard var plan = plans.first(where: { $0.id == id }), plan.enabled != enabled else { return }
        plan.enabled = enabled
        if enabled { try save(plan) }
        else {
            // A device may have disconnected or become incompatible. Always allow stopping.
            try replace(plans.map { $0.id == id ? plan : $0 }, changed: id)
        }
    }

    @discardableResult func pauseMonitor(named name: String) -> Bool {
        guard let plan = plans.first(where: { $0.owner == name }) else { return false }
        try? setEnabled(false, for: plan.id)
        return true
    }

    func remove(_ id: UUID) {
        try? replace(plans.filter { $0.id != id }, changed: id)
    }

    private func replace(_ updated: [ActivityMonitorPlan], changed id: UUID) throws {
        let encoded = try JSONEncoder().encode(updated)
        preferences.set(encoded, forKey: Self.key)
        plans = updated
        if !updated.contains(where: { $0.enabled && $0.notify }) { notificationIssue = nil }
        workers[id]?.cancel()
        retry[id] = nil
        status[id] = nil
        reschedule()
    }

    // Lifecycle belongs to the application, independent of any visible window.
    func start() {
        guard !started else { return }
        started = true
        if let session {
            migratePatrols(session.availableReceivers, session: session, preferences: preferences)
            inventory = session.$availableReceivers.dropFirst().sink { [weak self] devices in
                // The inventory is published before RadioSession updates its selection.
                Task { @MainActor [weak self] in
                    guard let self, self.started, let session = self.session else { return }
                    self.migratePatrols(devices, session: session, preferences: self.preferences)
                }
            }
            Task { [weak self, store = session.discoveryFleet.journal] in
                do { try await store.pruneMonitorCaptures() }
                catch { self?.captureIssue = error.localizedDescription }
            }
        }
        Task { [history] in await history.load() }
        reschedule()
    }

    func stop() async {
        started = false
        inventory = nil
        timer?.cancel()
        timer = nil
        let existing = Array(workers.values)
        for worker in existing { worker.cancel() }
        for worker in existing { await worker.value }
        await session?.channelActivity.drain()
        await history.drain()
    }

    private func reschedule() {
        guard started else { return }
        reconcile()
        if !plans.contains(where: \.enabled) {
            timer?.cancel()
            timer = nil
        } else if timer == nil {
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self else { return }
                    self.reconcile()
                }
            }
        }
    }

    private func setStatus(_ message: String, for id: UUID) {
        if status[id] != message { status[id] = message }
    }

    private func reconcile() {
        guard started, let session else { return }
        let now = Date()
        // Retire even missed or disconnected one-time plans. They remain
        // editable, but a relaunch must never turn one into a daily job.
        if plans.contains(where: { $0.enabled && $0.expired(at: now) }) {
            var updated = plans
            for index in updated.indices where updated[index].enabled && updated[index].expired(at: now) {
                updated[index].enabled = false
            }
            if let data = try? JSONEncoder().encode(updated) {
                preferences.set(data, forKey: Self.key)
                plans = updated
                if !updated.contains(where: { $0.enabled && $0.notify }) { notificationIssue = nil }
                if !updated.contains(where: \.enabled) { timer?.cancel(); timer = nil }
            }
        }
        for plan in plans {
            let id = plan.id
            let inactive: String?
            if plan.expired(at: now) { inactive = "Schedule ended" }
            else if !plan.enabled { inactive = "Paused" }
            else if session.channelActivity.policy == .off { inactive = "Paused · Activity History is off" }
            else if !plan.scheduled(at: now) {
                if let next = plan.nextStart(after: now) {
                    inactive = "Starts " + next.formatted(date: .abbreviated, time: .shortened)
                } else { inactive = "No remaining patrol windows" }
            }
            else { inactive = nil }
            if let inactive {
                workers[id]?.cancel()
                setStatus(inactive, for: id)
                retry[id] = nil
                continue
            }
            guard workers[id] == nil else { continue }
            if let after = retry[id], after > .now { continue }
            guard let device = session.receiverDevices.first(where: { $0.physicalIdentity == plan.receiverID }) else {
                setStatus("Waiting for this receiver to reconnect", for: id)
                if ContinuousClock.now >= nextDiscovery {
                    nextDiscovery = .now + .seconds(30)
                    session.refreshReceiverDiscovery()
                }
                continue
            }
            guard let factory = session.independentRadioFactory else {
                setStatus("Independent receiver routing is unavailable", for: id)
                continue
            }
            do {
                let targets = try plan.targets(in: session, device: device)
                guard session.discoveryFleet.hunts[plan.receiverID]?.overnight.running != true,
                      session.reserveActivityMonitor(plan.owner, on: device) else {
                    setStatus("Waiting for this receiver to be free", for: id)
                    continue
                }
                let engine = factory(plan.listenAlong == true)
                running.insert(id)
                setStatus("Starting…", for: id)
                workers[id] = Task { [self] in
                    await run(plan, targets: targets, device: device, engine: engine, session: session)
                }
            } catch {
                setStatus(error.localizedDescription, for: id)
                retry[id] = .now + .seconds(10)
            }
        }
    }

    private func run(_ plan: ActivityMonitorPlan, targets: [ActivityMonitorPlan.Target], device: RadioDevice,
                     engine: any ScanRadio, session: RadioSession) async {
        let id = plan.id
        var failure: String?
        let activity = plan.keepAwake == true ? ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Skywave SDR background monitoring") : nil
        defer { if let activity { ProcessInfo.processInfo.endActivity(activity) } }
        let antenna = ActivityMonitorPlan.input(for: device, in: session)
        engine.setAntenna(antenna)
        session.configureMonitorAudio(plan, engine: engine, device: device)
        engine.setRFMeasurement(true)
        engine.setTransmissionCapture(plan.recordAudio || (plan.isBandDiscovery && plan.captures?.audioEnabled == true))
        // Validation requires at least one channel or slice before a lease is acquired.
        let first = (targets.first { $0.slice?.patrol?.active(at: .now) ?? true } ?? targets[0]).station
        let recorder = BackgroundMonitorRecorder(store: history, session: session, plan: plan,
                                                  device: device, first: first, total: targets.count)
        let captures = MonitorCaptureCollector(plan: plan, device: device, fleet: session.discoveryFleet,
                                               engine: engine, recorder: recorder)
        do {
            session.updateExternalReceiverFrequency(first.frequency, for: plan.owner)
            session.updateExternalReceiverActivity(.init(state: .starting, frequencies: [first.frequency],
                detail: first.mode.rawValue, sharesSignal: true), for: plan.owner)
            if plan.isBandDiscovery {
                let notebook = session.discoveryFleet.notebook
                await notebook.load()
                guard notebook.ready else { throw RadioError.message("Couldn’t open Discovery history. " + notebook.issue) }
            }
            while true {
                var visited = 0
                for (i, target) in targets.enumerated() {
                    try Task.checkCancellation()
                    guard plan.scheduled(at: .now), session.channelActivity.policy != .off else { throw CancellationError() }
                    if target.slice?.patrol?.active(at: .now) == false { continue }
                    visited += 1
                    // Keep the last measured dial and plot together while the open tuner settles.
                    let station = target.station
                    let initial = try await session.tuneForMeasurement(station.frequency, mode: station.mode,
                        receiver: engine, device: device, antenna: antenna)
                    try Task.checkCancellation()
                    let tunedAt = Date()
                    guard plan.scheduled(at: tunedAt), session.channelActivity.policy != .off else { throw CancellationError() }
                    if target.slice?.patrol?.active(at: tunedAt) == false { continue }
                    recorder.begin(station, position: i + 1, range: target.slice?.range)
                    if let radio = engine as? ReceiverRadio {
                        liveVisits[device.physicalIdentity] = LiveVisit(radio: radio, range: target.slice?.range,
                            epoch: initial.tuneEpoch, monitor: nil)
                    }
                    defer { liveVisits[device.physicalIdentity] = nil }
                    if let slice = target.slice {
                        try await survey(slice, initial: initial, plan: plan, targets: targets, index: i, antenna: antenna,
                                         session: session, device: device, engine: engine, recorder: recorder, captures: captures)
                    } else {
                        try await visit(station, initial: initial, plan: plan, single: targets.count == 1,
                                        session: session, device: device, engine: engine, recorder: recorder, captures: captures)
                    }
                }
                guard visited > 0 else { throw CancellationError() }
                if visited == targets.count { recorder.completedCycle() }
            }
        } catch is CancellationError {
            // Manual pause, end of schedule, sleep or a changed assignment.
        } catch {
            failure = error.localizedDescription
        }
        let reason: String
        if let failure { reason = failure }
        else if session.channelActivity.policy == .off { reason = "Activity History off" }
        else if !plan.scheduled(at: .now) { reason = "Schedule ended" }
        else if !plans.contains(where: { $0.id == id && $0.enabled }) { reason = "Paused" }
        else { reason = started ? "Plan changed" : "Skywave stopped" }
        operations[id] = nil
        session.silenceMonitorAudio(plan)
        engine.setTransmissionCapture(false)
        engine.stop()
        await engine.waitUntilStopped()
        recorder.finish(reason, interrupted: failure != nil)
        session.releaseActivityMonitor(plan.owner)
        running.remove(id)
        session.channelActivity.flushAfterScan()
        // Release the SDR before waiting for final journal writes. A new session
        // on this plan will use a new run ID even if an old save finishes late.
        await captures.drain()
        if let issue = captures.issue { captureIssue = issue }
        workers[id] = nil
        if let failure, !Task.isCancelled {
            setStatus(failure + " Retrying shortly.", for: id)
            retry[id] = .now + .seconds(15)
        }
        // A following window may already be open. Hand off only after the
        // driver has stopped and the old reservation has been released.
        reschedule()
    }

    private func requestNotifications() {
        guard requestingPermission == nil else { return }
        requestingPermission = Task {
            defer { requestingPermission = nil }
            do {
                let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                guard plans.contains(where: { $0.enabled && $0.notify }) else { return }
                notificationIssue = allowed ? nil : "Enable Skywave notifications in System Settings to receive activity alerts."
            } catch { notificationIssue = error.localizedDescription }
        }
    }

    private func alert(_ plan: ActivityMonitorPlan, station: PinnedStation) {
        guard plan.notify, alerts[plan.receiverID, default: ActivityMonitorAlertGate()].admit(station.id, at: .now) else { return }
        Task {
            // A strong channel may be detected before the user answers the first prompt.
            await requestingPermission?.value
            let center = UNUserNotificationCenter.current()
            let permission = await center.notificationSettings().authorizationStatus
            guard started, running.contains(plan.id), session?.channelActivity.policy != .off,
                  plans.contains(where: { $0.id == plan.id && $0.enabled && $0.notify }) else { return }
            guard permission == .authorized else {
                notificationIssue = "Enable Skywave notifications in System Settings to receive activity alerts."
                return
            }
            let content = UNMutableNotificationContent()
            content.title = plan.name
            content.body = "Activity on " + station.frequencyLabel + " · " + station.mode.rawValue
            content.threadIdentifier = "Skywave.ActivityMonitor"
            do {
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
                notificationIssue = nil
            } catch { notificationIssue = error.localizedDescription }
        }
    }
}

private extension ActivityMonitorManager {
    /// A single channel stays tuned. In a rotation a strong continuous carrier
    /// must not starve the rest of the assignment, even while saving a clip.
    func visit(_ station: PinnedStation, initial: RadioSnapshot, plan: ActivityMonitorPlan, single: Bool,
               session: RadioSession, device: RadioDevice, engine: any ScanRadio,
               recorder: BackgroundMonitorRecorder, captures: MonitorCaptureCollector) async throws {
        defer { captures.endVisit() }
        if operations[plan.id] == nil { operations[plan.id] = single ? .hold : .channels }
        let start = ContinuousClock.now
        let dwell = start + .milliseconds(station.mode == .hdRadio ? 6_000 : 600)
        let limit = start + .seconds(plan.recordAudio ? 15 : (plan.captures?.enabled == true ? 7 : 2))
        let key = device.discoveryKey
        let label = device.discoveryLabel
        var profile = session.discoveryFleet.receptionProfile(for: device, cached: nil)
        var source = ActivityHistoryChannel.profiledReceiverID(key, setup: profile.setup)
        var name = label + " · " + profile.setup.label
        var observation = ChannelActivityObservation()
        var lastFrame: Int?
        var lastUpdate = start
        var holding = false
        var quietSince: ContinuousClock.Instant?
        var capture: TransmissionCapture?
        var segment = Date()
        var clipRun = recorder.run.id

        func saveAudio(finish: Bool) {
            guard let buffer = capture else { return }
            let last = finish ? buffer.finish() : nil
            for audio in buffer.takeCompletedSegments() {
                session.transmissionInbox.save(audio, station: station, at: segment, monitorRunID: clipRun)
                segment = segment.addingTimeInterval(audio.duration)
            }
            if let last { session.transmissionInbox.save(last, station: station, at: segment, monitorRunID: clipRun) }
            if finish { capture = nil }
        }
        defer { saveAudio(finish: true) }

        var sample = initial
        while true {
            try Task.checkCancellation()
            let now = Date(), instant = ContinuousClock.now
            guard plan.scheduled(at: now), session.channelActivity.policy != .off else { throw CancellationError() }
            guard sample.tunedFrequency == station.frequency, sample.mode == station.mode,
                  sample.deskGainDevice == nil || sample.deskGainDevice == device.id else {
                throw RadioError.message("The receiver did not tune the requested channel.")
            }
            guard instant - lastUpdate < .seconds(5) else { throw RadioError.message("The receiver stopped delivering samples.") }
            if lastFrame != sample.frame {
                if lastFrame == nil { session.updateExternalReceiverFrequency(station.frequency, for: plan.owner) }
                lastFrame = sample.frame
                lastUpdate = instant
                let newProfile = session.discoveryFleet.receptionProfile(for: device, cached: profile)
                let split = recorder.splitIfNeeded(setup: newProfile.setup, at: now)
                if split {
                    // The old buffer, including any queued segments, belongs
                    // to the old setup. Do not carry pre-roll across sessions.
                    saveAudio(finish: true)
                    if plan.recordAudio { engine.transmissionCapture(epoch: initial.tuneEpoch)?.clearPreRoll() }
                    clipRun = recorder.run.id
                    holding = false
                    quietSince = nil
                }
                if split || profile != newProfile {
                    observation = ChannelActivityObservation()
                    profile = newProfile
                    source = ActivityHistoryChannel.profiledReceiverID(key, setup: profile.setup)
                    name = label + " · " + profile.setup.label
                }
                let active = session.pinIsActive(sample, threshold: holding ? plan.threshold - 3 : plan.threshold)
                let valid = sample.receiving && !sample.rfOverload && !sample.replaying && sample.streamFailure == nil &&
                    (sample.rfReading?.margin.isFinite == true || station.mode == .hdRadio ||
                     (station.mode == .broadcastFM && active))
                let measured = observation.measure(frame: sample.frame, active: valid ? active : nil,
                                                   time: now, instant: instant)
                recorder.interval(measured?.0, valid: valid, at: now, noise: sample.rfReading?.noise, active: measured?.1)
                captures.channel(sample, run: recorder.run, active: valid && active, at: now)
                if let issue = captures.issue, captureIssue != issue { captureIssue = issue }
                if let (period, signal) = measured {
                    session.channelActivity.note(station.id, period: period, active: signal, source: .background,
                                                 receiverID: source, receiverName: name)
                    if signal && active {
                        recorder.channelHit(station, margin: sample.rfReading?.margin, at: now)
                    }
                    if signal && active && !holding {
                        holding = true
                        alert(plan, station: station)
                        if plan.recordAudio {
                            capture = engine.transmissionCapture(epoch: initial.tuneEpoch)
                            if let capture { segment = now.addingTimeInterval(-capture.begin()) }
                            else { session.transmissionInbox.noteRecordingIssue("No audio for " + station.frequencyLabel) }
                        }
                    }
                }
                recorder.publish()
                if valid && active { quietSince = nil }
                else if holding {
                    if let quietSince, instant - quietSince >= .milliseconds(1_300) {
                        holding = false
                        saveAudio(finish: true)
                    } else if quietSince == nil { quietSince = instant }
                }
                liveVisits[device.physicalIdentity]?.monitor = LiveMonitor(
                    state: single || holding ? .hold : .rotation, reliable: valid,
                    signalsHz: active ? [station.frequency] : [])
                let action = !valid ? "No reliable reading" : holding ? (capture == nil ? "Active" : "Recording") : "Monitoring"
                let detail = action + " · " + station.frequencyLabel + " · " + station.mode.rawValue
                setStatus(detail, for: plan.id)
                let signal = ReceiverSignalPreview(bins: sample.spectrum, frame: sample.frame,
                    sampleRate: sample.inputRate, centerFrequency: sample.tunedFrequency + sample.tunerOffset)
                session.updateExternalReceiverActivity(.init(state: holding ? .receiving : .listening,
                    frequencies: [station.frequency], detail: action + " · " + station.mode.rawValue, sampleRate: sample.inputRate,
                    rfOverload: sample.rfOverload, gainError: sample.gainError, signal: signal, sharesSignal: true,
                    gain: sample.receiverGain, antenna: sample.receiverAntenna), for: plan.owner)
            }
            saveAudio(finish: false)
            if !single && instant >= dwell && (!holding || instant >= limit) { return }
            try await Task.sleep(for: .milliseconds(100))
            sample = try session.measurementSnapshot(epoch: initial.tuneEpoch, receiver: engine)
        }
    }
}

private extension ActivityMonitorManager {
    func survey(_ initialSlice: BackgroundBandSlice, initial: RadioSnapshot, plan: ActivityMonitorPlan,
                targets: [ActivityMonitorPlan.Target], index: Int, antenna: ReceiverAntenna,
                session: RadioSession, device: RadioDevice, engine: any ScanRadio,
                recorder: BackgroundMonitorRecorder, captures: MonitorCaptureCollector) async throws {
        defer { captures.endVisit() }
        var slice = initialSlice
        let fleet = session.discoveryFleet
        let notebook = fleet.notebook
        let fallback = DiscoveryPreferences.load(from: preferences, key: DiscoveryPreferences.storageKey(for: device))
        func newDetector() -> BackgroundBandDetector {
            BackgroundBandDetector(slice: slice, threshold: plan.threshold, filterDCSpikes: plan.detectsDCSpikes)
        }
        var detector = newDetector()
        var observation = ChannelActivityObservation()
        var latestCount = 0
        var lastFrame: Int?
        var lastUpdate = ContinuousClock.now
        let started = lastUpdate
        var detections: [UInt32] = []
        var checked = false
        var centerShifted = false
        var dcFiltered = false
        var consecutiveSpikes = 0
        var triedShift = false
        let end = lastUpdate + .seconds(slice.dwell)
        operations[plan.id] = .survey(plan, targets: targets, index: index, start: lastUpdate, end: end, date: .now)
        var sample = initial
        while true {
            try Task.checkCancellation()
            let station = slice.station
            let now = Date(), instant = ContinuousClock.now
            guard plan.scheduled(at: now), session.channelActivity.policy != .off else { throw CancellationError() }
            if slice.patrol?.active(at: now) == false { return }
            guard sample.tunedFrequency == station.frequency, sample.mode == station.mode,
                  sample.deskGainDevice == nil || sample.deskGainDevice == device.id else {
                throw RadioError.message("The receiver did not tune the requested band.")
            }
            guard instant - lastUpdate < .seconds(5) else { throw RadioError.message("The receiver stopped delivering samples.") }
            if sample.frame != lastFrame {
                if lastFrame == nil { session.updateExternalReceiverFrequency(station.frequency, for: plan.owner) }
                lastFrame = sample.frame
                let options = fleet.hunts[device.physicalIdentity]?.options ?? fallback
                let split = recorder.splitIfNeeded(setup: options.setup, at: now)
                if split || instant - lastUpdate > ChannelActivityObservation.freshness {
                    detector = newDetector()
                    consecutiveSpikes = 0
                    checked = false
                    detections = []
                    dcFiltered = false
                    if split { observation = ChannelActivityObservation() }
                    latestCount = 0
                }
                lastUpdate = instant
                let source = DiscoverySource(key: recorder.run.receiverID, receiver: recorder.run.receiverName,
                                             setup: options.setup)
                let rules = options.rules
                let learned = rules.suppressLearned ? notebook.learned(for: source) : [:]
                let readings = detector.receive(sample, at: now, rules: rules, learned: learned)
                let period = observation.measure(frame: sample.frame, active: detector.valid ? true : nil,
                                                 time: now, instant: instant)
                recorder.interval(period?.0, valid: detector.valid, at: now, noise: detector.noiseFloor)
                captures.band(sample, run: recorder.run, detector: detector, at: now)
                if let issue = captures.issue, captureIssue != issue { captureIssue = issue }
                if let readings {
                    let band = DiscoveryBand(source: source, mode: station.mode, lower: slice.range.lower,
                        upper: slice.range.upper, settings: "Band Discovery · \(Int(plan.threshold)) dB",
                        session: recorder.run.id, exclusions: rules.exclusions, backgroundMonitoring: true)
                    // Discovery supplies calendar checks for this slice. No tuned
                    // channel interval is synthesized from its center frequency.
                    notebook.sample(readings, band: band, at: now, monitoring: recorder.run.id,
                                    dcSuppressed: detector.dcSuppressed)
                    recorder.bandCheck(readings, at: now, spike: detector.spikeCenter)
                    let visible = readings.filter { $0.value.visible }
                    latestCount = visible.count
                    checked = true
                    dcFiltered = !detector.dcSuppressed.isEmpty
                    detections = visible.sorted {
                        $0.value.margin == $1.value.margin ? $0.key < $1.key : $0.value.margin > $1.value.margin
                    }.prefix(8).map { $0.key }
                    if plan.notify {
                        for (hz, _) in visible.sorted(by: { $0.value.margin > $1.value.margin }) {
                            alert(plan, station: .init(frequency: hz, mode: station.mode, name: plan.name))
                        }
                    }
                    // Only during settling, before the five-second capture gate.
                    // Hold the shifted tuning for the rest of this visit. A true
                    // carrier on the old center is now free to trigger normally.
                    consecutiveSpikes = detector.spikeCenter == nil ? 0 : consecutiveSpikes + 1
                    if !triedShift, consecutiveSpikes >= 2, instant - started < .seconds(4),
                       let center = detector.spikeCenter, detector.dcSuppressed.contains(center),
                       let shifted = slice.shiftedForDC(plan: plan, targets: targets.count, session: session,
                                                        device: device, antenna: antenna) {
                        triedShift = true
                        captures.endVisit()
                        // Never join detections from the old tuning to an unsettled spectrum.
                        liveVisits[device.physicalIdentity] = nil
                        let next = shifted.station
                        do {
                            sample = try await session.tuneForMeasurement(next.frequency, mode: next.mode,
                                receiver: engine, device: device, antenna: antenna)
                            try Task.checkCancellation()
                            guard sample.tunedFrequency == next.frequency, sample.mode == next.mode else {
                                throw RadioError.message("The receiver did not shift to the alternate tuning.")
                            }
                            slice = shifted
                            centerShifted = true
                            recorder.movedCenter(from: center, to: next)
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            // If the driver rejects the optional shift, fall back
                            // once to the original tuning with passive filtering.
                            try Task.checkCancellation()
                            guard plan.scheduled(at: .now), session.channelActivity.policy != .off else { throw CancellationError() }
                            sample = try await session.tuneForMeasurement(station.frequency, mode: station.mode,
                                receiver: engine, device: device, antenna: antenna)
                        }
                        if let radio = engine as? ReceiverRadio {
                            liveVisits[device.physicalIdentity] = LiveVisit(radio: radio, range: slice.range,
                                epoch: sample.tuneEpoch, monitor: nil)
                        }
                        checked = false
                        detections = []
                        dcFiltered = false
                        observation = ChannelActivityObservation()
                        detector = newDetector()
                        lastFrame = nil
                        lastUpdate = .now
                        latestCount = 0
                        continue
                    }
                } else if !detector.valid {
                    checked = false
                    detections = []
                    dcFiltered = false
                    latestCount = 0
                    consecutiveSpikes = 0
                }
                recorder.publish()
                let dc: LiveMonitor.DC = centerShifted ? .shifted : dcFiltered ? .filtered :
                    (plan.detectsDCSpikes && station.mode != .broadcastFM ? .checking : .off)
                liveVisits[device.physicalIdentity]?.monitor = LiveMonitor(
                    state: targets.count == 1 ? .hold : .rotation,
                    reliable: detector.valid && checked, dc: dc, signalsHz: detections)
                let action = !detector.valid ? "No reliable reading" :
                    latestCount == 0 ? "Searching" : "\(latestCount) signal\(latestCount == 1 ? "" : "s")"
                let detail = "Band Discovery · " + action
                setStatus(detail + " · " + slice.range.label, for: plan.id)
                let preview = ReceiverSignalPreview(bins: sample.spectrum, frame: sample.frame,
                    sampleRate: sample.inputRate, centerFrequency: sample.tunedFrequency + sample.tunerOffset)
                session.updateExternalReceiverActivity(.init(state: latestCount > 0 ? .receiving : .listening,
                    frequencies: [station.frequency], detail: detail, sampleRate: sample.inputRate,
                    rfOverload: sample.rfOverload, gainError: sample.gainError, signal: preview, sharesSignal: true,
                    gain: sample.receiverGain, antenna: sample.receiverAntenna), for: plan.owner)
            }
            if targets.count > 1 && instant >= end { return }
            try await Task.sleep(for: .milliseconds(100))
            sample = try session.measurementSnapshot(epoch: sample.tuneEpoch, receiver: engine)
        }
    }
}
