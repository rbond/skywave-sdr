import CryptoKit
import Foundation

extension RadioDevice {
    // Raw serials never go into reports, file names or UI labels. Ambiguous
    // RTL devices have a connection-scoped identity from RTLDeviceInventory.
    var discoveryKey: String {
        SHA256.hash(data: Data(physicalIdentity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    var discoveryLabel: String {
        name + " · " + String(discoveryKey.prefix(6)).uppercased()
    }
}

extension SignalHunt {
    func isSelected(_ session: RadioSession) -> Bool {
        guard let device else { return true }
        return session.listeningReceiver?.physicalIdentity == device.physicalIdentity
    }

    /// Resolve the current engine by its physical owner on every use. Never
    /// borrow another receiver just because this one left the foreground.
    func source(in session: RadioSession) -> (any ScanRadio)? {
        guard let device else { return session.listeningBusy ? nil : session.radio }
        guard session.phoneReceiverIssue(device) == nil, !session.phoneOwns(device) else { return nil }
        if isSelected(session) {
            guard !session.listeningBusy, session.selectedDevice == device.id else { return nil }
            return session.radio
        }
        guard let route = session.deskSession(for: device), session.deskOwnsPlayback(device),
              !route.closing, !route.isUsing(session.radio) else { return nil }
        return route.radio
    }

    func snapshot(_ session: RadioSession) -> RadioSnapshot {
        guard let engine = source(in: session) else { return RadioSnapshot() }
        let value = engine.snapshot()
        if let device, let actual = value.deskGainDevice, actual != device.id { return RadioSnapshot() }
        return value
    }

    func startIssue(in session: RadioSession) -> String? {
        if let device {
            if session.phoneOwns(device) { return "In use by Skywave Remote." }
            if let reason = session.phoneReceiverIssue(device) { return reason }
        }
        let state = snapshot(session)
        guard state.receiving, !state.replaying, state.mode != .adsb, state.mode != .ais,
              let active = device ?? session.listeningReceiver, !session.phoneOwns(active) else {
            return "Start live SDR listening in Receiver Desk first."
        }
        if overnight.patrolEnabled { return nil }
        if let range { return range.issue(state) }
        guard WaterfallViewport(frequency: state.tunedFrequency, offset: state.tunerOffset,
            rate: state.inputRate, mode: state.mode, bins: state.spectrum.count, zoom: 1) != nil else {
            return "Choose a custom range in Explorer or tune inside the selected service."
        }
        return nil
    }

    func tuneIssue(_ dial: SignalDial, _ session: RadioSession) -> String? {
        guard isSelected(session) else { return "Select this SDR in Receiver Desk to tune it." }
        if overnight.running { return "End this receiver’s session to tune." }
        return dial.issue(session)
    }

    func tune(_ dial: SignalDial, _ session: RadioSession) {
        guard tuneIssue(dial, session) == nil else { return }
        dial.tune(session)
    }

    func stopDiscovery(_ reason: String) {
        if overnight.running { endOvernight(reason: reason) }
        enabled = false
        pause()
        stream.reset()
    }
}

/// The detector's row counter belongs to one physical stream. Re-selecting a
/// running engine changes the view only, without resetting this history.
@MainActor final class DiscoveryStream {
    var detector = WaterfallDetector()
    private(set) var rows = [[Float]]()
    private var frame: Int?
    private var epoch: Int?
    private var engine: ObjectIdentifier?
    private var lastMode: ReceiverMode?
    private var lastDial: UInt32?
    private var range: SpectrumRange?

    func reset() {
        detector.interrupt()
        rows.removeAll()
        frame = nil
        engine = nil
    }

    func pump(_ hunt: SignalHunt, session: RadioSession, now: Date) {
        guard hunt.enabled, hunt.overnight.patrol?.clock.waiting != true, let radio = hunt.source(in: session) else {
            if frame != nil { reset(); hunt.pause() }
            return
        }
        let state = radio.snapshot()
        guard state.receiving, !state.replaying, state.mode != .adsb, state.mode != .ais,
              state.deskGainDevice == nil || hunt.device == nil || state.deskGainDevice == hunt.device?.id,
              hunt.range?.issue(state) == nil else {
            if frame != nil { reset(); hunt.pause() }
            return
        }
        let id = ObjectIdentifier(radio as AnyObject)
        if id != engine || epoch != state.tuneEpoch || lastMode != state.mode ||
            lastDial != state.tunedFrequency || range != hunt.range {
            if frame != nil { reset(); hunt.pause() }
            engine = id
            epoch = state.tuneEpoch
            lastMode = state.mode
            lastDial = state.tunedFrequency
            range = hunt.range
        }
        if frame != state.frame {
            frame = state.frame
            rows.insert(state.activitySpectrum.isEmpty ? state.spectrum : state.activitySpectrum, at: 0)
            if rows.count > 100 { rows.removeLast() }
            detector.receive(state, rows: rows, sensitivity: hunt.sensitivity,
                             hunting: hunt.shortwaveEnabled(state.mode), range: hunt.range,
                             suppressNoise: hunt.suppressNoise, now: now)
        } else {
            detector.expire(at: now)
        }
        hunt.update(detector, session: session, now: now)
    }
}

@MainActor final class DiscoveryFleet {
    static let shared = DiscoveryFleet()
    let root: URL
    let journal: SignalJournalStore
    private let preferences: UserDefaults
    private(set) var hunts = [String: SignalHunt]()
    private let unassigned: SignalHunt
    let reports: DiscoveryReports
    let notebook: DiscoveryNotebook

    init(root: URL = URL.applicationSupportDirectory.appending(path: "Skywave SDR/Signal ID"),
         preferences: UserDefaults = .standard, journal: SignalJournalStore = .shared) {
        self.root = root
        self.preferences = preferences
        self.journal = journal
        reports = DiscoveryReports(root: root)
        notebook = DiscoveryNotebook(root: root, preferences: preferences)
        unassigned = SignalHunt(preferences: preferences,
            store: HuntReportStore(url: root.appendingPathComponent("Activity.json")), journal: journal, notebook: notebook)
    }

    // A receiver may have only a watchlist and no recordings or reports. Do
    // not instantiate a hunt (which claims the legacy store) just to read it.
    var savedActivityDefaults: (owner: String?, watches: [String: Data]) {
        let base = "SignalHuntWatches"
        var watches = [String: Data]()
        for (name, value) in preferences.dictionaryRepresentation() {
            if name == base { watches[""] = value as? Data }
            else if name.hasPrefix(base + "."), name.count > base.count + 1 {
                watches[String(name.dropFirst(base.count + 1))] = value as? Data
            }
        }
        return (preferences.string(forKey: "DiscoveryOriginalReceiver"), watches)
    }

    struct ReceptionProfile: Equatable {
        let setup: DiscoverySetup
        let revision: Int
    }

    /// A retained Desk or phone stream may start before Discovery has ever
    /// viewed the SDR. Read its saved selection without claiming a legacy
    /// watchlist, then use the live hunt as soon as it exists.
    func receptionProfile(for device: RadioDevice, cached: ReceptionProfile?) -> ReceptionProfile {
        if let hunt = hunts[device.physicalIdentity] {
            return ReceptionProfile(setup: hunt.options.setup, revision: hunt.setupRevision)
        }
        if let cached { return cached }
        let key = DiscoveryPreferences.storageKey(for: device)
        return ReceptionProfile(setup: DiscoveryPreferences.load(from: preferences, key: key).setup, revision: 0)
    }

    func monitoringOptions(for device: RadioDevice) -> DiscoveryPreferences {
        hunts[device.physicalIdentity]?.options ??
            DiscoveryPreferences.load(from: preferences, key: DiscoveryPreferences.storageKey(for: device))
    }

    var timedHunts: [SignalHunt] {
        hunts.values.filter { $0.overnight.running }.sorted { $0.discoverySource.key < $1.discoverySource.key }
    }

    func hunt(for device: RadioDevice?) -> SignalHunt {
        guard let device else { return unassigned }
        if let existing = hunts[device.physicalIdentity] {
            if existing.device?.id != device.id { existing.device = device }
            return existing
        }
        let key = device.discoveryKey
        // Adopt the old single-receiver store once. Other receivers never
        // read or write that watchlist, activity file or in-progress checkpoint.
        let ownerKey = "DiscoveryOriginalReceiver"
        if preferences.string(forKey: ownerKey) == nil { preferences.set(key, forKey: ownerKey) }
        let legacy = preferences.string(forKey: ownerKey) == key
        let folder = legacy ? root : root.appending(path: "Receivers/\(key)")
        let store = HuntReportStore(url: folder.appendingPathComponent("Activity.json"))
        let hunt = SignalHunt(preferences: preferences, store: store, journal: journal, device: device, legacy: legacy, notebook: notebook)
        hunt.overnight.didFinish = { [reports, weak hunt] run in
            reports.finished(run) { [weak hunt] message in
                hunt?.issue = "Couldn’t write combined report. " + message
            }
        }
        hunts[device.physicalIdentity] = hunt
        return hunt
    }

    func receivers(in session: RadioSession) -> [RadioDevice] {
        var list = session.receiverDevices
        for hunt in hunts.values {
            if let device = hunt.device, (hunt.enabled || hunt.overnight.running),
               !list.contains(where: { $0.physicalIdentity == device.physicalIdentity }) { list.append(device) }
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0.physicalIdentity).inserted }
    }

    func pump(_ session: RadioSession, now: Date = .now) {
        for hunt in hunts.values where hunt.enabled {
            hunt.stream.pump(hunt, session: session, now: now)
        }
    }

    @discardableResult func startAll(_ devices: [RadioDevice], in session: RadioSession, deadline: Date) -> Int {
        var started = 0
        for device in devices {
            let hunt = hunt(for: device)
            guard !hunt.overnight.running, hunt.startIssue(in: session) == nil else { continue }
            hunt.overnight.start(session: session, hunt: hunt, deadline: deadline)
            if hunt.overnight.running { started += 1 }
        }
        return started
    }

    func stopAll(_ reason: String) {
        for hunt in hunts.values where hunt.enabled || hunt.overnight.running { hunt.stopDiscovery(reason) }
    }
}
