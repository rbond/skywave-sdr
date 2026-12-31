import Foundation
import Combine

struct ExternalReceiverReservation: Identifiable {
    let id = UUID()
    let name: String
    let device: RadioDevice
    var usesListeningReceiver: Bool
    var frequency: UInt32?
    var activity: ExternalReceiverActivity?
    // An Activity Calendar worker owns an independent engine, so it never
    // occupies the shared spare engine or borrows the Desk audio stream.
    var independentMonitor = false
}

struct ExternalReceiverActivity: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case starting, listening, receiving, stopping, failed
        var isReceiving: Bool { self == .receiving || self == .listening }

        var label: String {
            switch self {
            case .starting: "Starting"
            case .listening: "Listening"
            case .receiving: "Receiving"
            case .stopping: "Stopping"
            case .failed: "Error"
            }
        }
    }

    var state: State
    let frequencies: [UInt32]
    var detail: String
    var sampleRate: UInt32? = nil
    var rfOverload: Bool? = nil
    var iqClipping: Bool? = nil
    var gainError: String? = nil
    var signal: ReceiverSignalPreview? = nil
    var sharesSignal = false
    var gain: ReceiverGainSettings? = nil
    var antenna: ReceiverAntenna? = nil
    var biasT: Bool? = nil
}

struct ReceiverSignalPreview: Equatable, Sendable {
    let bins: [Float]
    let frame: Int
    let sampleRate: UInt32
    // A rotating monitor's dial can be offset from the center of the sampled band.
    var centerFrequency: UInt32? = nil
}

/// Signal frames and hardware telemetry are consumed by receiver displays, not
/// by every map, inbox and the app's window/scene graph.
@MainActor final class ExternalReceiverTelemetry: ObservableObject {
    @Published private(set) var activities: [String: ExternalReceiverActivity] = [:]
    func update(_ activity: ExternalReceiverActivity, for owner: String) {
        guard activities[owner] != activity else { return }
        activities[owner] = activity
    }
    func remove(_ owner: String) {
        guard activities[owner] != nil else { return }
        activities.removeValue(forKey: owner)
    }
}

struct FMScanResult: Identifiable {
    let id: UInt32
    var margin: Float
    var pilot: Bool
    var rds: RDSInfo
    var frequency: String { String(format:"%.1f",Double(id)/1_000_000) }

    func pinnedStation(mode: ReceiverMode) -> PinnedStation {
        let name = rds.station.trimmingCharacters(in: .whitespacesAndNewlines)
        return PinnedStation(frequency: id, mode: mode, name: name.isEmpty ? mode.rawValue : name)
    }
}
struct FMScanSignal {
    // Relative prominence of the tuned channel over the lower spectrum floor.
    // This is a screening heuristic, not a calibrated SNR measurement.
    static func margin(_ bins: [Float]) -> Float {
        guard bins.count == 256 else { return 0 }
        let floor = bins.sorted()[51]
        let center = bins[124...132].sorted()[4]
        return max(0,center-floor)
    }
    static let frequencies: [UInt32] = (0..<100).map { 88_100_000 + UInt32($0)*200_000 }
}

struct ReceiverTuneRequest: Equatable { let id = UUID(); let frequency: UInt32; let mode: ReceiverMode }

enum FTReceptionPhase: Equatable {
    case idle, starting, receiving, reconnecting, stopped, failed
    var label: String {
        switch self {
        case .idle: "Ready"
        case .starting: "Starting"
        case .receiving: "Receiving"
        case .reconnecting: "Reconnecting"
        case .stopped: "Stopped"
        case .failed: "Stopped · Error"
        }
    }
}

struct SDRplayRecoveryPolicy {
    var delays: [Duration] = [.seconds(2), .seconds(5), .seconds(10)]
    var pollInterval: Duration = .milliseconds(250)
    var sampleTimeout: Double = 5
}

struct PinnedStation: Codable, Identifiable {
    static let frequencyRange: ClosedRange<UInt32> = 1_000...2_000_000_000
    struct ID: Hashable {
        let frequency: UInt32
        let mode: ReceiverMode
    }

    let frequency: UInt32
    let mode: ReceiverMode
    let name: String

    var id: ID { ID(frequency: frequency, mode: mode) }

    var frequencyMHz: String {
        let precision = frequency.isMultiple(of: 1_000) ? 3 : 6
        let value = String(format: "%.*f", precision, Double(frequency) / 1_000_000)
        return precision == 3 ? value : value.replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    }

    var frequencyLabel: String {
        if (mode == .broadcastAM || mode == .shortwaveAM) && frequency.isMultiple(of: 1_000) { return "\(frequency / 1_000) kHz" }
        return "\(frequencyMHz) MHz"
    }
}

@MainActor
final class RadioSession: ObservableObject {
    let registry: RadioRegistry
    let discoveryFleet: DiscoveryFleet
    lazy var activityMonitors = ActivityMonitorManager(session: self, preferences: preferences)
    @Published var radio: any ScanRadio
    @Published var phoneReceiverSessions: [String: PhoneReceiverSession] = [:]
    @Published var deskReceiverSessions: [String: DeskReceiverSession] = [:]
    @Published var phoneReceiverAudiences: [String: [PhoneReceiverAudience]] = [:]
    let independentRadioFactory: (@MainActor (Bool) -> any ScanRadio)?
    private let spareRadio: (any ScanRadio)?
    // ADS-B can borrow the selected Desk engine. If the Desk moves away, keep
    // that exact engine in the background role until its original task finishes.
    private var parkedAircraftRadio: (any ScanRadio)?
    private var backgroundRadio: (any ScanRadio)? { parkedAircraftRadio ?? spareRadio }
    private let preferences: UserDefaults
    private let sdrplayRecovery: SDRplayRecoveryPolicy
    private static let activeProfileKey = "ActiveLocationProfile"
    private static let deskSettingsKey = "ReceiverDeskSignalSettings"
    // Keep the original key so existing RTL-SDR Digital Modes settings still load.
    private static let ftGainSettingsKey = "DigitalModesRTLTunerGains"
    private static let wsprGainSettingsKey = "WSPRReceiverGains"
    private static let aircraftGainSettingsKey = "AircraftReceiverGains"
    private var pinDatabase: PinnedStationDatabase?
    @Published private(set) var locationProfiles: [LocationProfile] = []
    @Published private(set) var activeProfileID = LocationProfile.defaultID
    @Published private(set) var pinnedStations: [PinnedStation] = []
    @Published private(set) var pinError: String?
    @Published private(set) var deskSettings = ReceiverDeskSettings()
    // An opt-in belongs to the selected radio for this session. Never fan a
    // capture restart out to other active Desk or iPhone receiver engines.
    @Published private var wideCaptureReceivers: Set<String> = []
    var wideCaptureEnabled: Bool {
        guard let device = listeningReceiver else { return false }
        if radio.snapshot().running { return radio.wideCaptureEnabled }
        return wideCaptureReceivers.contains(device.physicalIdentity)
    }

    func setWideCaptureEnabled(_ enabled: Bool) {
        guard !listeningBusy, let device = listeningReceiver,
              !phoneOwns(device), !radio.snapshot().replaying else { return }
        if enabled { wideCaptureReceivers.insert(device.physicalIdentity) }
        else { wideCaptureReceivers.remove(device.physicalIdentity) }
        radio.setWideCaptureEnabled(enabled)
    }
    @Published private var ftGainSettings: [String: ReceiverGainSettings] = [:]
    @Published private var wsprGainSettings: [String: ReceiverGainSettings] = [:]
    @Published private var aprsGainSettings: [String: ReceiverGainSettings] = [:]
    @Published private var hfAviationGainSettings: [String: ReceiverGainSettings] = [:]
    @Published private var aircraftGainSettings: [String: ReceiverGainSettings] = [:]

    var activeProfile: LocationProfile? { locationProfiles.first { $0.id == activeProfileID } }

    init(radio: any ScanRadio = ReceiverRadio(), preferences: UserDefaults = .standard, pinDatabaseURL: URL? = nil,
         transmissionFolder: URL? = nil, channelActivityURL: URL? = nil, backgroundRadio: (any ScanRadio)? = nil,
         sdrplayRecovery: SDRplayRecoveryPolicy = SDRplayRecoveryPolicy(),
         independentRadioFactory: (@MainActor (Bool) -> any ScanRadio)? = nil,
         kenwoodBluetoothAPRS: MacKenwoodBluetoothAPRS? = nil,
         kenwoodRemoteAPRS: KenwoodRemoteAPRS? = nil, registry: RadioRegistry? = nil,
         aprsIS: MacAPRSISService? = nil, discoveryFleet: DiscoveryFleet? = nil) {
        self.registry = registry ?? RadioRegistry.using(preferences)
        self.discoveryFleet = discoveryFleet ?? .shared
        self.radio = radio
        self.independentRadioFactory = independentRadioFactory ?? (radio as? ReceiverRadio).map { source in
            { monitor in source.independentReceiver(monitorAudio: monitor) }
        }
        self.spareRadio = backgroundRadio ?? (radio as? ReceiverRadio)?.independentReceiver()
        self.preferences = preferences
        self.aprsIS = aprsIS ?? MacAPRSISService(preferences: preferences)
        let watchlist = kenwoodRemoteAPRS?.tools.watchlist ?? kenwoodBluetoothAPRS?.link.watchlist ?? APRSWatchlist(preferences: preferences)
        self.kenwoodRemoteAPRS = kenwoodRemoteAPRS ?? KenwoodRemoteAPRS(preferences: preferences, watchlist: watchlist)
        self.sdrAPRSTools = APRSLocalToolsStore(origin: .sdr,
            inbox: APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "localAPRSMessages.sdr"),
            preferences: preferences, watchlist: watchlist)
        self.kenwoodBluetoothAPRS = kenwoodBluetoothAPRS ?? MacKenwoodBluetoothAPRS(preferences: preferences, watchlist: watchlist)
        self.kenwoodRemoteAPRS.tools.savedHistory.scopeDescription = "Kenwood APRS output, USB KISS and Bluetooth share this Mac’s saved stations, trails and packets. Clearing history clears all three."
        self.kenwoodBluetoothAPRS.link.shareSavedHistory(self.kenwoodRemoteAPRS.tools.savedHistory)
        self.sdrplayRecovery = sdrplayRecovery
        if let data = preferences.data(forKey: Self.aircraftGainSettingsKey),
           let saved = try? JSONDecoder().decode([String: ReceiverGainSettings].self, from: data) {
            aircraftGainSettings = saved
        }
        if let data = preferences.data(forKey: "HFAviationReceiverGains"),
           let saved = try? JSONDecoder().decode([String: ReceiverGainSettings].self, from: data) {
            hfAviationGainSettings = saved
        }
        if let data = preferences.data(forKey: "APRSReceiverGainSettings"),
           let saved = try? JSONDecoder().decode([String: ReceiverGainSettings].self, from: data) {
            aprsGainSettings = saved
        }
        if let data = preferences.data(forKey: Self.ftGainSettingsKey),
           let saved = try? JSONDecoder().decode([String: ReceiverGainSettings].self, from: data) {
            ftGainSettings = saved
        }
        if let data = preferences.data(forKey: Self.wsprGainSettingsKey),
           let saved = try? JSONDecoder().decode([String: ReceiverGainSettings].self, from: data) {
            wsprGainSettings = saved
        }
        if let data = preferences.data(forKey: Self.deskSettingsKey),
           let saved = try? JSONDecoder().decode(ReceiverDeskSettings.self, from: data) {
            deskSettings = saved
        }
        radio.setAntenna(ReceiverAntenna(rawValue: Int32(clamping: preferences.integer(forKey: "ReceiverAntenna"))) ?? .a)
        transmissionInbox = TransmissionInbox(folder: transmissionFolder)
        channelActivity = ChannelActivityLog(url: channelActivityURL,
                                             inMemory: pinDatabaseURL != nil && channelActivityURL == nil,
                                             preferences: preferences)
        self.kenwoodRemoteAPRS.onActivity = { [weak self] activity in self?.updateUSBAPRSActivity(activity) }
        self.kenwoodBluetoothAPRS.onActivity = { [weak self] activity in
            guard let self, self.kenwoodBluetoothActivity != activity else { return }
            self.kenwoodBluetoothActivity = activity
        }
        do {
            let url = try pinDatabaseURL ?? PinnedStationDatabase.defaultURL()
            let database = try PinnedStationDatabase(url: url, legacyData: preferences.data(forKey: "PinnedStations"))
            let profiles = try database.loadProfiles()
            let savedID = Int64(preferences.integer(forKey: Self.activeProfileKey))
            let id = profiles.contains { $0.id == savedID } ? savedID : LocationProfile.defaultID
            pinnedStations = try database.load(profileID: id)
            locationProfiles = profiles
            activeProfileID = id
            pinDatabase = database
        } catch {
            pinError = "Couldn’t load pinned stations. \(error.localizedDescription)"
        }
    }

    func selectProfile(_ id: Int64) {
        guard activeBand != .pins, id != activeProfileID, let pinDatabase,
              locationProfiles.contains(where: { $0.id == id }) else { return }
        do {
            let pins = try pinDatabase.load(profileID: id)
            activateProfile(id, pins: pins)
        } catch {
            pinError = "Couldn’t load the profile. \(error.localizedDescription)"
        }
    }

    func createProfile(name: String) throws {
        guard activeBand != .pins else { throw RadioError.message("Stop scanning pins before changing profiles.") }
        guard let pinDatabase else { throw RadioError.message("The pinned stations database is unavailable.") }
        let profile = try pinDatabase.createProfile(name: validProfileName(name))
        locationProfiles.append(profile)
        activateProfile(profile.id, pins: [])
    }

    func renameProfile(_ id: Int64, to name: String) throws {
        guard let pinDatabase else { throw RadioError.message("The pinned stations database is unavailable.") }
        guard let index = locationProfiles.firstIndex(where: { $0.id == id }) else {
            throw RadioError.message("This profile is unavailable.")
        }
        let name = try validProfileName(name)
        try pinDatabase.renameProfile(id, to: name)
        locationProfiles[index] = LocationProfile(id: id, name: name)
    }

    private func validProfileName(_ name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("\0") else { throw RadioError.message("Enter a profile name.") }
        return name
    }

    private func activateProfile(_ id: Int64, pins: [PinnedStation]) {
        pinnedStations = pins
        activeProfileID = id
        preferences.set(Int(id), forKey: Self.activeProfileKey)
        pinError = nil
    }

    func isPinned(_ station: PinnedStation) -> Bool {
        pinnedStations.contains { $0.id == station.id }
    }

    func togglePin(_ station: PinnedStation) {
        guard let pinDatabase else { return }
        do {
            if isPinned(station) {
                try removePin(station.id)
            } else {
                try pinDatabase.insert(station, profileID: activeProfileID)
                pinnedStations.append(station)
            }
            pinError = nil
        } catch {
            pinError = "Couldn’t save the pin. \(error.localizedDescription)"
        }
    }

    func removePin(_ id: PinnedStation.ID) throws {
        guard let pinDatabase else { throw RadioError.message("The pinned stations database is unavailable.") }
        try pinDatabase.remove(id, profileID: activeProfileID)
        pinnedStations.removeAll { $0.id == id }
        pinError = nil
    }

    func editPin(_ id: PinnedStation.ID, name: String, frequencyMHz: String, mode: ReceiverMode) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("\0") else { throw RadioError.message("Enter a valid station name.") }
        let input = frequencyMHz.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mhz = Double(input), mhz.isFinite, (0.001...2000).contains(mhz) else {
            throw RadioError.message("Enter a frequency from 0.001 to 2000 MHz.")
        }
        let station = PinnedStation(frequency: UInt32((mhz * 1_000_000).rounded()), mode: mode, name: name)
        if let issue = mode.dialIssue(at: station.frequency) { throw RadioError.message(issue) }
        guard let index = pinnedStations.firstIndex(where: { $0.id == id }) else {
            throw RadioError.message("This station is no longer pinned.")
        }
        guard id == station.id || !isPinned(station) else {
            throw RadioError.message("A station is already pinned at this frequency and mode.")
        }
        guard let pinDatabase else { throw RadioError.message("The pinned stations database is unavailable.") }
        try pinDatabase.update(id, to: station, profileID: activeProfileID)
        pinnedStations[index] = station
        pinError = nil
    }
    @Published var volume=0.25 { didSet { radio.setAudio(volume:Float(volume),muted:muted); updateDeskAudioState() } }
    @Published var muted=false { didSet { radio.setAudio(volume:Float(volume),muted:muted); updateDeskAudioState() } }
    @Published var channelVolume = 0.25 { didSet { backgroundRadio?.setAudio(volume: Float(channelVolume), muted: channelMuted) } }
    @Published var channelMuted = false { didSet { backgroundRadio?.setAudio(volume: Float(channelVolume), muted: channelMuted) } }
    // Like Skywave Live, recall the curve for each physical receiver during
    // this session, even when it moves to a different playback engine.
    private var equalizers: [String: PlaybackEqualizer] = [:]
    func playbackEqualizer(for device: RadioDevice) -> PlaybackEqualizer {
        if let existing = equalizers[device.physicalIdentity] { return existing }
        let equalizer = PlaybackEqualizer()
        equalizers[device.physicalIdentity] = equalizer
        return equalizer
    }
    @Published private var primaryScanning = false
    private struct ConcurrentReception {
        let band: ScanBand
        let receiver: RadioDevice
        let usesSpareReceiver: Bool
    }
    @Published private var concurrentReception: ConcurrentReception?
    private var concurrentTask: Task<Void, Never>?
    // Only opening the Desk can reclaim playback after it closes. Finishing
    // an unrelated decoder must not turn a phone-only stream back into Mac audio.
    private var restoreDeskPlayback = true
    var keepsDeskPlayback: Bool { restoreDeskPlayback }
    @Published private(set) var backgroundScanReceiver: RadioDevice?
    /// Legacy scans need a shared engine. A dedicated monitor on a different SDR
    /// leaves both shared engines free. Explicit assignments still check ownership.
    var scanning: Bool {
        primaryScanning || concurrentReception != nil ||
            externalReceiverLeases.contains { !$0.independentMonitor || $0.device.id == selectedDevice }
    }
    var assignedReceiver: RadioDevice? {
        primaryScanning ? backgroundScanReceiver ?? listeningReceiver : concurrentReception?.receiver ?? externalReceiverDevice
    }
    var listeningBusy: Bool {
        (primaryScanning && backgroundScanReceiver == nil) || concurrentReception?.usesSpareReceiver == false ||
            externalReceiverUsesListeningReceiver
    }
    @Published var activeBand: ScanBand?
    lazy var digitalReception = DigitalReceptionService(session: self)
    var receiverActivities: [ScanBand] { [activeBand, concurrentReception?.band].compactMap { $0 } }

    // Status from the Local APRS Map's independent USB input. Keep it outside the
    // SDR activities so displaying a Kenwood/TNC never changes receiver allocation.
    @Published private(set) var usbAPRSActivity: APRSSerialActivity?
    let kenwoodRemoteAPRS: KenwoodRemoteAPRS
    let sdrAPRSTools: APRSLocalToolsStore
    let aprsIS: MacAPRSISService
    private var localAPRSRun: UUID?
    let kenwoodBluetoothAPRS: MacKenwoodBluetoothAPRS
    @Published private(set) var kenwoodBluetoothActivity: MacKenwoodBluetoothActivity?
    func updateUSBAPRSActivity(_ activity: APRSSerialActivity?) {
        if usbAPRSActivity != activity { usbAPRSActivity = activity }
    }
    let kenwoodDigitalSignal = KenwoodDigitalSignal()
    // The Mac window owns this session. Phones only subscribe to its existing
    // speaker samples and never acquire or retune another Kenwood connection.
    weak var dstarListening: DStarListeningModel?
    @Published private(set) var kenwoodDigitalActivities: [KenwoodDigitalActivity] = []
    func updateKenwoodDigitalActivity(_ activity: KenwoodDigitalActivity) {
        if let index = kenwoodDigitalActivities.firstIndex(where: { $0.id == activity.id }) {
            if kenwoodDigitalActivities[index] != activity { kenwoodDigitalActivities[index] = activity }
        } else { kenwoodDigitalActivities.append(activity) }
    }
    func removeKenwoodDigitalActivity(_ id: UUID) {
        kenwoodDigitalActivities.removeAll { $0.id == id }
    }

    var noaaWeatherChannelID: Int? {
        for case .noaaWeather(let channel) in receiverActivities { return channel }
        return nil
    }
    @Published var amResults: [FMScanResult] = []
    @Published var amStatus = "Ready · US AM band: 540–1700 kHz, 10 kHz steps"
    @Published var amProgress = 0.0
    @Published var scanStatus = "Ready · US FM band: 88.1–107.9 MHz, 200 kHz steps"
    @Published var progress = 0.0
    @Published var results: [FMScanResult] = []
    @Published private(set) var selectedDevice: UInt32 = 0
    @Published private(set) var availableReceivers: [RadioDevice] = []
    private var pendingReceiverDiscovery: [UUID: RadioDevice] = [:]
    private var hasSelectedReceiver = false
    private var selectedReceiverIdentity: RadioDevice?

    var selectedAntenna: ReceiverAntenna {
        ReceiverAntenna(rawValue: Int32(clamping: preferences.integer(forKey: "ReceiverAntenna"))) ?? .a
    }

    func selectAntenna(_ antenna: ReceiverAntenna) {
        guard !scanning, !radio.snapshot().running else { return }
        preferences.set(Int(antenna.rawValue), forKey: "ReceiverAntenna")
        radio.setAntenna(antenna)
        if let device = listeningReceiver { deskSession(for: device)?.antenna = antenna }
        objectWillChange.send()
    }

    /// Discovery may omit a busy receiver. Its owner still identifies the physical device.
    private func includingActiveReceivers(_ detected: [RadioDevice]) -> [RadioDevice] {
        var devices = detected
        var active = externalReceiverReservations.map(\.device)
        active += phoneReceiverSessions.values.map(\.device)
        active += deskReceiverSessions.values.filter { $0.radio.snapshot().running }.map(\.device)
        if !phoneReceiverSessions.isEmpty, let selectedReceiverIdentity { active.append(selectedReceiverIdentity) }
        if let backgroundScanReceiver, primaryScanning { active.append(backgroundScanReceiver) }
        if let concurrentReception { active.append(concurrentReception.receiver) }
        if (primaryScanning && backgroundScanReceiver == nil) || radio.snapshot().running,
           let selectedReceiverIdentity { active.append(selectedReceiverIdentity) }
        active += pendingReceiverDiscovery.values
        for device in active where !devices.contains(where: { $0.id == device.id }) { devices.append(device) }
        return devices.sorted { $0.id < $1.id }
    }

    var receiverDevices: [RadioDevice] { includingActiveReceivers(radio.snapshot().devices) }

    var listeningReceiver: RadioDevice? {
        let devices = receiverDevices
        if let selected = devices.first(where: { $0.id == selectedDevice }) { return selected }
        // Engine roles must remain stable even when the selected receiver is temporarily
        // absent and only the spare engine is receiving. Never reassign that spare to the desk.
        if scanning || radio.snapshot().running { return selectedReceiverIdentity }
        return devices.first
    }

    var deskGain: ReceiverGainSettings {
        guard let receiver = listeningReceiver else { return ReceiverGainSettings() }
        return gainSettings(for: receiver)
    }

    func gainSettings(for receiver: RadioDevice) -> ReceiverGainSettings {
        let gain = deskSettings.gainByReceiver[receiver.identity] ?? ReceiverGainSettings()
        return gain.valid ? gain : ReceiverGainSettings()
    }

    func setDeskGain(_ gain: ReceiverGainSettings) {
        guard !listeningBusy, let receiver = listeningReceiver else { return }
        setGainSettings(gain, for: receiver)
    }

    func setGainSettings(_ gain: ReceiverGainSettings, for receiver: RadioDevice) {
        guard gain.valid else { return }
        deskSettings.gainByReceiver[receiver.identity] = gain
        saveDeskSettings()
        applyDeskSettings()
    }

    func deskBandwidth(for mode: ReceiverMode) -> Int? {
        guard let range = mode.deskFilterRange,
              let value = deskSettings.bandwidthByMode[mode.rawValue], range.contains(value) else { return nil }
        return value
    }

    func setDeskBandwidth(_ bandwidth: Int?, for mode: ReceiverMode) {
        guard !listeningBusy, let range = mode.deskFilterRange,
              bandwidth.map(range.contains) ?? true else { return }
        deskSettings.bandwidthByMode[mode.rawValue] = bandwidth
        saveDeskSettings()
        applyDeskSettings()
    }

    func deskStep(for mode: ReceiverMode) -> Int {
        if let step = deskSettings.stepByMode[mode.rawValue], mode.deskSteps.contains(step) { return step }
        return mode.defaultDeskStep
    }

    func setDeskStep(_ step: Int, for mode: ReceiverMode) {
        guard mode.deskSteps.contains(step) else { return }
        deskSettings.stepByMode[mode.rawValue] = step
        saveDeskSettings()
    }

    private func saveDeskSettings() {
        if let data = try? JSONEncoder().encode(deskSettings) { preferences.set(data, forKey: Self.deskSettingsKey) }
    }

    func listeningSquelch(for device: RadioDevice?) -> [String: ReceiverSquelchSettings] {
        device.flatMap { deskSettings.squelchByReceiver[$0.identity] } ?? [:]
    }

    func squelchSettings(for device: RadioDevice, mode: ReceiverMode) -> ReceiverSquelchSettings {
        listeningSquelch(for: device)[mode.rawValue] ?? ReceiverSquelchSettings()
    }

    func setSquelchSettings(_ settings: ReceiverSquelchSettings, for device: RadioDevice, mode: ReceiverMode) {
        guard mode.supportsListeningFilters, settings.valid else { return }
        var modes = listeningSquelch(for: device)
        // The channel browsers and the desk have always shared one two-way FM setting.
        for key in ReceiverMode.allCases where key == mode || (mode.isPersonalFM && key.isPersonalFM) {
            modes[key.rawValue] = settings
        }
        deskSettings.squelchByReceiver[device.identity] = modes
        saveDeskSettings()
        applyDeskSettings()
    }

    func applyDeskSettings() {
        if !radio.snapshot().running, !listeningBusy {
            radio.setWideCaptureEnabled(wideCaptureEnabled)
        }
        let bandwidths = Dictionary(uniqueKeysWithValues: ReceiverMode.allCases.compactMap { mode in
            deskBandwidth(for: mode).map { (mode.rawValue, $0) }
        })
        radio.setDeskControls(gain: deskGain, bandwidths: bandwidths)
        radio.setSignalControls(deskSignalSettings)
        radio.setPlaybackEqualizer(listeningReceiver.map { playbackEqualizer(for: $0).controls })
        radio.setListeningSquelch(listeningSquelch(for: listeningReceiver))
        if let spare = receiverActivities.first(where: { usesSpareReceiver(for: $0) }) {
            backgroundRadio?.setListeningSquelch(listeningSquelch(for: assignedReceiver(for: spare)))
        }
        // Other receivers can keep playing while the desk selects a different radio.
        for route in deskReceiverSessions.values where !route.isUsing(radio) {
            route.radio.setDeskControls(gain: deskSettings.gainByReceiver[route.device.identity] ?? ReceiverGainSettings(), bandwidths: bandwidths)
            route.radio.setSignalControls(signalSettings(for: route.device))
            route.radio.setListeningSquelch(listeningSquelch(for: route.device))
        }
        for route in phoneReceiverSessions.values where !route.isUsing(radio) {
            route.radio.setDeskControls(gain: deskSettings.gainByReceiver[route.device.identity] ?? ReceiverGainSettings(), bandwidths: bandwidths)
            route.radio.setSignalControls(signalSettings(for: route.device))
            route.radio.setListeningSquelch(listeningSquelch(for: route.device))
        }
    }

    var deskSignalSettings: ReceiverSignalSettings {
        listeningReceiver.map { signalSettings(for: $0) } ?? ReceiverSignalSettings()
    }
    func signalSettings(for receiver: RadioDevice) -> ReceiverSignalSettings {
        let settings = deskSettings.signalByReceiver[receiver.identity] ?? ReceiverSignalSettings()
        return settings.valid ? settings : ReceiverSignalSettings()
    }
    func setDeskSignalSettings(_ settings: ReceiverSignalSettings) {
        guard !listeningBusy, let receiver = listeningReceiver else { return }
        setSignalSettings(settings, for: receiver)
    }
    func setSignalSettings(_ settings: ReceiverSignalSettings, for receiver: RadioDevice) {
        guard settings.valid else { return }
        deskSettings.signalByReceiver[receiver.identity] = settings
        saveDeskSettings(); applyDeskSettings()
    }
    func setRemoteChannelBandwidth(_ bandwidth: Int?, for mode: ReceiverMode) {
        guard let range = mode.deskFilterRange, bandwidth.map(range.contains) ?? true else { return }
        deskSettings.bandwidthByMode[mode.rawValue] = bandwidth
        saveDeskSettings(); applyDeskSettings()
    }

    func receptionIssue(_ frequency: UInt32, mode: ReceiverMode, receiver: RadioDevice? = nil,
                        antenna: ReceiverAntenna? = nil) -> String? {
        if let issue = mode.dialIssue(at: frequency) { return issue }
        guard let device = receiver ?? listeningReceiver else { return nil }
        guard device.family.frequencyRange.contains(frequency),
              device.family.frequencyRange.contains(frequency + mode.tunerOffset) else {
            return "\(device.name) cannot tune this frequency in \(mode.rawValue) mode."
        }
        if device.family == .sdrplay, (antenna ?? selectedAntenna) == .highZ, frequency + mode.tunerOffset > 30_000_000 {
            if mode == .shortwaveAM {
                return "Shortwave AM tunes up to 29.872 MHz on High-Z. Choose Antenna A or B to tune higher."
            }
            return "Choose Antenna A or B for frequencies above 30 MHz."
        }
        return nil
    }

    func receiverForService(_ requestedID: UInt32?, compatible: (RadioDevice) -> Bool = { _ in true }) -> RadioDevice? {
        let listeningID = listeningReceiver?.id
        let candidates = receiverDevices.filter { device in
            !phoneOwns(device) && !(device.id != listeningID && deskOwnsPlayback(device))
                && !hasActivityMonitor(device)
                && (device.id == listeningID || backgroundRadio != nil) && compatible(device)
        }
        if let requestedID { return candidates.first { $0.id == requestedID } }
        return candidates.first { $0.id != listeningID } ?? candidates.first
    }

    private func serviceRadio(_ device: RadioDevice) -> (any ScanRadio)? {
        guard device.id != listeningReceiver?.id, let backgroundRadio else { return nil }
        backgroundRadio.setAntenna(selectedAntenna)
        return backgroundRadio
    }

    func receiverForTuning(_ frequency: UInt32, mode: ReceiverMode, requestedID: UInt32?,
                           antenna: ReceiverAntenna? = nil) -> RadioDevice? {
        receiverForService(requestedID) { receptionIssue(frequency, mode: mode, receiver: $0, antenna: antenna) == nil }
    }

    func snapshot(for band: ScanBand) -> RadioSnapshot {
        var snapshot = (usesSpareReceiver(for: band) ? backgroundRadio : nil)?.snapshot() ?? radio.snapshot()
        if band == .ftDigital, ftReceptionPhase != .receiving {
            snapshot.spectrum = []; snapshot.activitySpectrum = []
            snapshot.status = ftReceiverStatus
        }
        return snapshot
    }

    /// Read the stream already assigned to this physical receiver without changing tuner ownership.
    func snapshot(forReceiver id: UInt32) -> RadioSnapshot? {
        if let route = phoneReceiverSessions.values.first(where: { $0.device.id == id }) { return route.radio.snapshot() }
        if let route = deskReceiverSessions.values.first(where: { $0.device.id == id }), deskOwnsPlayback(route.device) { return route.radio.snapshot() }
        guard availableReceivers.contains(where: { $0.id == id }),
              !externalReceiverReservations.contains(where: { $0.device.id == id }) else { return nil }
        if let band = receiverActivities.first(where: { assignedReceiver(for: $0)?.id == id }) { return snapshot(for: band) }
        if listeningReceiver?.id == id { return radio.snapshot() }
        if let snapshot = backgroundRadio?.snapshot(), snapshot.deskGainDevice == id { return snapshot }
        return nil
    }

    /// Resolve a physical receiver's current live tuning without opening it,
    /// borrowing it from a decoder, or waking a saved Desk playback route.
    func liveReceiver(for device: RadioDevice) -> ActivityMonitorManager.LiveVisit? {
        let key = device.physicalIdentity
        if let lease = externalReceiverReservations.first(where: { $0.device.physicalIdentity == key }) {
            guard lease.independentMonitor, lease.device.id == device.id else { return nil }
            return activityMonitors.liveVisits[key]
        }
        let source: (any ScanRadio)?
        if let band = receiverActivities.first(where: { assignedReceiver(for: $0)?.physicalIdentity == key }) {
            guard case .channel = band else { return nil }
            source = usesSpareReceiver(for: band) ? backgroundRadio : radio
        } else if let route = phoneSession(for: device) {
            guard !route.closing, !route.owners.isEmpty else { return nil }
            source = route.radio
        } else if keepsDeskPlayback, let route = deskSession(for: device), route.requestedPlayback, !route.closing {
            source = route.radio
        } else {
            guard keepsDeskPlayback, !listeningBusy, listeningReceiver?.physicalIdentity == key else { return nil }
            source = radio
        }
        guard let receiver = source as? ReceiverRadio else { return nil }
        return .init(radio: receiver, range: nil, epoch: nil, monitor: nil)
    }

    func usesSpareReceiver(for band: ScanBand) -> Bool {
        if let concurrentReception, concurrentReception.band == band { return concurrentReception.usesSpareReceiver }
        return activeBand == band && backgroundScanReceiver != nil
    }

    func assignedReceiver(for band: ScanBand) -> RadioDevice? {
        if let concurrentReception, concurrentReception.band == band { return concurrentReception.receiver }
        return activeBand == band ? assignedReceiver : nil
    }

    func receiverForDigitalReception(_ band: ScanBand, frequency: UInt32, mode: ReceiverMode,
                                     requestedID: UInt32?, antenna: ReceiverAntenna? = nil) -> RadioDevice? {
        guard canScheduleDigitalReception(band) else { return nil }
        return receiverForAvailableService(requestedID) { receptionIssue(frequency, mode: mode, receiver: $0, antenna: antenna) == nil }
    }

    private func receiverForAvailableService(_ requestedID: UInt32?, compatible: (RadioDevice) -> Bool) -> RadioDevice? {
        let deskID = listeningReceiver?.id
        return receiverForService(requestedID) { device in
            let usesSpareReceiver = device.id != deskID
            if primaryScanning, usesSpareReceiver == (backgroundScanReceiver != nil) || device.id == assignedReceiver?.id {
                return false
            }
            if let concurrentReception,
               usesSpareReceiver == concurrentReception.usesSpareReceiver || device.id == concurrentReception.receiver.id {
                return false
            }
            if externalReceiverReservations.contains(where: {
                (!$0.independentMonitor && usesSpareReceiver != $0.usesListeningReceiver) || device.id == $0.device.id
            }) { return false }
            return compatible(device)
        }
    }

    private func canScheduleDigitalReception(_ band: ScanBand) -> Bool {
        guard band.supportsIndependentReception else { return false }
        if primaryScanning && activeBand == nil { return false }
        return receiverActivities.allSatisfy { band.canListenAlongside($0) }
    }

    @Published private(set) var receiverRequestError: String?
    func clearReceiverRequestError() { receiverRequestError = nil }

    /// Inventory discovery does not tune, start or stop any receiver. It can
    /// run while another physical receiver continues its existing activity.
    func refreshReceiverDiscovery() {
        radio.discover()
    }

    private func rediscoverReleasedReceiver(_ device: RadioDevice) {
        // Discovery on the current Desk engine may have omitted a busy SDR.
        // Keep it selectable (without reserving it) until a fresh result can
        // confirm that it is still attached. Never wait on the Desk's stream.
        let request = UUID()
        pendingReceiverDiscovery[request] = device
        let desk = radio
        desk.discover()
        Task { [weak self] in
            await desk.waitUntilDiscoveryFinished()
            guard let self else { return }
            pendingReceiverDiscovery[request] = nil
            updateReceiverSelection(radio.snapshot().devices)
        }
    }

    func updateReceiverSelection(_ devices: [RadioDevice]) {
        let devices = includingActiveReceivers(devices)
        let inventoryChanged = availableReceivers != devices
        if inventoryChanged { for device in devices { _ = try? device.register(in: registry) } }
        if inventoryChanged { availableReceivers = devices }
        if let selected = devices.first(where: { $0.id == selectedDevice }) { selectedReceiverIdentity = selected }
        guard !scanning, !radio.snapshot().running,
              let first = devices.first(where: { !hasActivityMonitor($0) }) else { return }
        let previousSelection = selectedDevice
        if !hasSelectedReceiver, let preferred = preferences.string(forKey: "ListeningReceiver"),
           let device = devices.first(where: { $0.identity == preferred && !hasActivityMonitor($0) }) {
            selectedDevice = device.id
        } else if !devices.contains(where: { $0.id == selectedDevice }) {
            selectedDevice = first.id
        }
        selectedReceiverIdentity = devices.first { $0.id == selectedDevice }
        if !hasSelectedReceiver || inventoryChanged || previousSelection != selectedDevice { applyDeskSettings() }
        hasSelectedReceiver = true
    }

    func selectReceiver(_ id: UInt32) {
        if scanning || !externalReceiverLeases.isEmpty || !deskReceiverSessions.isEmpty { _ = selectDeskReceiver(id); return }
        guard let device = receiverDevices.first(where: { $0.id == id }), prepareDeskSelection(device) else { return }
        selectedDevice = id
        selectedReceiverIdentity = device
        hasSelectedReceiver = true
        clearReceiverRequestError()
        preferences.set(device.identity, forKey: "ListeningReceiver")
        applyDeskSettings()
    }

    /// The picker may inspect any busy receiver. Only an unreserved receiver
    /// can become the editable Desk, and a live service must keep its engine.
    func deskSelectionIssue(_ device: RadioDevice) -> String? {
        if let owner = externalReceiverReservations.first(where: { $0.device.physicalIdentity == device.physicalIdentity }) {
            return "This receiver is in use by \(owner.name)."
        }
        if receiverActivities.contains(where: { assignedReceiver(for: $0)?.physicalIdentity == device.physicalIdentity }) {
            return "This receiver is assigned to a scan or decoder."
        }
        if phoneSession(for: device)?.closing == true || deskSession(for: device)?.closing == true {
            return "Waiting for the previous session on this receiver to close."
        }
        // The aircraft task captures its own radio and tuning at start. Other
        // foreground scans can still depend on the Desk's current radio.
        if externalReceiverLeases.contains(where: { !$0.independentMonitor }) ||
            ((primaryScanning || concurrentReception != nil) && receiverActivities != [.aircraft]) {
            return "The current receiver assignment must finish before the Desk can switch."
        }
        if device.id != selectedDevice, deskSession(for: device) == nil, phoneSession(for: device) == nil,
           independentRadioFactory == nil, listeningBusy || radio.snapshot().running || phoneSharesDesk {
            return "Independent receiver routing is unavailable."
        }
        return nil
    }

    @discardableResult func selectDeskReceiver(_ id: UInt32) -> Bool {
        guard let device = receiverDevices.first(where: { $0.id == id }),
              deskSelectionIssue(device) == nil else { return false }
        if id == selectedDevice { return true }
        let target = deskSession(for: device)
        let engine: any ScanRadio
        if let phone = phoneSession(for: device) { engine = phone.radio }
        else if let target, target.device.id == id { engine = target.radio }
        else if listeningBusy || radio.snapshot().running || phoneSharesDesk ||
                    deskReceiverSessions.values.contains(where: { $0.isUsing(radio) }) {
            guard let factory = independentRadioFactory else { return false }
            engine = factory(true)
        } else { engine = radio }
        if listeningBusy && foregroundExternalReceiver?.independentMonitor != true {
            // Resolve the destination first. Even during startup (before the
            // first sample), never reuse the engine reserved for 1090 MHz.
            guard let current = assignedReceiver(for: .aircraft),
                  (engine as AnyObject) !== (radio as AnyObject) else { return false }
            parkedAircraftRadio = radio
            if activeBand == .aircraft {
                backgroundScanReceiver = current
            } else {
                concurrentReception = ConcurrentReception(band: .aircraft, receiver: current, usesSpareReceiver: true)
            }
        } else if let current = listeningReceiver, radio.snapshot().running {
            if !phoneSharesDesk || deskSession(for: current) != nil {
                deskReceiverSessions[current.physicalIdentity] = DeskReceiverSession(device: current, radio: radio, volume: volume, muted: muted, antenna: selectedAntenna)
            } else {
                radio.setAudio(volume: 0, muted: true); radio.setMonitoringAudio(false)
            }
        }
        let antenna = target?.antenna ?? phoneSession(for: device)?.antenna ?? selectedAntenna
        let nextVolume = target?.volume ?? 0.25, nextMuted = target?.muted ?? false
        preferences.set(Int(antenna.rawValue), forKey: "ReceiverAntenna")
        radio = engine
        selectedDevice = id; selectedReceiverIdentity = device; hasSelectedReceiver = true
        volume = nextVolume; muted = nextMuted
        clearReceiverRequestError(); preferences.set(device.identity, forKey: "ListeningReceiver")
        radio.setMonitoringAudio(true); radio.setAudio(volume: Float(volume), muted: muted)
        if !radio.snapshot().running { radio.setAntenna(antenna) }
        radio.discover(); applyDeskSettings()
        SkywaveLog.event(.receiver, "Receiver Desk selected an independent \(device.family) tuning/playback engine.")
        return true
    }
    @Published var tuneRequest: ReceiverTuneRequest?
    @Published var weatherSearchStatus = "Ready to search the US FM band for weather images."
    @Published var weatherSearchProgress = 0.0
    @Published var weatherPreset: UInt32? = {
        let value=UserDefaults.standard.integer(forKey:"HDWeatherStation")
        return (88_100_000...107_900_000).contains(value) ? UInt32(value):nil
    }()
    private var task: Task<Void,Never>?
    let externalReceiverTelemetry = ExternalReceiverTelemetry()
    let monitorListening = MonitorListening()
    @Published var monitorDeskRequest: UUID?
    @Published private var externalReceiverLeases: [ExternalReceiverReservation] = []
    private var physicalExternalLeases: [String: UUID] = [:]
    var externalReceiverReservations: [ExternalReceiverReservation] {
        externalReceiverLeases.map { lease in
            var current = lease
            if lease.independentMonitor { current.usesListeningReceiver = lease.device.id == selectedDevice }
            current.activity = externalReceiverTelemetry.activities[lease.name] ?? lease.activity
            return current
        }
    }
    // Foreground summaries keep the desk readout tied to its own receiver.
    var foregroundExternalReceiver: ExternalReceiverReservation? {
        externalReceiverReservations.first { $0.usesListeningReceiver }
    }
    private var preferredExternalReceiver: ExternalReceiverReservation? {
        foregroundExternalReceiver ?? externalReceiverReservations.first(where: { !$0.independentMonitor })
            ?? externalReceiverReservations.first
    }
    var externalReceiverName: String? { preferredExternalReceiver?.name }
    var externalReceiverDevice: RadioDevice? { preferredExternalReceiver?.device }
    var externalReceiverFrequency: UInt32? { preferredExternalReceiver?.frequency }
    var externalReceiverActivity: ExternalReceiverActivity? { preferredExternalReceiver?.activity }
    var externalReceiverUsesListeningReceiver: Bool { foregroundExternalReceiver != nil }
    private var externalReceiverRestores: [String: () -> Void] = [:]

    func externalReservation(for name: String) -> ExternalReceiverReservation? {
        externalReceiverReservations.first { $0.name == name }
    }

    func externalReceiver(for name: String) -> RadioDevice? { externalReservation(for: name)?.device }

    private func hasActivityMonitor(_ device: RadioDevice) -> Bool {
        externalReceiverLeases.contains { $0.independentMonitor && $0.device.physicalIdentity == device.physicalIdentity }
    }

    /// Reserve a physical receiver in the same session inventory used by
    /// Remote and Desk. ReceiverRadio.start opens its own exclusive registry
    /// lease through USBReceivers, so never acquire a competing parent lease.
    func reserveActivityMonitor(_ name: String, on device: RadioDevice) -> Bool {
        // A saved plan may be the first consumer of the initial USB inventory.
        if !hasSelectedReceiver { updateReceiverSelection(radio.snapshot().devices) }
        guard externalReservation(for: name) == nil, phoneReceiverIssue(device) == nil,
              !phoneOwns(device), !deskOwnsPlayback(device),
              deskSession(for: device)?.radio.snapshot().running != true,
              device.id != listeningReceiver?.id || !radio.snapshot().running,
              receiverDevices.contains(device) else { return false }
        externalReceiverLeases.append(.init(name: name, device: device,
            usesListeningReceiver: device.id == selectedDevice, independentMonitor: true))
        return true
    }

    func releaseActivityMonitor(_ name: String) {
        externalReceiverTelemetry.remove(name)
        externalReceiverLeases.removeAll { $0.independentMonitor && $0.name == name }
        refreshReceiverDiscovery()
    }

    func rtlDeviceIndex(for device: RadioDevice) throws -> UInt32 {
        guard device.family == .rtlSDR, let radio = radio as? ReceiverRadio else {
            throw RadioError.message("This receiver does not provide an RTL-SDR device index.")
        }
        return try radio.rtlDeviceIndex(for: device.id)
    }

    func receiverForExternalReception(_ name: String, requestedID: UInt32?,
                                      compatible: (RadioDevice) -> Bool = { _ in true }) -> RadioDevice? {
        guard externalReservation(for: name) == nil,
              !primaryScanning || activeBand?.supportsIndependentReception == true,
              receiverActivities.allSatisfy(\.supportsIndependentReception) else { return nil }
        return receiverForAvailableService(requestedID, compatible: compatible)
    }

    func releaseForExternalReceiver(_ name: String, receiverID: UInt32? = nil,
                                    frequency: UInt32? = nil,
                                    compatible: (RadioDevice) -> Bool = { _ in true }) async -> Bool {
        guard !Task.isCancelled, let device = receiverForExternalReception(name, requestedID: receiverID,
                                                                          compatible: compatible) else { return false }
        let saved = radio.settings()
        let foreground = device.id == listeningReceiver?.id
        externalReceiverLeases.append(.init(name: name, device: device,
                                                  usesListeningReceiver: foreground, frequency: frequency))
        externalReceiverRestores[name] = { [radio] in
            guard foreground, saved.running else { return }
            radio.tune(saved.frequency, mode: saved.mode)
            radio.selectHDProgram(saved.program)
            radio.start(device: device.id, frequency: saved.frequency)
        }
        if foreground && saved.running {
            radio.stop()
            await radio.waitUntilStopped()
        }
        if Task.isCancelled {
            restoreAfterExternalReceiver(name)
            return false
        }
        do {
            _ = try device.register(in: registry)
            let lease = try registry.acquire(endpointID: device.connectionEndpoint.id,
                driver: device.family == .sdrplay ? .sdrplay : .rtlSDR, access: .exclusive)
            physicalExternalLeases[name] = lease
            (radio as? ReceiverRadio)?.setExternalLease(lease, for: device.id)
            (backgroundRadio as? ReceiverRadio)?.setExternalLease(lease, for: device.id)
        } catch {
            restoreAfterExternalReceiver(name)
            return false
        }
        let path = foreground ? "listening receiver" : "spare receiver"
        SkywaveLog.event(.decoder, "\(name) acquired the \(device.family) \(path).")
        return true
    }

    func updateExternalReceiverFrequency(_ frequency: UInt32, for name: String) {
        guard let index = externalReceiverLeases.firstIndex(where: { $0.name == name }),
              externalReceiverLeases[index].frequency != frequency else { return }
        externalReceiverLeases[index].frequency = frequency
    }

    func updateExternalReceiverActivity(_ activity: ExternalReceiverActivity, for name: String) {
        guard let index = externalReceiverLeases.firstIndex(where: { $0.name == name }) else { return }
        externalReceiverTelemetry.update(activity, for: name)
        // Start/receive/failure/stop transitions still update availability and
        // summaries everywhere. New FFT frames don't invalidate unrelated windows.
        if externalReceiverLeases[index].activity?.state != activity.state {
            var summary = activity; summary.signal = nil
            externalReceiverLeases[index].activity = summary
        }
    }

    func restoreAfterExternalReceiver(_ name: String) {
        guard let restore = externalReceiverRestores.removeValue(forKey: name) else { return }
        if let device = externalReceiverLeases.first(where: { $0.name == name })?.device {
            (radio as? ReceiverRadio)?.setExternalLease(nil, for: device.id)
            (backgroundRadio as? ReceiverRadio)?.setExternalLease(nil, for: device.id)
        }
        registry.release(physicalExternalLeases.removeValue(forKey: name))
        let shouldRestore = restoreDeskPlayback
        externalReceiverTelemetry.remove(name)
        externalReceiverLeases.removeAll { $0.name == name }
        SkywaveLog.event(.decoder, "\(name) released its receiver.")
        if shouldRestore { restore() }
        // Busy SDRplay devices can be omitted by the driver during a helper's
        // capture. Once its native handle is closed, replace that stale list
        // even when another receiver is still listening.
        refreshReceiverDiscovery()
    }

    /// Compatibility for callers with a single reservation. Never release an arbitrary owner.
    func restoreAfterExternalReceiver() {
        guard externalReceiverRestores.count == 1, let name = externalReceiverRestores.keys.first else { return }
        restoreAfterExternalReceiver(name)
    }

    @Published private(set) var wsprReceiverStatus = "Choose an amateur band and start listening."
    @Published private(set) var ftReceiverStatus = "Choose a mode and band, then start listening."
    @Published private(set) var ftReceptionPhase = FTReceptionPhase.idle
    @Published private(set) var noaaWeatherStatus = ""
    @Published private(set) var aviationWeatherStatus = "Choose an airport weather broadcast."
    @Published private(set) var hfAviationStatus = "Choose a region and HF channel, then Tune."
    @Published private(set) var navtexReceiverStatus = "Start listening for NAVTEX broadcasts on 518 kHz."
    @Published private(set) var aisStatus = "Start tracking to listen on both AIS channels."
    @Published private(set) var aprsStatus = "Start listening for APRS packets on 144.390 MHz."
    @Published private(set) var weatherFaxStatus = "Start listening for a shortwave chart."
    @Published private(set) var rttyStatus = "Choose a band and start listening."
    @Published private(set) var meshtasticStatus = "Choose a frequency and start monitoring."

    func startMeshtasticMonitor(frequency: UInt32, receiverID: UInt32?, antenna: ReceiverAntenna) {
        _ = startDigitalReception(.meshtastic, frequency: frequency, mode: .amateurFM, status: \.meshtasticStatus,
                                  receiving: "Monitoring RF activity around the selected frequency.",
                                  receiverID: receiverID, antenna: antenna)
    }

    func stopMeshtasticMonitor() {
        stopReception(.meshtastic)
    }

    func startAPRSListening(receiverID: UInt32? = nil, antenna: ReceiverAntenna? = nil,
                            onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        startDigitalReception(.aprs, frequency: APRSDecoder.frequency, mode: .amateurFM, status: \.aprsStatus,
                              receiving: "Listening for APRS packets on 144.390 MHz.", receiverID: receiverID,
                              antenna: antenna, onAudio: onAudio)
    }

    /// SDR packets have no transmit path, even while an independent USB KISS
    /// radio is connected. Late decoder callbacks belong to one reception run.
    func startLocalSDRAPRS(receiverID: UInt32? = nil, antenna: ReceiverAntenna? = nil) -> Bool {
        guard !sdrAPRSTools.isReceiving else { return false }
        let token = UUID()
        let decoder = APRSDecoder { [weak self] decoded in
            Task { @MainActor [weak self] in
                guard let self, self.localAPRSRun == token, self.sdrAPRSTools.isReceiving,
                      self.receiverActivities.contains(.aprs) else { return }
                let packet = decoded.received(on: .init(kind: .sdr))
                self.sdrAPRSTools.receive(packet)
                self.sdrAPRSTools.inbox.receive(packet,
                    localCallsign: self.preferences.string(forKey: "aprsStationCallsign") ?? "",
                    path: "", acknowledge: false, send: nil)
            }
        }
        guard startAPRSListening(receiverID: receiverID, antenna: antenna,
            onAudio: { samples, time in decoder.append(samples, endingAt: time) }) else { return false }
        localAPRSRun = token; sdrAPRSTools.beginSession()
        return true
    }

    func stopAPRSListening() {
        localAPRSRun = nil
        sdrAPRSTools.endSession()
        stopReception(.aprs)
    }

    func aprsGain(for receiver: RadioDevice) -> ReceiverGainSettings {
        aprsGainSettings[receiver.identity] ?? ReceiverGainSettings()
    }

    func setAPRSGain(_ gain: ReceiverGainSettings, for receiver: RadioDevice) {
        aprsGainSettings[receiver.identity] = gain
        if let data = try? JSONEncoder().encode(aprsGainSettings) { preferences.set(data, forKey: "APRSReceiverGainSettings") }
        if assignedReceiver(for: .aprs)?.id == receiver.id {
            let radio = usesSpareReceiver(for: .aprs) ? backgroundRadio : self.radio
            radio?.setServiceGain(gain)
        }
    }

    func startWeatherFax(frequency: UInt32, receiverID: UInt32? = nil, onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        startDigitalReception(.weatherFax, frequency: frequency, mode: .amateurUSB, status: \.weatherFaxStatus,
                              receiving: "Listening for a chart’s phasing signal.", receiverID: receiverID, onAudio: onAudio)
    }

    func stopWeatherFax() {
        stopReception(.weatherFax)
    }

    func startRTTY(frequency: UInt32, receiverID: UInt32?, antenna: ReceiverAntenna,
                   onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        startDigitalReception(.rtty, frequency: frequency, mode: .amateurUSB, status: \.rttyStatus,
                              receiving: "Listening for RTTY. Decoded text appears below.",
                              receiverID: receiverID, antenna: antenna, onAudio: onAudio)
    }

    func stopRTTY() {
        stopReception(.rtty)
    }

    // Only the active standalone WSPR session contributes live spots. Its
    // imported recordings and archived reports are never station sources.
    private(set) var liveWSPRDecodes: [FTDecode] = []

    func noteWSPRDecodes(_ observations: [FTDecode]) {
        guard receiverActivities.contains(.wspr) else { return }
        liveWSPRDecodes = Array((observations + liveWSPRDecodes).prefix(500))
    }

    func startWSPRListening(frequency: UInt32, receiverID: UInt32? = nil, antenna: ReceiverAntenna? = nil,
                            onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        let started = startDigitalReception(.wspr, frequency: frequency, mode: .amateurUSB, status: \.wsprReceiverStatus,
                              receiving: "Receiving WSPR audio. Decodes use two-minute UTC slots.", receiverID: receiverID,
                              antenna: antenna, onAudio: onAudio)
        if started { liveWSPRDecodes.removeAll() }
        return started
    }

    func stopWSPRListening() {
        liveWSPRDecodes.removeAll()
        stopReception(.wspr)
    }

    func wsprGain(for receiver: RadioDevice) -> ReceiverGainSettings {
        wsprGainSettings[receiver.identity] ?? ReceiverGainSettings()
    }

    func setWSPRGain(_ gain: ReceiverGainSettings, for receiver: RadioDevice) {
        wsprGainSettings[receiver.identity] = gain
        if let data = try? JSONEncoder().encode(wsprGainSettings) {
            preferences.set(data, forKey: Self.wsprGainSettingsKey)
        }
        if assignedReceiver(for: .wspr)?.id == receiver.id {
            let receiverRadio = usesSpareReceiver(for: .wspr) ? backgroundRadio : radio
            receiverRadio?.setServiceGain(gain)
        }
    }

    func startFTListening(frequency: UInt32, receiverID: UInt32?, antenna: ReceiverAntenna?,
                          onAudioReset: @escaping @Sendable () -> Void = {},
                          onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        startDigitalReception(.ftDigital, frequency: frequency, mode: .amateurUSB, status: \.ftReceiverStatus,
                              receiving: "Receiving USB audio in UTC-aligned slots.",
                              receiverID: receiverID, antenna: antenna, onAudioReset: onAudioReset, onAudio: onAudio)
    }

    func stopFTListening() {
        stopReception(.ftDigital)
        digitalReception.receiverStopped()
    }

    func ftGain(for receiver: RadioDevice) -> ReceiverGainSettings {
        ftGainSettings[receiver.identity] ?? ReceiverGainSettings()
    }

    func ftTunerGain(for receiver: RadioDevice) -> Int? {
        ftGain(for: receiver).rtlManualGain
    }

    func setFTTunerGain(_ value: Int?, for receiver: RadioDevice) {
        guard receiver.family == .rtlSDR else { return }
        var gain = ftGain(for: receiver)
        gain.rtlManualGain = value
        setFTGain(gain, for: receiver)
    }

    func setFTGain(_ gain: ReceiverGainSettings, for receiver: RadioDevice) {
        ftGainSettings[receiver.identity] = gain
        if let data = try? JSONEncoder().encode(ftGainSettings) {
            preferences.set(data, forKey: Self.ftGainSettingsKey)
        }
        if assignedReceiver(for: .ftDigital)?.id == receiver.id {
            let receiverRadio = usesSpareReceiver(for: .ftDigital) ? backgroundRadio : radio
            receiverRadio?.setServiceGain(gain)
        }
    }

    func startNOAAWeather(_ channel: WeatherChannel, receiverID: UInt32?, antenna: ReceiverAntenna,
                          onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        startDigitalReception(.noaaWeather(channel.id), frequency: channel.frequency, mode: .weather,
                              status: \.noaaWeatherStatus, receiving: "Receiving WX\(channel.id).",
                              receiverID: receiverID, antenna: antenna, audible: true, onAudio: onAudio)
    }

    func stopNOAAWeather(channelID: Int) {
        stopReception(.noaaWeather(channelID))
    }

    @discardableResult
    func startAviationWeather(frequency: UInt32, station: String, receiverID: UInt32?, antenna: ReceiverAntenna) -> Bool {
        startDigitalReception(.aviationWeather, frequency: frequency, mode: .aviationAM,
                              status: \.aviationWeatherStatus, receiving: "Receiving \(station) in AM.",
                              receiverID: receiverID, antenna: antenna, audible: true)
    }

    func stopAviationWeather() { stopReception(.aviationWeather) }

    func stopAviationWeatherAndWait() async {
        let previous = activeBand == .aviationWeather ? task : concurrentReception?.band == .aviationWeather ? concurrentTask : nil
        stopAviationWeather()
        await previous?.value
    }

    @discardableResult
    func startHFAviation(frequency: UInt32, station: String, receiverID: UInt32?, antenna: ReceiverAntenna) -> Bool {
        guard (2_000_000...30_000_000).contains(frequency) else {
            hfAviationStatus = "Choose a published HF aviation channel between 2 and 30 MHz."
            return false
        }
        return startDigitalReception(.hfAviation, frequency: frequency, mode: .aviationHF,
            status: \.hfAviationStatus, receiving: "Receiving \(station) · USB.", receiverID: receiverID, antenna: antenna, audible: true)
    }

    func stopHFAviation() { stopReception(.hfAviation) }

    func stopHFAviationAndWait() async {
        let previous = activeBand == .hfAviation ? task : concurrentReception?.band == .hfAviation ? concurrentTask : nil
        stopHFAviation()
        await previous?.value
    }

    func hfAviationGain(for receiver: RadioDevice) -> ReceiverGainSettings {
        hfAviationGainSettings[receiver.identity] ?? ReceiverGainSettings()
    }

    func setHFAviationGain(_ gain: ReceiverGainSettings, for receiver: RadioDevice) {
        hfAviationGainSettings[receiver.identity] = gain
        if let data = try? JSONEncoder().encode(hfAviationGainSettings) { preferences.set(data, forKey: "HFAviationReceiverGains") }
        if assignedReceiver(for: .hfAviation)?.id == receiver.id {
            let receiverRadio = usesSpareReceiver(for: .hfAviation) ? backgroundRadio : radio
            receiverRadio?.setServiceGain(gain)
        }
    }

    private func stopReception(_ band: ScanBand) {
        if activeBand == band { cancelScan() }
        else if concurrentReception?.band == band { concurrentTask?.cancel() }
    }

    func startNAVTEXListening(receiverID: UInt32? = nil, antenna: ReceiverAntenna? = nil,
                             onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        // The 518 kHz signal is centered at 1700 Hz in the upper-sideband audio passband.
        startDigitalReception(.navtex, frequency: NAVTEXDecoder.dialFrequency, mode: .amateurUSB, status: \.navtexReceiverStatus,
                              receiving: "Listening for NAVTEX on 518 kHz.",
                              receiverID: receiverID, antenna: antenna, onAudio: onAudio)
    }

    func stopNAVTEXListening() {
        stopReception(.navtex)
    }

    func startAISTracking(receiverID: UInt32? = nil, antenna: ReceiverAntenna? = nil) {
        _ = startDigitalReception(.ais, frequency: AISSignalDecoder.frequency, mode: .ais, status: \.aisStatus,
                                  receiving: "Listening for ships on AIS 1 and AIS 2.", receiverID: receiverID,
                                  antenna: antenna)
    }

    func stopAISTracking() {
        stopReception(.ais)
    }

    private func startDigitalReception(_ band: ScanBand, frequency: UInt32, mode: ReceiverMode,
                                       status: ReferenceWritableKeyPath<RadioSession, String>, receiving: String,
                                       receiverID: UInt32?, antenna: ReceiverAntenna? = nil,
                                       audible: Bool = false,
                                       onAudioReset: @escaping @Sendable () -> Void = {},
                                       onAudio: (@Sendable ([Float], Date) -> Void)? = nil) -> Bool {
        guard canScheduleDigitalReception(band) else {
            self[keyPath: status] = "Stop the current receiver activity before starting."
            return false
        }
        guard !radio.snapshot().devices.isEmpty else {
            self[keyPath: status] = "Connect a receiver and refresh the device list."
            radio.discover()
            return false
        }
        guard let device = receiverForDigitalReception(band, frequency: frequency, mode: mode,
                                                       requestedID: receiverID, antenna: antenna) else {
            self[keyPath: status] = "Choose an available, compatible receiver and antenna input for \(mode.rawValue)."
            return false
        }
        let background = serviceRadio(device)
        let radio = background ?? self.radio
        if audible, let background {
            background.setMonitoringAudio(true)
            background.setAudio(volume: Float(channelVolume), muted: channelMuted)
        }
        let serviceAntenna = device.family == .sdrplay ? antenna : nil
        let gain: ReceiverGainSettings?
        switch band {
        case .ftDigital: gain = ftGain(for: device)
        case .wspr: gain = wsprGain(for: device)
        case .aprs: gain = aprsGain(for: device)
        case .hfAviation: gain = hfAviationGain(for: device)
        default: gain = nil
        }
        self[keyPath: status] = "Tuning the receiver…"
        if band == .ftDigital { ftReceptionPhase = .starting }
        startMeasurementScan(band, measureRF: false, receiver: background, backgroundDevice: background == nil ? nil : device,
                             silent: !audible, antenna: serviceAntenna, gain: gain,
                             concurrentDevice: primaryScanning ? device : nil) { [self] in
            defer { if onAudio != nil { radio.clearAudioTap() } }
            if band == .ftDigital, device.family == .sdrplay {
                await receiveFTWithRecovery(radio: radio, device: device, frequency: frequency, antenna: serviceAntenna,
                                            onAudioReset: onAudioReset, onAudio: onAudio)
                return
            }
            do {
                let initial = try await tuneForMeasurement(frequency, mode: mode, receiver: radio, device: device,
                                                           antenna: serviceAntenna)
                if let onAudio { radio.setAudioTap(epoch: initial.tuneEpoch, receive: onAudio) }
                self[keyPath: status] = receiving
                if band == .ftDigital { ftReceptionPhase = .receiving }
                while true {
                    try await pause(0.25)
                    _ = try measurementSnapshot(epoch: initial.tuneEpoch, receiver: radio)
                }
            } catch is CancellationError {
                self[keyPath: status] = background == nil ? "Reception stopped · previous tuning restored." : "Reception stopped."
                if band == .ftDigital { ftReceptionPhase = .stopped }
            } catch {
                SkywaveLog.failure(.scan, "\(band.logName) reception failed.", error)
                self[keyPath: status] = error.localizedDescription
                if band == .ftDigital { ftReceptionPhase = .failed }
            }
        }
        return true
    }

    private func receiveFTWithRecovery(radio: any ScanRadio, device: RadioDevice, frequency: UInt32,
                                       antenna: ReceiverAntenna?, onAudioReset: @Sendable () -> Void,
                                       onAudio: (@Sendable ([Float], Date) -> Void)?) async {
        var retries = 0
        do {
            while true {
                do {
                    try Task.checkCancellation()
                    let initial = try await tuneForMeasurement(frequency, mode: .amateurUSB, receiver: radio,
                        device: device, antenna: antenna, sampleTimeout: sdrplayRecovery.sampleTimeout)
                    if let onAudio { radio.setAudioTap(epoch: initial.tuneEpoch, receive: onAudio) }
                    ftReceptionPhase = .receiving
                    ftReceiverStatus = retries == 0 ? "Receiving USB audio in UTC-aligned slots."
                        : "SDRplay reconnected · waiting for the next complete UTC slot."
                    if retries > 0 { SkywaveLog.event(.scan, "Digital Modes SDRplay reconnected after attempt \(retries).") }
                    var lastFrame = initial.frame, lastSample = ContinuousClock.now
                    while true {
                        try await Task.sleep(for: sdrplayRecovery.pollInterval)
                        let snapshot = try measurementSnapshot(epoch: initial.tuneEpoch, receiver: radio)
                        if snapshot.frame != lastFrame {
                            lastFrame = snapshot.frame; lastSample = .now
                        } else if lastSample.duration(to: .now) >= .seconds(sdrplayRecovery.sampleTimeout) {
                            throw SDRplayFailure(code: -5, message: "SDRplay stopped delivering fresh samples.")
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    try Task.checkCancellation()
                    SkywaveLog.failure(.scan, "Digital Modes SDRplay reception interrupted.", error)
                    guard let failure = error as? SDRplayFailure, failure.canReconnect,
                          retries < sdrplayRecovery.delays.count else { throw error }
                    retries += 1
                    ftReceptionPhase = .reconnecting
                    ftReceiverStatus = "Reconnecting SDRplay · attempt \(retries)/\(sdrplayRecovery.delays.count). \(failure.localizedDescription)"
                    SkywaveLog.event(.scan, "Digital Modes SDRplay reconnect attempt \(retries)/\(sdrplayRecovery.delays.count).")
                    radio.clearAudioTap()
                    radio.stop()
                    await radio.waitUntilStopped()
                    try Task.checkCancellation()
                    // No callback from the old stream can append after this barrier.
                    onAudioReset()
                    try await Task.sleep(for: sdrplayRecovery.delays[retries - 1])
                    try Task.checkCancellation()
                    if let antenna { radio.setAntenna(antenna) }
                    radio.setServiceGain(ftGain(for: device))
                }
            }
        } catch is CancellationError {
            ftReceptionPhase = .stopped
            ftReceiverStatus = "Digital Modes stopped."
        } catch {
            ftReceptionPhase = .failed
            ftReceiverStatus = "Digital Modes stopped\(retries > 0 ? " after \(retries) reconnect attempts" : ""). \(error.localizedDescription) Check SDRplay USB/API service, then Start Listening to try again."
            SkywaveLog.failure(.scan, "Digital Modes SDRplay recovery stopped after \(retries) attempts.", error)
        }
    }

    func cancelScan() { task?.cancel() }

    func receiverDeskOpened() {
        restoreDeskPlayback = true
        radio.setAudio(volume: Float(volume), muted: muted)
        monitorListening.setDeskOpen(true)
    }

    func receiverDeskClosed() {
        monitorListening.setDeskOpen(false)
        restoreDeskPlayback = false
        for route in deskReceiverSessions.values where !route.isUsing(radio) {
            // Its saved listening route may temporarily be running ADS-B.
            if let parkedAircraftRadio, route.isUsing(parkedAircraftRadio) { continue }
            if phoneSession(for: route.device)?.owners.isEmpty == false {
                route.radio.setAudio(volume: 0, muted: true); route.radio.setMonitoringAudio(false)
            } else { route.radio.stop() }
        }
        deskReceiverSessions.removeAll()
        if phoneSharesDesk { radio.setAudio(volume: 0, muted: true); return }
        if !listeningBusy { radio.stop() }
    }

    func listen(_ frequency: UInt32, mode: ReceiverMode = .broadcastFM) {
        guard !listeningBusy else { return }
        receiverRequestError = receptionIssue(frequency, mode: mode)
        guard receiverRequestError == nil else { return }
        tuneRequest = ReceiverTuneRequest(frequency:frequency,mode:mode)
        radio.tune(frequency,mode:mode)
        if !radio.snapshot().running {
            radio.setWideCaptureEnabled(wideCaptureEnabled)
            radio.setPlaybackEqualizer(listeningReceiver.map { playbackEqualizer(for: $0).controls })
            radio.start(device:selectedDevice,frequency:frequency)
        }
        if let device = listeningReceiver {
            for (key, route) in deskReceiverSessions where route.isUsing(radio) && key != device.physicalIdentity { deskReceiverSessions[key] = nil }
            deskReceiverSessions[device.physicalIdentity] = DeskReceiverSession(device: device, radio: radio, volume: volume, muted: muted, antenna: selectedAntenna)
        }
    }

    func channelReceiver(owner: String) -> RadioDevice? {
        let band = ScanBand.channel(owner)
        return usesSpareReceiver(for: band) ? assignedReceiver(for: band) : nil
    }

    func channelSnapshot(owner: String) -> RadioSnapshot {
        snapshot(for: .channel(owner))
    }

    func channelSettings(owner: String) -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) {
        if channelReceiver(owner: owner) != nil, let backgroundRadio { return backgroundRadio.settings() }
        return radio.settings()
    }

    func stopChannel(owner: String) {
        let band = ScanBand.channel(owner)
        if assignedReceiver(for: band) != nil { stopReception(band) }
        else if !listeningBusy { radio.stop() }
    }

    func changePersonalRadioAntenna(_ input: ReceiverAntenna, service: PersonalRadioService, frequency: UInt32,
                                    receiver: RadioDevice) async {
        guard receiver.family == .sdrplay, !Task.isCancelled else { return }
        if let activity = ActivityService(rawValue: service.rawValue), assignedReceiver(for: .activity(activity)) == receiver {
            let previous = task
            stopActivity(activity)
            await previous?.value
            guard !Task.isCancelled else { return }
            monitorActivity(activity, receiverID: receiver.id, antenna: input)
            return
        }

        let owner = service.rawValue
        if assignedReceiver(for: .channel(owner)) == receiver {
            let previous = activeBand == .channel(owner) ? task : concurrentTask
            stopChannel(owner: owner)
            await previous?.value
        } else {
            let current = radio.settings()
            guard !scanning, listeningReceiver == receiver, current.running, current.mode == service.mode else { return }
            radio.stop()
            await radio.waitUntilStopped()
        }
        guard !Task.isCancelled else { return }
        listenOnChannel(frequency, mode: service.mode, owner: owner, receiverID: receiver.id, antenna: input)
    }

    func receiverForChannel(_ frequency: UInt32, mode: ReceiverMode, owner: String, requestedID: UInt32?,
                            antenna: ReceiverAntenna? = nil) -> RadioDevice? {
        if let device = assignedReceiver(for: .channel(owner)) {
            return receptionIssue(frequency, mode: mode, receiver: device, antenna: antenna) == nil ? device : nil
        }
        if antenna != nil {
            return receiverForAvailableService(requestedID) { receptionIssue(frequency, mode: mode, receiver: $0, antenna: antenna) == nil }
        }
        return receiverForTuning(frequency, mode: mode, requestedID: requestedID, antenna: antenna)
    }

    func listenOnChannel(_ frequency: UInt32, mode: ReceiverMode, owner: String, receiverID: UInt32? = nil,
                         antenna: ReceiverAntenna? = nil) {
        guard let device = receiverForChannel(frequency, mode: mode, owner: owner, requestedID: receiverID,
                                              antenna: antenna) else {
            receiverRequestError = scanning && antenna != nil
                ? "No available receiver can tune this channel. Choose Auto or stop the activity using your receiver."
                : "Choose a receiver and antenna input that can tune this channel."
            return
        }
        clearReceiverRequestError()
        let band = ScanBand.channel(owner)
        if assignedReceiver(for: band) != nil {
            let receiver = channelReceiver(owner: owner) == nil ? radio : backgroundRadio
            receiver?.tune(frequency, mode: mode)
            return
        }
        guard antenna != nil || !scanning else { return }
        let background = serviceRadio(device)
        let input = device.family == .sdrplay ? antenna : nil
        // An explicit service request needs an assignment even when its RTL-SDR
        // has no antenna selector. Legacy desk-only tuning still uses listen().
        if background == nil, antenna == nil, !scanning {
            listen(frequency, mode: mode)
            return
        }
        let receiver = background ?? radio
        background?.setMonitoringAudio(true)
        background?.setAudio(volume: Float(channelVolume), muted: channelMuted)
        startMeasurementScan(band, measureRF: false, receiver: receiver, backgroundDevice: background == nil ? nil : device,
                             silent: false, antenna: input, concurrentDevice: primaryScanning ? device : nil) { [self] in
            guard !Task.isCancelled else { return }
            receiver.tune(frequency, mode: mode)
            receiver.start(device: device.id, frequency: frequency)
            do {
                while receiver.snapshot().running { try await pause(0.1) }
                receiverRequestError = receiver.snapshot().status
            } catch is CancellationError {
                // The reception task restores the tuner.
            } catch { receiverRequestError = error.localizedDescription }
        }
    }
    private func pause(_ seconds: Double) async throws {
        try await Task.sleep(for:.seconds(seconds))
    }
    private func sample(epoch: Int, seconds: Double, receiver: (any ScanRadio)? = nil,
                        timeoutFailure: SDRplayFailure? = nil) async throws -> RadioSnapshot {
        let radio = receiver ?? self.radio
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let state=radio.snapshot()
            if !state.running {
                if let failure = state.streamFailure { throw failure }
                throw RadioError.message(state.status)
            }
            if state.tuneEpoch == epoch && !state.spectrum.isEmpty { return state }
            try await pause(0.05)
        }
        if let timeoutFailure { throw timeoutFailure }
        throw RadioError.message("Timed out waiting for receiver samples")
    }
    let transmissionInbox: TransmissionInbox
    let channelActivity: ChannelActivityLog
    private var deskActivityTask: Task<Void, Never>?
    private var deskObservations: [String: DeskObservation] = [:]
    @Published private(set) var pinScanStatus = "Choose pins to scan."
    @Published private(set) var pinScanHit: PinnedStation.ID?
    @Published private(set) var antennaStatus = "Run A with your first antenna."
    @Published private(set) var antennaProgress = 0.0
    @Published private(set) var antennaReceiver: RadioDevice?
    @Published private(set) var antennaTargets: [AntennaTarget] = []
    @Published private(set) var antennaA: [PinnedStation.ID: RFReading] = [:]
    @Published private(set) var antennaB: [PinnedStation.ID: RFReading] = [:]

    @Published private(set) var fullFMSpectrum: FullFMSpectrum?
    @Published private(set) var fullFMStatus = "Refresh to capture the FM band."
    @Published private(set) var fullFMProgress = 0.0
    @Published private(set) var cellularSweeps: [CellularSpectrum] = []
    @Published private(set) var cellularStatus = "Ready to sweep."
    @Published private(set) var cellularProgress = 0.0
    @Published private(set) var aircraftStatus = "Start tracking to listen for aircraft on 1090 MHz."
    // Keep the run bound to the original SDR even if the Desk switches engines.
    // The decoder can outlive a companion's subscription to its map.
    struct AircraftReception {
        let device: RadioDevice
        let antenna: ReceiverAntenna?
        let owner: UUID?
        var sample: (epoch: Int, frame: Int, time: ContinuousClock.Instant)?
    }
    private(set) var aircraftReception: AircraftReception?
    private(set) var aircraftReceptionFailed = false
    var aircraftStopping: Bool {
        guard aircraftReception != nil else { return false }
        return (activeBand == .aircraft ? task : concurrentTask)?.isCancelled == true
    }
    private var recentAircraft: [UInt32: AircraftTrack] = [:]

    func recentAircraft(at address: UInt32) -> AircraftTrack? {
        guard let track = recentAircraft[address], Date().timeIntervalSince(track.lastSeen) < 3_600 else { return nil }
        return track
    }

    private func validAircraftGain(_ gain: ReceiverGainSettings, for receiver: RadioDevice) -> Bool {
        guard gain.valid else { return false }
        switch receiver.family {
        case .sdrplay:
            // Both 1090 MHz inputs use the same LNA range. High-Z cannot tune this band.
            let maximum = ReceiverGainSettings.rspMaximumLNA(at: AircraftSignalDecoder.frequency, antenna: .a)
            return gain.rtlManualGain == nil && (gain.rspLNA ?? 0) <= maximum
        case .rtlSDR:
            return gain == ReceiverGainSettings(rtlManualGain: gain.rtlManualGain)
        }
    }

    func aircraftGain(for receiver: RadioDevice) -> ReceiverGainSettings {
        guard let gain = aircraftGainSettings[receiver.identity], validAircraftGain(gain, for: receiver) else {
            return ReceiverGainSettings()
        }
        return gain
    }

    func setAircraftGain(_ gain: ReceiverGainSettings, for receiver: RadioDevice) {
        // The Desk can switch radios while the map is open. Resolve the live owner on every edit.
        guard assignedReceiver(for: .aircraft) == receiver, validAircraftGain(gain, for: receiver),
              let engine = usesSpareReceiver(for: .aircraft) ? backgroundRadio : radio else { return }
        let snapshot = engine.snapshot()
        guard snapshot.running, snapshot.deskGainDevice == receiver.id, snapshot.mode == .adsb,
              snapshot.tunedFrequency == AircraftSignalDecoder.frequency else { return }
        if let step = gain.rtlManualGain, !snapshot.rtlTunerGains.contains(step) { return }
        engine.setServiceGain(gain)
        aircraftGainSettings[receiver.identity] = gain
        if let data = try? JSONEncoder().encode(aircraftGainSettings) {
            preferences.set(data, forKey: Self.aircraftGainSettingsKey)
        }
    }

    func startAircraftTracking(receiverID: UInt32? = nil, antenna: ReceiverAntenna? = nil,
                               remote: (owner: UUID, receiverID: String)? = nil) {
        guard canScheduleDigitalReception(.aircraft) else { return }
        let frequency = AircraftSignalDecoder.frequency
        guard let device = receiverForDigitalReception(.aircraft, frequency: frequency, mode: .adsb,
                                                       requestedID: receiverID, antenna: antenna),
              remote == nil || remote?.receiverID == device.discoveryKey else {
            aircraftStatus = "Choose an available receiver and antenna input that can tune 1090 MHz."
            return
        }
        let background = serviceRadio(device)
        let radio = background ?? self.radio
        let serviceAntenna = device.family == .sdrplay ? antenna : nil
        aircraftReception = AircraftReception(device: device, antenna: serviceAntenna, owner: remote?.owner)
        aircraftReceptionFailed = false
        aircraftStatus = "Tuning to 1090 MHz…"
        startMeasurementScan(.aircraft, measureRF: false, receiver: background, backgroundDevice: background == nil ? nil : device,
                             antenna: serviceAntenna, gain: aircraftGain(for: device),
                             concurrentDevice: primaryScanning ? device : nil) { [self] in
            defer {
                aircraftReception?.sample = nil
                let snapshot = radio.snapshot()
                if snapshot.mode == .adsb, !snapshot.aircraft.isEmpty {
                    recentAircraft = Dictionary(uniqueKeysWithValues: snapshot.aircraft.map { ($0.id, $0) })
                }
            }
            do {
                let initial = try await tuneForMeasurement(frequency, mode: .adsb, receiver: radio, device: device,
                                                           antenna: serviceAntenna)
                aircraftReception?.sample = (initial.tuneEpoch, initial.frame, .now)
                aircraftStatus = "Listening for ADS-B on 1090 MHz."
                while true {
                    try await pause(0.25)
                    let next = try measurementSnapshot(epoch: initial.tuneEpoch, receiver: radio)
                    if next.frame != aircraftReception?.sample?.frame {
                        aircraftReception?.sample = (initial.tuneEpoch, next.frame, .now)
                    }
                }
            } catch is CancellationError {
                aircraftStatus = background == nil ? "Tracking stopped · previous tuning restored." : "Tracking stopped."
            } catch {
                SkywaveLog.failure(.scan, "Aircraft tracking failed.", error)
                aircraftReceptionFailed = true
                aircraftStatus = error.localizedDescription
            }
        }
    }

    func stopAircraftTracking() {
        stopReception(.aircraft)
    }

    func refreshFullFMSpectrum() {
        guard !scanning else { return }
        guard !radio.snapshot().devices.isEmpty else {
            fullFMStatus = "Connect a receiver and refresh the device list."
            return
        }
        if let issue = receptionIssue(98_000_000, mode: .broadcastFM) {
            fullFMStatus = issue
            return
        }
        fullFMProgress = 0
        fullFMStatus = "Starting full-band sweep…"
        startMeasurementScan(.fullFM, measureRF: false) { [self] in
            let started = Date()
            do {
                var stitched: [Float] = []
                stitched.reserveCapacity(FullFMSpectrum.binCount)
                for (index, slice) in FullFMSpectrum.slices.enumerated() {
                    fullFMStatus = String(format: "Sweeping %.1f MHz · %d of %d", Double(slice.center) / 1e6,
                                          index + 1, FullFMSpectrum.slices.count)
                    stitched += try await captureSweepSlice(slice)
                    fullFMProgress = Double(index + 1) / Double(FullFMSpectrum.slices.count)
                }
                let captured = Date()
                fullFMSpectrum = FullFMSpectrum(bins: stitched, capturedAt: captured, duration: captured.timeIntervalSince(started))
                fullFMStatus = "Snapshot ready · previous tuning restored."
            } catch is CancellationError {
                fullFMStatus = "Sweep stopped · previous tuning restored."
            } catch {
                SkywaveLog.failure(.scan, "Full FM sweep failed.", error)
                fullFMStatus = error.localizedDescription
            }
        }
    }

    func receiverForCellularSweep(_ band: CellularBand, requestedID: UInt32?, antenna: ReceiverAntenna) -> RadioDevice? {
        receiverForService(requestedID) { device in
            band.supports(device, antenna: antenna)
        }
    }

    func startCellularSweep(_ band: CellularBand, repeating: Bool, receiverID: UInt32?, antenna: ReceiverAntenna) {
        guard !scanning, let device = receiverForCellularSweep(band, requestedID: receiverID, antenna: antenna) else { return }
        let background = serviceRadio(device)
        let input = device.family == .sdrplay ? antenna : nil
        let slices = band.slices
        cellularSweeps = []
        cellularProgress = 0
        cellularStatus = "Starting \(band.rawValue) sweep…"
        startMeasurementScan(.cellular, measureRF: false, receiver: background,
                             backgroundDevice: background == nil ? nil : device, antenna: input) { [self] in
            do {
                repeat {
                    try Task.checkCancellation()
                    cellularProgress = 0
                    let started = ContinuousClock.now
                    var bins: [Float] = []
                    bins.reserveCapacity(Int(band.width / FullFMSpectrum.binWidth))
                    for (index, slice) in slices.enumerated() {
                        cellularStatus = String(format: "Sweeping %.3f MHz · %d of %d",
                                                Double(slice.center) / 1e6, index + 1, slices.count)
                        bins += try await captureSweepSlice(slice, receiver: background, device: device, antenna: input)
                        cellularProgress = Double(index + 1) / Double(slices.count)
                    }
                    let elapsed = started.duration(to: .now).components
                    let duration = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                    cellularSweeps = Array(([CellularSpectrum(band: band, bins: bins, duration: duration)] + cellularSweeps)
                        .prefix(CellularSpectrum.historyDepth))
                } while repeating
                cellularStatus = "Sweep complete."
            } catch is CancellationError {
                cellularStatus = "Sweep stopped."
            } catch {
                SkywaveLog.failure(.scan, "Cellular sweep failed.", error)
                cellularStatus = error.localizedDescription
            }
        }
    }

    func stopCellularSweep() {
        if activeBand == .cellular { cancelScan() }
    }

    private func captureSweepSlice(_ slice: FullFMSpectrum.Slice, receiver: (any ScanRadio)? = nil,
                                   device: RadioDevice? = nil, antenna: ReceiverAntenna? = nil) async throws -> [Float] {
        let first = try await tuneForMeasurement(slice.center, mode: .broadcastFM, receiver: receiver, device: device, antenna: antenna)
        var frames: [[Float]] = []
        var lastFrame = first.frame
        let deadline = ContinuousClock.now + .seconds(2)
        while frames.count < 3 && ContinuousClock.now < deadline {
            try await pause(0.08)
            let reading = try measurementSnapshot(epoch: first.tuneEpoch, receiver: receiver)
            guard reading.frame != lastFrame else { continue }
            guard reading.inputRate == 2_048_000, reading.spectrum.count == 256 else {
                throw RadioError.message("Unexpected spectrum format during the sweep.")
            }
            lastFrame = reading.frame
            frames.append(reading.spectrum)
        }
        guard frames.count == 3 else { throw RadioError.message("Timed out waiting for spectrum samples.") }
        return slice.source.map { bin in frames.map { $0[bin] }.sorted()[1] }
    }

    private func startMeasurementScan(_ band: ScanBand, measureRF: Bool = true,
                                      receiver: (any ScanRadio)? = nil, backgroundDevice: RadioDevice? = nil,
                                      silent: Bool = true, antenna: ReceiverAntenna? = nil,
                                      gain: ReceiverGainSettings? = nil,
                                      concurrentDevice: RadioDevice? = nil,
                                      operation: @escaping @MainActor () async -> Void) {
        let radio = receiver ?? self.radio
        let saved = radio.settings()
        let previousAntenna = selectedAntenna
        let changingListeningAntenna = backgroundDevice == nil && antenna.map { $0 != previousAntenna } == true
        let reopen = changingListeningAntenna && saved.running
        let listeningID = listeningReceiver?.id ?? selectedDevice
        // A parked engine may resume its *previous* playback, never a new
        // playback request inferred from the aircraft stream being active.
        let previousDesk = band == .aircraft && backgroundDevice == nil ? listeningReceiver : nil
        func shouldRestorePlayback() -> Bool {
            guard saved.running, restoreDeskPlayback else { return false }
            guard let previousDesk, parkedAircraftRadio != nil else { return true }
            return deskSession(for: previousDesk)?.isUsing(radio) == true
        }
        if let concurrentDevice {
            concurrentReception = ConcurrentReception(band: band, receiver: concurrentDevice,
                                                       usesSpareReceiver: backgroundDevice != nil)
        } else {
            backgroundScanReceiver = backgroundDevice
            primaryScanning = true
            activeBand = band
        }
        SkywaveLog.event(.scan, "\(band.logName) started on the \(backgroundDevice == nil ? "listening" : "spare") receiver.")
        if !silent {
            let device = backgroundDevice ?? listeningReceiver
            radio.setPlaybackEqualizer(device.map { playbackEqualizer(for: $0).controls })
            radio.setListeningSquelch(listeningSquelch(for: device))
        }
        radio.setScanMuted(silent)
        radio.setRFMeasurement(measureRF)
        if backgroundDevice == nil { radio.suspendDeskControls(true) }
        if let gain { radio.setServiceGain(gain) }
        let receptionTask = Task { [self] in
            defer {
                if changingListeningAntenna { radio.setAntenna(previousAntenna) }
                radio.selectHDProgram(saved.program)
                _ = radio.scanTune(saved.frequency, mode: saved.mode)
                radio.setRFMeasurement(false)
                radio.setScanMuted(false)
                if gain != nil { radio.setServiceGain(nil) }
                if backgroundDevice == nil { radio.suspendDeskControls(false) }
                let failedSDRplayFT = band == .ftDigital && ftReceptionPhase == .failed
                    && (backgroundDevice?.family ?? listeningReceiver?.family) == .sdrplay
                if backgroundDevice == nil, shouldRestorePlayback(), !radio.snapshot().running, !failedSDRplayFT {
                    radio.start(device: listeningID, frequency: saved.frequency)
                }
                if band == .aircraft {
                    aircraftReception = nil
                    // This task has drained the old USB handle before reaching
                    // cleanup. A restored listening route still owns its SDR.
                    if backgroundDevice != nil || parkedAircraftRadio != nil,
                       let released = backgroundDevice ?? previousDesk, !radio.snapshot().running {
                        rediscoverReleasedReceiver(released)
                    }
                    parkedAircraftRadio = nil
                }
                if concurrentDevice != nil {
                    concurrentReception = nil
                    concurrentTask = nil
                } else {
                    pinScanHit = nil
                    activeBand = nil
                    primaryScanning = false
                    backgroundScanReceiver = nil
                    task = nil
                }
                SkywaveLog.event(.scan, "\(band.logName) ended.")
            }
            if reopen {
                radio.stop()
                await radio.waitUntilStopped()
            }
            if let antenna { radio.setAntenna(antenna) }
            await operation()
            if backgroundDevice != nil || changingListeningAntenna || !shouldRestorePlayback() {
                radio.stop()
                await radio.waitUntilStopped()
                if backgroundDevice != nil { radio.setMonitoringAudio(false) }
            }
        }
        if concurrentDevice != nil { concurrentTask = receptionTask }
        else { task = receptionTask }
    }

    func tuneForMeasurement(_ frequency: UInt32, mode: ReceiverMode,
                            receiver: (any ScanRadio)? = nil, device: RadioDevice? = nil,
                            antenna: ReceiverAntenna? = nil, sampleTimeout: Double = 5) async throws -> RadioSnapshot {
        try Task.checkCancellation()
        if let issue = receptionIssue(frequency, mode: mode, receiver: device, antenna: antenna) { throw RadioError.message(issue) }
        let radio = receiver ?? self.radio
        let epoch = radio.scanTune(frequency, mode: mode)
        if !radio.snapshot().running { radio.start(device: device?.id ?? selectedDevice, frequency: frequency) }
        return try await sample(epoch: epoch, seconds: sampleTimeout, receiver: radio,
            timeoutFailure: device?.family == .sdrplay ? SDRplayFailure(code: -5, message: "SDRplay did not deliver fresh receiver samples.") : nil)
    }

    func measurementSnapshot(epoch: Int, receiver: (any ScanRadio)? = nil) throws -> RadioSnapshot {
        try Task.checkCancellation()
        let snapshot = (receiver ?? radio).snapshot()
        if !snapshot.running, let failure = snapshot.streamFailure { throw failure }
        guard snapshot.running, snapshot.tuneEpoch == epoch else {
            throw RadioError.message("The receiver stopped during the scan.")
        }
        return snapshot
    }

    func receiverForPinScan(_ stations: [PinnedStation], requestedID: UInt32?) -> RadioDevice? {
        receiverForService(requestedID) { device in
            stations.allSatisfy { receptionIssue($0.frequency, mode: $0.mode, receiver: device) == nil }
        }
    }

    func scanPins(_ stations: [PinnedStation], priority: Set<PinnedStation.ID>, threshold: Float,
                  recordActivity: Bool = false, receiverID: UInt32? = nil) {
        guard !scanning, !stations.isEmpty else { return }
        guard !radio.snapshot().devices.isEmpty else {
            pinScanStatus = "Connect a receiver and refresh the device list."
            return
        }
        guard let device = receiverForPinScan(stations, requestedID: receiverID) else {
            pinScanStatus = "Choose a receiver that supports all selected pins, or deselect incompatible channels."
            return
        }
        let receiver = serviceRadio(device)
        let background = receiver != nil
        let scanRadio = receiver ?? radio
        scanRadio.setAntenna(selectedAntenna)
        let regular = stations.filter { !priority.contains($0.id) }
        let preferred = stations.filter { priority.contains($0.id) }
        // Visit priority channels twice per rotation, with other channels between passes when possible.
        let middle = (regular.count + 1) / 2
        let rotation = preferred + Array(regular.prefix(middle)) + preferred + Array(regular.dropFirst(middle))
        let receiverID = device.discoveryKey, receiverName = device.discoveryLabel
        pinScanStatus = "Starting pinned scan…"
        startMeasurementScan(.pins, receiver: receiver, backgroundDevice: background ? device : nil) { [self] in
            scanRadio.setTransmissionCapture(recordActivity)
            defer {
                scanRadio.setTransmissionCapture(false)
                channelActivity.flushAfterScan()
            }
            do {
                scanRadio.selectHDProgram(0)
                while true {
                    for station in rotation {
                        pinScanStatus = "Checking \(station.name) · \(station.frequencyLabel)"
                        let initial = try await tuneForMeasurement(station.frequency, mode: station.mode,
                                                                   receiver: scanRadio, device: device)
                        var observation = ChannelActivityObservation()
                        @MainActor func observe(_ snapshot: RadioSnapshot, active: Bool) {
                            let hasMeasurement = snapshot.rfReading != nil || snapshot.mode == .hdRadio ||
                                (snapshot.mode == .broadcastFM && active)
                            let valid = channelActivity.policy != .off && hasMeasurement && !snapshot.rfOverload
                            if let (period, detected) = observation.measure(frame: snapshot.frame, active: valid ? active : nil) {
                                channelActivity.note(station.id, period: period, active: detected, source: .pins,
                                                     receiverID: receiverID, receiverName: receiverName)
                            }
                        }
                        observe(initial, active: pinIsActive(initial, threshold: threshold))
                        let deadline = ContinuousClock.now + .seconds(station.mode == .hdRadio ? 6 : 0.6)
                        var hits = 0
                        var lastFrame: Int?
                        while ContinuousClock.now < deadline && hits < 2 {
                            let snapshot = try measurementSnapshot(epoch: initial.tuneEpoch, receiver: scanRadio)
                            if snapshot.frame != lastFrame {
                                lastFrame = snapshot.frame
                                let active = pinIsActive(snapshot, threshold: threshold)
                                observe(snapshot, active: active)
                                hits = active ? hits + 1 : 0
                            }
                            if hits < 2 { try await pause(0.08) }
                        }
                        guard hits >= 2 else { continue }
                        try await listenToPinnedHit(station, epoch: initial.tuneEpoch, receiver: scanRadio,
                                                    background: background, threshold: threshold - 3,
                                                    record: recordActivity, observe: observe)
                    }
                }
            } catch is CancellationError {
                pinScanStatus = background ? "Background scan stopped." : "Scan stopped · previous tuning restored."
            } catch {
                SkywaveLog.failure(.scan, "Pinned scan failed.", error)
                pinScanStatus = error.localizedDescription
            }
        }
    }

    private func listenToPinnedHit(_ station: PinnedStation, epoch: Int, receiver: any ScanRadio, background: Bool,
                                   threshold: Float, record: Bool,
                                   observe: @MainActor (RadioSnapshot, Bool) -> Void) async throws {
        let capture = record ? receiver.transmissionCapture(epoch: epoch) : nil
        let preRoll = capture?.begin() ?? 0
        var segmentStartedAt = Date().addingTimeInterval(-preRoll)
        if record && capture == nil {
            transmissionInbox.noteRecordingIssue("The receiver didn’t provide audio to the recorder for \(station.name).")
        }

        func saveCompletedSegments() {
            guard let capture else { return }
            for audio in capture.takeCompletedSegments() {
                transmissionInbox.save(audio, station: station, at: segmentStartedAt)
                segmentStartedAt = segmentStartedAt.addingTimeInterval(audio.duration)
            }
        }

        pinScanHit = station.id
        let action = capture != nil ? "Recording" : background ? "Active" : "Listening"
        pinScanStatus = "\(action) · \(station.name) · \(station.frequencyLabel)"
        if !background { receiver.setScanMuted(false) }
        defer {
            // Detach first so a final complete segment cannot arrive between the drain and finish.
            let partial = capture?.finish()
            saveCompletedSegments()
            if let partial { transmissionInbox.save(partial, station: station, at: segmentStartedAt) }
            receiver.setScanMuted(true)
            pinScanHit = nil
        }
        var quietSince: ContinuousClock.Instant?
        while true {
            try await pause(0.1)
            let snapshot = try measurementSnapshot(epoch: epoch, receiver: receiver)
            saveCompletedSegments()
            let now = ContinuousClock.now
            let active = pinIsActive(snapshot, threshold: threshold)
            observe(snapshot, active)
            if active { quietSince = nil }
            else if let quietSince {
                if quietSince.duration(to: now) >= .seconds(1.3) { return }
            } else { quietSince = now }
        }
    }

    func pinIsActive(_ snapshot: RadioSnapshot, threshold: Float) -> Bool {
        if snapshot.mode == .hdRadio { return snapshot.hd.synchronized }
        if snapshot.mode == .broadcastFM,
           snapshot.stereoLocked || (snapshot.rds.receiving && snapshot.rds.pi != nil) { return true }
        return (snapshot.rfReading?.margin ?? -.infinity) >= threshold
    }

    func resetAntennaTest() {
        guard !scanning else { return }
        antennaTargets = []
        antennaReceiver = nil
        antennaA = [:]
        antennaB = [:]
        antennaProgress = 0
        antennaStatus = "Run A with your first antenna."
    }

    func receiverForAntennaTest(_ plan: AntennaPlan, second: Bool, requestedID: UInt32?) -> RadioDevice? {
        let targets = second ? antennaTargets : plan.targets(pins: pinnedStations)
        return receiverForService(requestedID) { device in
            (antennaReceiver == nil || antennaReceiver?.identity == device.identity) &&
            targets.allSatisfy { receptionIssue($0.frequency, mode: $0.mode, receiver: device) == nil }
        }
    }

    func measureAntenna(_ plan: AntennaPlan, second: Bool, receiverID: UInt32? = nil) {
        guard !scanning else { return }
        guard !radio.snapshot().devices.isEmpty else {
            antennaStatus = "Connect a receiver and refresh the device list."
            return
        }
        guard let device = receiverForAntennaTest(plan, second: second, requestedID: receiverID) else {
            antennaStatus = antennaReceiver == nil ? "Choose a compatible receiver for this channel list." : "Reconnect the receiver used for run A."
            return
        }
        let background = serviceRadio(device)
        let radio = background ?? self.radio
        let targets = second ? antennaTargets : plan.targets(pins: pinnedStations)
        guard !targets.isEmpty, !second || !antennaA.isEmpty else { return }
        if !second {
            antennaTargets = targets
            antennaReceiver = device
            antennaA = [:]
        }
        antennaB = [:]
        antennaProgress = 0
        let run = second ? "B" : "A"
        startMeasurementScan(.antenna, receiver: background, backgroundDevice: background == nil ? nil : device) { [self] in
            do {
                var measurements: [PinnedStation.ID: RFReading] = [:]
                for (index, target) in targets.enumerated() {
                    antennaStatus = "Run \(run) · \(target.name) · \(index + 1) of \(targets.count)"
                    let initial = try await tuneForMeasurement(target.frequency, mode: target.mode, receiver: radio, device: device)
                    var readings: [RFReading] = []
                    for _ in 0..<5 {
                        try await pause(0.09)
                        let snapshot = try measurementSnapshot(epoch: initial.tuneEpoch, receiver: radio)
                        if let reading = snapshot.rfReading { readings.append(reading) }
                    }
                    if !readings.isEmpty {
                        let middle = readings.count / 2
                        measurements[target.id] = RFReading(signal: readings.map(\.signal).sorted()[middle],
                                                            noise: readings.map(\.noise).sorted()[middle])
                    }
                    antennaProgress = Double(index + 1) / Double(targets.count)
                }
                guard !measurements.isEmpty else { throw RadioError.message("No signal measurements were returned.") }
                if second { antennaB = measurements }
                else { antennaA = measurements }
                antennaStatus = second ? "Comparison ready." : "Run A saved. Swap antennas, then run B."
            } catch is CancellationError {
                antennaStatus = "Run \(run) cancelled."
            } catch {
                SkywaveLog.failure(.scan, "Antenna comparison failed.", error)
                antennaStatus = error.localizedDescription
            }
        }
    }

    @Published private(set) var activityLevels: [UInt32: Float] = [:]
    static let activityHistoryDepth = 32
    @Published private(set) var activityWaterfalls: [String: [[Float]]] = [:]
    @Published private(set) var activityStatus = ""
    @Published private(set) var activityError: [ActivityService: String] = [:]
    private var activityListenFrequency: UInt32?

    func stopActivity(_ service: ActivityService) {
        guard activeBand == .activity(service) else { return }
        activityListenFrequency = nil
        cancelScan()
    }

    func listenFromActivity(_ frequency: UInt32, service: ActivityService, receiverID: UInt32? = nil) {
        if activeBand == .activity(service) {
            activityListenFrequency = frequency
            cancelScan()
        } else {
            listenOnChannel(frequency, mode: service.mode, owner: service.rawValue, receiverID: receiverID)
        }
    }

    func receiverForActivity(_ service: ActivityService, requestedID: UInt32?, antenna: ReceiverAntenna? = nil) -> RadioDevice? {
        receiverForService(requestedID) { device in
            service.bands.allSatisfy { receptionIssue($0.tuneFrequency, mode: service.mode, receiver: device, antenna: antenna) == nil }
        }
    }

    func monitorActivity(_ service: ActivityService, receiverID: UInt32? = nil, antenna: ReceiverAntenna? = nil) {
        guard !scanning else { return }
        guard let device = receiverForActivity(service, requestedID: receiverID, antenna: antenna) else {
            activityError[service] = "Choose a receiver and antenna input that can monitor this band."
            return
        }
        let background = serviceRadio(device)
        let radio = background ?? self.radio
        let saved = radio.settings()
        let input = device.family == .sdrplay ? antenna : nil
        let previousAntenna = selectedAntenna
        let changingListeningAntenna = background == nil && input.map { $0 != previousAntenna } == true
        let bands = service.bands
        let receiverID = device.discoveryKey, receiverName = device.discoveryLabel
        // GMRS channel 8–14 and the repeater inputs are measured during the same dwell.
        let segments = service == .gmrs ? [[bands[0]], Array(bands.dropFirst())] : bands.map { [$0] }
        primaryScanning = true
        backgroundScanReceiver = background == nil ? nil : device
        activeBand = .activity(service)
        activityLevels = [:]
        activityWaterfalls = [:]
        activityStatus = "Acquiring signal…"
        activityError[service] = nil
        activityListenFrequency = nil
        radio.setScanMuted(true)
        if background == nil { radio.suspendDeskControls(true) }
        task = Task { [self] in
            defer { channelActivity.flushAfterScan() }
            if changingListeningAntenna && saved.running {
                radio.stop()
                await radio.waitUntilStopped()
            }
            if let input { radio.setAntenna(input) }
            var lastStrong: [UInt32: (time: ContinuousClock.Instant, level: Float)] = [:]
            var first = true
            do {
                while true {
                    for segment in segments {
                        try Task.checkCancellation()
                        let frequency = segment.map(\.tuneFrequency).max()!
                        activityStatus = segment.map(\.title).joined(separator: " + ")
                        let epoch = radio.scanTune(frequency, mode: service.mode)
                        if first && (!saved.running || changingListeningAntenna) {
                            radio.start(device: device.id, frequency: frequency)
                        }
                        first = false
                        _ = try await sample(epoch: epoch, seconds: 5, receiver: radio)
                        let deadline = ContinuousClock.now + .milliseconds(350)
                        var lastWaterfallFrame: Int?
                        // A new dwell starts with no coverage. Never join observations across a retune.
                        var observations: [UInt32: ChannelActivityObservation] = [:]
                        repeat {
                            try Task.checkCancellation()
                            let snapshot = radio.snapshot()
                            guard snapshot.running && snapshot.tuneEpoch == epoch else {
                                throw RadioError.message("Receiver interrupted during band monitoring")
                            }
                            let fresh = lastWaterfallFrame != snapshot.frame
                            if fresh {
                                lastWaterfallFrame = snapshot.frame
                                for band in segment {
                                    let row = band.waterfallRow(in: snapshot)
                                    guard !row.isEmpty else { continue }
                                    var history = activityWaterfalls[band.id] ?? []
                                    history.insert(row, at: 0)
                                    if history.count > Self.activityHistoryDepth { history.removeLast() }
                                    activityWaterfalls[band.id] = history
                                }
                            }
                            let now = ContinuousClock.now
                            let timestamp = Date.now
                            let logging = channelActivity.policy != .off && snapshot.receiving && !snapshot.rfOverload
                            if !logging { observations.removeAll() }
                            lastStrong = lastStrong.filter { $0.value.time.duration(to: now) < .seconds(2) }
                            var levels = activityLevels
                            for band in segment {
                                let readings = band.levels(in: snapshot)
                                // Use fresh channel power, before the display's two-second peak hold.
                                if logging && fresh {
                                    for channel in band.channels {
                                        let hz = channel.frequency
                                        let active = readings[hz].map { $0 >= ActivityBand.activeThreshold }
                                        if let (period, detected) = observations[hz, default: ChannelActivityObservation()]
                                            .measure(frame: snapshot.frame, active: active, time: timestamp, instant: now) {
                                            channelActivity.note(.init(frequency: hz, mode: service.mode),
                                                                 period: period, active: detected, source: .band,
                                                                 receiverID: receiverID, receiverName: receiverName)
                                        }
                                    }
                                }
                                for (channel, level) in readings {
                                    if level >= ActivityBand.activeThreshold { lastStrong[channel] = (now, level) }
                                    levels[channel] = level
                                }
                            }
                            // Expire old readings from bands we have temporarily tuned away from.
                            levels = levels.mapValues { min($0, ActivityBand.activeThreshold - 0.1) }
                            for (channel, reading) in lastStrong { levels[channel] = reading.level }
                            activityLevels = levels
                            try await pause(0.1)
                        } while segments.count == 1 || ContinuousClock.now < deadline
                    }
                }
            } catch is CancellationError {
                activityStatus = "Monitoring paused"
            } catch {
                SkywaveLog.failure(.scan, "\(service.rawValue) activity monitor failed.", error)
                activityError[service] = error.localizedDescription
            }
            if background != nil || changingListeningAntenna {
                radio.stop()
                await radio.waitUntilStopped()
            }
            if changingListeningAntenna { radio.setAntenna(previousAntenna) }
            if background == nil && (activityListenFrequency == nil || input != nil) {
                _ = radio.scanTune(saved.frequency, mode: saved.mode)
                radio.selectHDProgram(saved.program)
                if saved.running && restoreDeskPlayback {
                    if !radio.snapshot().running { radio.start(device: device.id, frequency: saved.frequency) }
                } else {
                    radio.stop()
                    await radio.waitUntilStopped()
                }
            }
            let requested = activityListenFrequency
            activityListenFrequency = nil
            radio.setScanMuted(false)
            if background == nil { radio.suspendDeskControls(false) }
            activeBand = nil
            primaryScanning = false
            backgroundScanReceiver = nil
            activityLevels = [:]
            activityWaterfalls = [:]
            task = nil
            if let requested {
                listenOnChannel(requested, mode: service.mode, owner: service.rawValue, receiverID: device.id, antenna: input)
            }
        }
    }

    func findWeatherStation(frequencies: [UInt32] = FMScanSignal.frequencies,
                            lockSeconds: Double = 8, weatherSeconds: Double = 120,
                            persist: Bool = true, receiverID: UInt32? = nil) {
        guard !scanning else { return }
        guard let device = receiverForService(receiverID, compatible: { device in
            frequencies.allSatisfy { receptionIssue($0, mode: .hdRadio, receiver: device) == nil }
        }) else {
            weatherSearchStatus = "Choose a receiver and antenna input that can tune HD Radio."
            return
        }
        let background = serviceRadio(device)
        let radio = background ?? self.radio
        primaryScanning=true; activeBand = .weather; weatherSearchProgress=0
        backgroundScanReceiver = background == nil ? nil : device
        let saved=radio.settings()
        radio.setScanMuted(true)
        if background == nil { radio.suspendDeskControls(true) }
        task=Task { [self] in
            var found=false
            defer {
                if !found && background == nil {
                    _ = radio.scanTune(saved.frequency,mode:saved.mode)
                    radio.selectHDProgram(saved.program)
                    if saved.running && restoreDeskPlayback {
                        if !radio.snapshot().running { radio.start(device: device.id, frequency: saved.frequency) }
                    } else {
                        radio.stop()
                    }
                }
                radio.setScanMuted(false)
                if background == nil { radio.suspendDeskControls(false) }
                primaryScanning=false; activeBand=nil; backgroundScanReceiver=nil; task=nil
            }
            do {
                for (index,frequency) in frequencies.enumerated() {
                    try Task.checkCancellation()
                    let label=String(format:"%.1f MHz",Double(frequency)/1_000_000)
                    weatherSearchStatus="Checking HD at \(label) · \(index+1) of \(frequencies.count)"
                    let epoch=radio.scanTune(frequency,mode:.hdRadio)
                    if index==0 && !saved.running { radio.start(device:device.id,frequency:frequency) }
                    _ = try await sample(epoch:epoch,seconds:5,receiver:radio)
                    var deadline=ContinuousClock.now + .seconds(lockSeconds)
                    var locked=false
                    while ContinuousClock.now < deadline {
                        try Task.checkCancellation()
                        let state=radio.snapshot()
                        guard state.running && state.tuneEpoch==epoch else { throw RadioError.message("Receiver interrupted during weather search") }
                        if !state.hd.weather.frames.isEmpty {
                            found=true; weatherPreset=frequency
                            if persist { UserDefaults.standard.set(Int(frequency),forKey:"HDWeatherStation") }
                            if background == nil { tuneRequest=ReceiverTuneRequest(frequency:frequency,mode:.hdRadio) }
                            weatherSearchStatus="Weather image received at \(label) · station saved"
                            weatherSearchProgress=1
                            if background != nil {
                                while true {
                                    try await pause(0.25)
                                    _ = try measurementSnapshot(epoch: epoch, receiver: radio)
                                }
                            }
                            return
                        }
                        if state.hd.synchronized && !locked {
                            locked=true
                            deadline=ContinuousClock.now + .seconds(weatherSeconds)
                        }
                        if locked {
                            let remaining=max(0,Int(ContinuousClock.now.duration(to:deadline).components.seconds))
                            weatherSearchStatus="Watching \(label) for weather · \(remaining)s left · \(index+1) of \(frequencies.count)"
                        }
                        try await pause(0.1)
                    }
                    weatherSearchProgress=Double(index+1)/Double(frequencies.count)
                }
                weatherSearchStatus="No image received in this search. Slow data or weak reception may need a longer manual dwell."
            } catch is CancellationError {
                weatherSearchStatus=background == nil ? "Weather search stopped · previous tuning restored" : "Weather reception stopped."
            } catch {
                SkywaveLog.failure(.scan, "HD Radio weather search failed.", error)
                weatherSearchStatus="Weather search ended: \(error.localizedDescription)"
            }
            if background != nil {
                radio.stop()
                await radio.waitUntilStopped()
            }
        }
    }
    func startScan(threshold: Float, rdsSeconds: Double, receiverID: UInt32? = nil) {
        startBand(.fm, threshold: threshold, rdsSeconds: rdsSeconds, receiverID: receiverID)
    }
    func startAMScan(threshold: Float, receiverID: UInt32? = nil) {
        startBand(.am, threshold: threshold, rdsSeconds: 0, receiverID: receiverID)
    }
    func receiverForBroadcastScan(_ band: ScanBand, requestedID: UInt32?) -> RadioDevice? {
        let mode: ReceiverMode = band == .fm ? .broadcastFM : .broadcastAM
        let frequencies = band == .fm ? FMScanSignal.frequencies : AMScanSignal.frequencies
        return receiverForService(requestedID) { device in
            frequencies.allSatisfy { receptionIssue($0, mode: mode, receiver: device) == nil }
        }
    }
    private func status(_ text: String, band: ScanBand) { if band == .fm { scanStatus=text } else { amStatus=text } }
    private func startBand(_ band: ScanBand, threshold: Float, rdsSeconds: Double, receiverID: UInt32?) {
        guard !scanning else { return }
        guard let device = receiverForBroadcastScan(band, requestedID: receiverID) else {
            status("Choose a receiver and antenna input that can scan this band.", band: band)
            return
        }
        let background = serviceRadio(device)
        let radio = background ?? self.radio
        let completion = background == nil ? " · previous receiver settings restored" : ""
        if band == .fm { results=[]; progress=0 } else { amResults=[]; amProgress=0 }
        startMeasurementScan(band, measureRF: false, receiver: background, backgroundDevice: background == nil ? nil : device) { [self] in
            do {
                let frequencies = band == .fm ? FMScanSignal.frequencies : AMScanSignal.frequencies
                for (index,frequency) in frequencies.enumerated() {
                    try Task.checkCancellation()
                    let label = band == .fm ? String(format:"%.1f MHz",Double(frequency)/1_000_000) : "\(frequency/1000) kHz"
                    status("Scanning \(label) · \(index+1) of \(frequencies.count)",band:band)
                    let initial = try await tuneForMeasurement(frequency, mode: band == .fm ? .broadcastFM : .broadcastAM,
                                                               receiver: radio, device: device)
                    let epoch = initial.tuneEpoch
                    var margins:[Float]=[], latest=radio.snapshot(), pilot=false
                    for _ in 0..<8 {
                        try await pause(0.1)
                        latest=radio.snapshot()
                        guard latest.running && latest.tuneEpoch == epoch else { throw RadioError.message("Receiver interrupted during scan") }
                        margins.append(band == .fm ? FMScanSignal.margin(latest.spectrum) : latest.carrierMargin)
                        pilot = band == .fm && (pilot || latest.stereoLocked)
                    }
                    let margin=margins.sorted()[margins.count/2]
                    if band == .am {
                        if margin >= threshold { amResults.append(FMScanResult(id:frequency,margin:margin,pilot:false,rds:RDSInfo())) }
                        amProgress=Double(index+1)/Double(frequencies.count)
                        continue
                    }
                    if margin >= threshold || latest.rds.pi != nil || pilot {
                        let row=results.count
                        results.append(FMScanResult(id:frequency,margin:margin,pilot:pilot,rds:latest.rds))
                        status("Reading RDS at \(label)…",band:band)
                        let deadline=ContinuousClock.now + .seconds(rdsSeconds)
                        while ContinuousClock.now < deadline {
                            if !latest.rds.station.isEmpty && !latest.rds.text.isEmpty { break }
                            try await pause(0.1)
                            latest=radio.snapshot()
                            guard latest.running && latest.tuneEpoch == epoch else { throw RadioError.message("Receiver interrupted during RDS collection") }
                            pilot = pilot || latest.stereoLocked
                            results[row]=FMScanResult(id:frequency,margin:margin,pilot:pilot,rds:latest.rds)
                        }
                    }
                    progress=Double(index+1)/Double(frequencies.count)
                }
                let count = band == .fm ? results.count : amResults.count
                status("Scan complete · \(count) candidates\(completion)",band:band)
            } catch is CancellationError {
                status("Scan stopped · candidates kept\(completion)",band:band)
            } catch {
                SkywaveLog.failure(.scan, "\(band.logName) scan failed.", error)
                status("Scan ended: \(error.localizedDescription)", band: band)
            }
        }
    }
}

extension RadioSession {
    // Normal tuning can change frequency or mode without changing the scan epoch.
    private struct DeskObservation {
        let engine: ObjectIdentifier
        let epoch: Int
        let profile: DiscoveryFleet.ReceptionProfile
        let channel: ActivityHistoryChannel
        var frame: Int?
        var measuredAt: ContinuousClock.Instant?
        var interval = ChannelActivityObservation()
    }

    /// Start once on the app session. Window layout and the number of connected
    /// listeners must have no effect on the number of observation streams.
    func startDeskActivityLogging() {
        guard deskActivityTask == nil else { return }
        deskActivityTask = Task { [weak self] in
            while !Task.isCancelled, let sampling = self?.sampleDeskActivity() {
                do { try await Task.sleep(for: .milliseconds(sampling ? 100 : 500)) }
                catch { return }
            }
        }
    }

    @discardableResult
    func sampleDeskActivity(at time: Date = .now, instant: ContinuousClock.Instant = .now) -> Bool {
        guard channelActivity.policy == .automatic else {
            deskObservations.removeAll()
            channelActivity.updateLiveDesk([])
            return false
        }
        // Mac playback and one or more phones may share a single receiver.
        // Explicit assignments supersede any saved Desk playback on that SDR.
        var routes: [String: (RadioDevice, any ScanRadio)] = [:]
        if keepsDeskPlayback {
            if !listeningBusy, let device = selectedReceiverIdentity {
                routes[device.physicalIdentity] = (device, radio)
            }
            for route in deskReceiverSessions.values where route.requestedPlayback && !route.closing {
                routes[route.device.physicalIdentity] = (route.device, route.radio)
            }
        }
        for route in phoneReceiverSessions.values where !route.closing && !route.owners.isEmpty {
            routes[route.device.physicalIdentity] = (route.device, route.radio)
        }
        for band in receiverActivities {
            guard let device = assignedReceiver(for: band) else { continue }
            if case .channel = band, let engine = usesSpareReceiver(for: band) ? backgroundRadio : radio {
                routes[device.physicalIdentity] = (device, engine)
            } else {
                routes[device.physicalIdentity] = nil
            }
        }
        for lease in externalReceiverReservations { routes[lease.device.physicalIdentity] = nil }

        var next: [String: DeskObservation] = [:]
        var live: Set<ActivityHistoryChannel> = []
        for (key, (device, engine)) in routes {
            let snapshot = engine.snapshot()
            guard snapshot.receiving, !snapshot.replaying, snapshot.streamFailure == nil,
                  snapshot.mode != .adsb, snapshot.mode != .ais,
                  snapshot.deskGainDevice == nil || snapshot.deskGainDevice == device.id else { continue }
            let settings = engine.settings()
            guard settings.running, settings.frequency == snapshot.tunedFrequency, settings.mode == snapshot.mode else { continue }
            let channel = PinnedStation.ID(frequency: snapshot.tunedFrequency, mode: snapshot.mode)
            let identity = ObjectIdentifier(engine as AnyObject)
            let prior = deskObservations[key]
            let profile = discoveryFleet.receptionProfile(for: device, cached: prior?.profile)
            var visit: DeskObservation
            if let previous = prior, previous.engine == identity, previous.profile == profile,
               previous.epoch == snapshot.tuneEpoch, previous.channel.frequency == channel.frequency,
               previous.channel.mode == channel.mode {
                visit = previous
            } else {
                let id = ActivityHistoryChannel.profiledReceiverID(device.discoveryKey, setup: profile.setup)
                let source = ActivityHistoryChannel(frequency: channel.frequency, mode: channel.mode, source: .desk,
                                                    receiverID: id, receiverName: device.discoveryLabel + " · " + profile.setup.label)
                visit = DeskObservation(engine: identity, epoch: snapshot.tuneEpoch, profile: profile, channel: source)
                // Switching profiles does not retune. Never reuse the old
                // frame or bridge a measurement across an antenna change.
                if prior?.engine == identity, prior?.profile != profile { visit.frame = prior?.frame }
            }
            if visit.frame != snapshot.frame {
                visit.frame = snapshot.frame
                if let (period, active) = visit.interval.measure(frame: snapshot.frame, active: Self.deskSignal(snapshot),
                                                                time: time, instant: instant) {
                    channelActivity.note(channel, period: period, active: active, source: .desk,
                                         receiverID: visit.channel.receiverID, receiverName: visit.channel.receiverName)
                    visit.measuredAt = instant
                } else { visit.measuredAt = nil }
            }
            if let last = visit.measuredAt, last.duration(to: instant) <= ChannelActivityObservation.freshness {
                live.insert(visit.channel)
            }
            next[key] = visit
        }
        deskObservations = next
        channelActivity.updateLiveDesk(live)
        return !next.isEmpty
    }

    /// Reuse already-published live spectrum. Enabling scan measurement mode
    /// would interrupt replay capture, wide capture and the phone audio relay.
    private static func deskSignal(_ snapshot: RadioSnapshot) -> Bool? {
        let wide = snapshot.mode == .broadcastFM
        // An overloaded front end makes power estimates unreliable. An
        // independent decoder lock still confirms the tuned broadcast.
        if wide, snapshot.stereoLocked || (snapshot.rds.receiving && snapshot.rds.pi != nil) { return true }
        if snapshot.mode == .hdRadio && snapshot.hd.synchronized { return true }
        guard !snapshot.rfOverload else { return nil }
        if snapshot.mode == .hdRadio { return false }
        guard let reading = RFReading.measure(wide ? snapshot.spectrum : snapshot.activitySpectrum,
                                              rate: snapshot.inputRate, offset: snapshot.tunerOffset,
                                              wide: wide, sideband: snapshot.mode.sideband),
              reading.margin.isFinite else { return nil }
        return reading.margin >= 14 // Same starting threshold as Scan My Pins.
    }
}

enum ScanBand: Hashable {
    case fm, am, weather, pins, antenna, fullFM, cellular, aircraft, wspr, ftDigital, ais, navtex, aprs, weatherFax, rtty, meshtastic, aviationWeather, hfAviation
    case activity(ActivityService), channel(String), noaaWeather(Int)

    func canListenAlongside(_ other: ScanBand) -> Bool {
        self != other && supportsIndependentReception && other.supportsIndependentReception
    }

    var supportsIndependentReception: Bool {
        switch self {
        case .aircraft, .wspr, .ftDigital, .ais, .navtex, .aprs, .weatherFax, .rtty, .meshtastic, .noaaWeather, .aviationWeather, .hfAviation, .channel: true
        default: false
        }
    }

    var isWeatherVoiceReception: Bool {
        switch self { case .aviationWeather, .noaaWeather: true; default: false }
    }

    var logName: String {
        switch self {
        case .channel: "Channel reception"
        case .noaaWeather(let channel): "NOAA WX\(channel) reception"
        case .aviationWeather: "Aviation WX reception"
        case .hfAviation: "HF Aviation reception"
        case .activity(let service): "\(service.rawValue) activity monitor"
        default: String(describing: self)
        }
    }
}
struct AMScanSignal {
    static let frequencies: [UInt32] = (0..<117).map { 540_000+UInt32($0)*10_000 }
    // 8192-point FFT: 250 Hz bins. Carrier is 128 kHz below tuner center.
    static func margin(_ bins: [Float]) -> Float {
        guard bins.count == 8192 else { return 0 }
        let center=3584
        let carrier=bins[(center-1)...(center+1)].max()!
        let floor = ((20...36).flatMap { [bins[center-$0],bins[center+$0]] }).sorted()[17]
        return max(0,carrier-floor)
    }
}
