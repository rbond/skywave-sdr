import Foundation
import Combine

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

struct PinnedStation: Codable, Identifiable {
    static let frequencyRange: ClosedRange<UInt32> = 500_000...1_766_000_000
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
        if mode == .broadcastAM && frequency.isMultiple(of: 1_000) { return "\(frequency / 1_000) kHz" }
        return "\(frequencyMHz) MHz"
    }
}

@MainActor
final class RadioSession: ObservableObject {
    let radio: any ScanRadio
    private let preferences: UserDefaults
    private static let activeProfileKey = "ActiveLocationProfile"
    private var pinDatabase: PinnedStationDatabase?
    @Published private(set) var locationProfiles: [LocationProfile] = []
    @Published private(set) var activeProfileID = LocationProfile.defaultID
    @Published private(set) var pinnedStations: [PinnedStation] = []
    @Published private(set) var pinError: String?

    var activeProfile: LocationProfile? { locationProfiles.first { $0.id == activeProfileID } }

    init(radio: any ScanRadio = RTLRadio(), preferences: UserDefaults = .standard, pinDatabaseURL: URL? = nil,
         transmissionFolder: URL? = nil, channelActivityURL: URL? = nil) {
        self.radio = radio
        self.preferences = preferences
        transmissionInbox = TransmissionInbox(folder: transmissionFolder)
        channelActivity = ChannelActivityLog(url: channelActivityURL,
                                             inMemory: pinDatabaseURL != nil && channelActivityURL == nil)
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
        guard let mhz = Double(input), mhz.isFinite, (0.5...1766).contains(mhz) else {
            throw RadioError.message("Enter a frequency from 0.5 to 1766 MHz.")
        }
        let station = PinnedStation(frequency: UInt32((mhz * 1_000_000).rounded()), mode: mode, name: name)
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
    @Published var volume=0.25 { didSet { radio.setAudio(volume:Float(volume),muted:muted) } }
    @Published var muted=false { didSet { radio.setAudio(volume:Float(volume),muted:muted) } }
    @Published var personalSquelch=0.0 { didSet { radio.setPersonalSquelch(Float(personalSquelch)) } }
    @Published var cbSquelch=0.0 { didSet { radio.setCBSquelch(Float(cbSquelch)) } }
    @Published var scanning = false
    @Published var activeBand: ScanBand?
    @Published var amResults: [FMScanResult] = []
    @Published var amStatus = "Ready · US AM band: 540–1700 kHz, 10 kHz steps"
    @Published var amProgress = 0.0
    @Published var scanStatus = "Ready · US FM band: 88.1–107.9 MHz, 200 kHz steps"
    @Published var progress = 0.0
    @Published var results: [FMScanResult] = []
    @Published var selectedDevice: UInt32 = 0
    @Published var tuneRequest: ReceiverTuneRequest?
    @Published var weatherSearchStatus = "Ready to search the US FM band for weather images."
    @Published var weatherSearchProgress = 0.0
    @Published var weatherPreset: UInt32? = {
        let value=UserDefaults.standard.integer(forKey:"HDWeatherStation")
        return (88_100_000...107_900_000).contains(value) ? UInt32(value):nil
    }()
    private var task: Task<Void,Never>?
    @Published private(set) var externalReceiverName: String?
    private var externalReceiverRestore: (() -> Void)?

    func releaseForExternalReceiver(_ name: String) async -> Bool {
        guard !scanning, !Task.isCancelled else { return false }
        let saved = radio.settings()
        let device = selectedDevice
        scanning = true
        externalReceiverName = name
        externalReceiverRestore = { [radio] in
            guard saved.running else { return }
            radio.tune(saved.frequency, mode: saved.mode)
            radio.selectHDProgram(saved.program)
            radio.start(device: device, frequency: saved.frequency)
        }
        if saved.running {
            radio.stop()
            await radio.waitUntilStopped()
        }
        if Task.isCancelled {
            restoreAfterExternalReceiver()
            return false
        }
        return true
    }

    func restoreAfterExternalReceiver() {
        guard let restore = externalReceiverRestore else { return }
        externalReceiverRestore = nil
        restore()
        externalReceiverName = nil
        scanning = false
    }

    @Published private(set) var wsprReceiverStatus = "Choose an amateur band and start listening."
    @Published private(set) var navtexReceiverStatus = "Start listening for NAVTEX broadcasts on 518 kHz."
    @Published private(set) var aisStatus = "Start tracking to listen on both AIS channels."
    @Published private(set) var aprsStatus = "Start listening for APRS packets on 144.390 MHz."
    @Published private(set) var weatherFaxStatus = "Start listening for a shortwave chart."

    func startAPRSListening(onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        startDigitalReception(.aprs, frequency: APRSDecoder.frequency, mode: .amateurFM, status: \.aprsStatus,
                              receiving: "Listening for APRS packets on 144.390 MHz.", onAudio: onAudio)
    }

    func stopAPRSListening() {
        if activeBand == .aprs { cancelScan() }
    }

    func startWeatherFax(frequency: UInt32, onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        startDigitalReception(.weatherFax, frequency: frequency, mode: .amateurUSB, status: \.weatherFaxStatus,
                              receiving: "Listening for a chart’s phasing signal.", onAudio: onAudio)
    }

    func stopWeatherFax() {
        if activeBand == .weatherFax { cancelScan() }
    }

    func startWSPRListening(frequency: UInt32, onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        startDigitalReception(.wspr, frequency: frequency, mode: .amateurUSB, status: \.wsprReceiverStatus,
                              receiving: "Receiving WSPR audio. Decodes use two-minute UTC slots.", onAudio: onAudio)
    }

    func stopWSPRListening() {
        if activeBand == .wspr { cancelScan() }
    }

    func startNAVTEXListening(onAudio: @escaping @Sendable ([Float], Date) -> Void) -> Bool {
        // The 518 kHz signal is centered at 1700 Hz in the upper-sideband audio passband.
        startDigitalReception(.navtex, frequency: NAVTEXDecoder.dialFrequency, mode: .amateurUSB, status: \.navtexReceiverStatus,
                              receiving: "Listening for NAVTEX on 518 kHz.", onAudio: onAudio)
    }

    func stopNAVTEXListening() {
        if activeBand == .navtex { cancelScan() }
    }

    func startAISTracking() {
        _ = startDigitalReception(.ais, frequency: AISSignalDecoder.frequency, mode: .ais, status: \.aisStatus,
                                  receiving: "Listening for ships on AIS 1 and AIS 2.")
    }

    func stopAISTracking() {
        if activeBand == .ais { cancelScan() }
    }

    private func startDigitalReception(_ band: ScanBand, frequency: UInt32, mode: ReceiverMode,
                                       status: ReferenceWritableKeyPath<RadioSession, String>, receiving: String,
                                       onAudio: (@Sendable ([Float], Date) -> Void)? = nil) -> Bool {
        guard !scanning else {
            self[keyPath: status] = "Stop the current receiver activity before starting."
            return false
        }
        guard !radio.snapshot().devices.isEmpty else {
            self[keyPath: status] = "Connect an RTL-SDR and refresh the device list."
            radio.discover()
            return false
        }
        self[keyPath: status] = "Tuning the receiver…"
        startMeasurementScan(band, measureRF: false) { [self] in
            defer { if onAudio != nil { radio.clearAudioTap() } }
            do {
                let initial = try await tuneForMeasurement(frequency, mode: mode)
                if let onAudio { radio.setAudioTap(epoch: initial.tuneEpoch, receive: onAudio) }
                self[keyPath: status] = receiving
                while true {
                    try await pause(0.25)
                    _ = try measurementSnapshot(epoch: initial.tuneEpoch)
                }
            } catch is CancellationError {
                self[keyPath: status] = "Reception stopped · previous tuning restored."
            } catch {
                self[keyPath: status] = error.localizedDescription
            }
        }
        return true
    }

    func cancelScan() { task?.cancel() }
    func listen(_ frequency: UInt32, mode: ReceiverMode = .broadcastFM) {
        guard !scanning else { return }
        tuneRequest = ReceiverTuneRequest(frequency:frequency,mode:mode)
        radio.tune(frequency,mode:mode)
        if !radio.snapshot().running { radio.start(device:selectedDevice,frequency:frequency) }
    }
    private func pause(_ seconds: Double) async throws {
        try await Task.sleep(for:.seconds(seconds))
    }
    private func sample(epoch: Int, seconds: Double) async throws -> RadioSnapshot {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let state=radio.snapshot()
            if !state.running { throw RadioError.message(state.status) }
            if state.tuneEpoch == epoch && !state.spectrum.isEmpty { return state }
            try await pause(0.05)
        }
        throw RadioError.message("Timed out waiting for receiver samples")
    }
    let transmissionInbox: TransmissionInbox
    let channelActivity: ChannelActivityLog
    @Published private(set) var pinScanStatus = "Choose pins to scan."
    @Published private(set) var pinScanHit: PinnedStation.ID?
    @Published private(set) var antennaStatus = "Run A with your first antenna."
    @Published private(set) var antennaProgress = 0.0
    private var antennaDevice: UInt32?
    @Published private(set) var antennaTargets: [AntennaTarget] = []
    @Published private(set) var antennaA: [PinnedStation.ID: RFReading] = [:]
    @Published private(set) var antennaB: [PinnedStation.ID: RFReading] = [:]

    @Published private(set) var fullFMSpectrum: FullFMSpectrum?
    @Published private(set) var fullFMStatus = "Refresh to capture the FM band."
    @Published private(set) var fullFMProgress = 0.0
    @Published private(set) var aircraftStatus = "Start tracking to listen for aircraft on 1090 MHz."
    private var recentAircraft: [UInt32: AircraftTrack] = [:]

    func recentAircraft(at address: UInt32) -> AircraftTrack? {
        guard let track = recentAircraft[address], Date().timeIntervalSince(track.lastSeen) < 3_600 else { return nil }
        return track
    }

    func startAircraftTracking() {
        guard !scanning else { return }
        guard !radio.snapshot().devices.isEmpty else {
            aircraftStatus = "Connect an RTL-SDR and check the device list."
            return
        }
        aircraftStatus = "Tuning to 1090 MHz…"
        startMeasurementScan(.aircraft, measureRF: false) { [self] in
            defer {
                let snapshot = radio.snapshot()
                if snapshot.mode == .adsb, !snapshot.aircraft.isEmpty {
                    recentAircraft = Dictionary(uniqueKeysWithValues: snapshot.aircraft.map { ($0.id, $0) })
                }
            }
            do {
                let initial = try await tuneForMeasurement(AircraftSignalDecoder.frequency, mode: .adsb)
                aircraftStatus = "Listening for ADS-B on 1090 MHz."
                while true {
                    try await pause(0.25)
                    _ = try measurementSnapshot(epoch: initial.tuneEpoch)
                }
            } catch is CancellationError {
                aircraftStatus = "Tracking stopped · previous tuning restored."
            } catch {
                aircraftStatus = error.localizedDescription
            }
        }
    }

    func stopAircraftTracking() {
        if activeBand == .aircraft { cancelScan() }
    }

    func refreshFullFMSpectrum() {
        guard !scanning else { return }
        guard !radio.snapshot().devices.isEmpty else {
            fullFMStatus = "Connect a receiver and refresh the device list."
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
                    let first = try await tuneForMeasurement(slice.center, mode: .broadcastFM)
                    var frames: [[Float]] = []
                    var lastFrame = first.frame
                    let deadline = ContinuousClock.now + .seconds(2)
                    while frames.count < 3 && ContinuousClock.now < deadline {
                        try await pause(0.08)
                        let reading = try measurementSnapshot(epoch: first.tuneEpoch)
                        guard reading.frame != lastFrame else { continue }
                        guard reading.inputRate == 2_048_000, reading.spectrum.count == 256 else {
                            throw RadioError.message("Unexpected spectrum format during the sweep.")
                        }
                        lastFrame = reading.frame
                        frames.append(reading.spectrum)
                    }
                    guard frames.count == 3 else { throw RadioError.message("Timed out waiting for FM sweep samples.") }
                    for bin in slice.source {
                        stitched.append(frames.map { $0[bin] }.sorted()[1])
                    }
                    fullFMProgress = Double(index + 1) / Double(FullFMSpectrum.slices.count)
                }
                let captured = Date()
                fullFMSpectrum = FullFMSpectrum(bins: stitched, capturedAt: captured, duration: captured.timeIntervalSince(started))
                fullFMStatus = "Snapshot ready · previous tuning restored."
            } catch is CancellationError {
                fullFMStatus = "Sweep stopped · previous tuning restored."
            } catch {
                fullFMStatus = error.localizedDescription
            }
        }
    }

    private func startMeasurementScan(_ band: ScanBand, measureRF: Bool = true, operation: @escaping @MainActor () async -> Void) {
        let saved = radio.settings()
        scanning = true
        activeBand = band
        radio.setScanMuted(true)
        radio.setRFMeasurement(measureRF)
        task = Task { [self] in
            defer {
                radio.selectHDProgram(saved.program)
                _ = radio.scanTune(saved.frequency, mode: saved.mode)
                if !saved.running { radio.stop() }
                radio.setRFMeasurement(false)
                radio.setScanMuted(false)
                pinScanHit = nil
                activeBand = nil
                scanning = false
                task = nil
            }
            await operation()
        }
    }

    private func tuneForMeasurement(_ frequency: UInt32, mode: ReceiverMode) async throws -> RadioSnapshot {
        try Task.checkCancellation()
        let epoch = radio.scanTune(frequency, mode: mode)
        if !radio.snapshot().running { radio.start(device: selectedDevice, frequency: frequency) }
        return try await sample(epoch: epoch, seconds: 5)
    }

    private func measurementSnapshot(epoch: Int) throws -> RadioSnapshot {
        try Task.checkCancellation()
        let snapshot = radio.snapshot()
        guard snapshot.running, snapshot.tuneEpoch == epoch else {
            throw RadioError.message("The receiver stopped during the scan.")
        }
        return snapshot
    }

    func scanPins(_ stations: [PinnedStation], priority: Set<PinnedStation.ID>, threshold: Float,
                  recordActivity: Bool = false) {
        guard !scanning, !stations.isEmpty else { return }
        guard !radio.snapshot().devices.isEmpty else {
            pinScanStatus = "Connect a receiver and refresh the device list."
            return
        }
        let regular = stations.filter { !priority.contains($0.id) }
        let preferred = stations.filter { priority.contains($0.id) }
        // Visit priority channels twice per rotation, with other channels between passes when possible.
        let middle = (regular.count + 1) / 2
        let rotation = preferred + Array(regular.prefix(middle)) + preferred + Array(regular.dropFirst(middle))
        pinScanStatus = "Starting pinned scan…"
        startMeasurementScan(.pins) { [self] in
            radio.setTransmissionCapture(recordActivity)
            defer {
                radio.setTransmissionCapture(false)
                channelActivity.flushAfterScan()
            }
            do {
                radio.selectHDProgram(0)
                while true {
                    for station in rotation {
                        pinScanStatus = "Checking \(station.name) · \(station.frequencyLabel)"
                        let initial = try await tuneForMeasurement(station.frequency, mode: station.mode)
                        var observation = ChannelActivityObservation()
                        @MainActor func observe(_ snapshot: RadioSnapshot, active: Bool) {
                            let hasMeasurement = snapshot.rfReading != nil || snapshot.mode == .hdRadio ||
                                (snapshot.mode == .broadcastFM && active)
                            if let (period, detected) = observation.measure(frame: snapshot.frame, active: hasMeasurement ? active : nil) {
                                channelActivity.note(station.id, period: period, active: detected)
                            }
                        }
                        observe(initial, active: pinIsActive(initial, threshold: threshold))
                        let deadline = ContinuousClock.now + .seconds(station.mode == .hdRadio ? 6 : 0.6)
                        var hits = 0
                        var lastFrame: Int?
                        while ContinuousClock.now < deadline && hits < 2 {
                            let snapshot = try measurementSnapshot(epoch: initial.tuneEpoch)
                            if snapshot.frame != lastFrame {
                                lastFrame = snapshot.frame
                                let active = pinIsActive(snapshot, threshold: threshold)
                                observe(snapshot, active: active)
                                hits = active ? hits + 1 : 0
                            }
                            if hits < 2 { try await pause(0.08) }
                        }
                        guard hits >= 2 else { continue }
                        try await listenToPinnedHit(station, epoch: initial.tuneEpoch,
                                                    threshold: threshold - 3, record: recordActivity, observe: observe)
                    }
                }
            } catch is CancellationError {
                pinScanStatus = "Scan stopped · previous tuning restored."
            } catch {
                pinScanStatus = error.localizedDescription
            }
        }
    }

    private func listenToPinnedHit(_ station: PinnedStation, epoch: Int, threshold: Float, record: Bool,
                                   observe: @MainActor (RadioSnapshot, Bool) -> Void) async throws {
        let capture = record ? radio.transmissionCapture(epoch: epoch) : nil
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
        let action = capture == nil ? "Listening" : "Recording"
        pinScanStatus = "\(action) · \(station.name) · \(station.frequencyLabel)"
        radio.setScanMuted(false)
        defer {
            // Detach first so a final complete segment cannot arrive between the drain and finish.
            let partial = capture?.finish()
            saveCompletedSegments()
            if let partial { transmissionInbox.save(partial, station: station, at: segmentStartedAt) }
            radio.setScanMuted(true)
            pinScanHit = nil
        }
        var quietSince: ContinuousClock.Instant?
        while true {
            try await pause(0.1)
            let snapshot = try measurementSnapshot(epoch: epoch)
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

    private func pinIsActive(_ snapshot: RadioSnapshot, threshold: Float) -> Bool {
        if snapshot.mode == .hdRadio { return snapshot.hd.synchronized }
        if snapshot.mode == .broadcastFM,
           snapshot.stereoLocked || (snapshot.rds.receiving && snapshot.rds.pi != nil) { return true }
        return (snapshot.rfReading?.margin ?? -.infinity) >= threshold
    }

    func resetAntennaTest() {
        guard !scanning else { return }
        antennaTargets = []
        antennaA = [:]
        antennaB = [:]
        antennaProgress = 0
        antennaStatus = "Run A with your first antenna."
    }

    func measureAntenna(_ plan: AntennaPlan, second: Bool) {
        guard !scanning else { return }
        guard !radio.snapshot().devices.isEmpty else {
            antennaStatus = "Connect a receiver and refresh the device list."
            return
        }
        guard !second || antennaDevice == selectedDevice else {
            antennaStatus = "Select the same receiver used for run A."
            return
        }
        let targets = second ? antennaTargets : plan.targets(pins: pinnedStations)
        guard !targets.isEmpty, !second || !antennaA.isEmpty else { return }
        if !second {
            antennaTargets = targets
            antennaDevice = selectedDevice
            antennaA = [:]
        }
        antennaB = [:]
        antennaProgress = 0
        let run = second ? "B" : "A"
        startMeasurementScan(.antenna) { [self] in
            do {
                var measurements: [PinnedStation.ID: RFReading] = [:]
                for (index, target) in targets.enumerated() {
                    antennaStatus = "Run \(run) · \(target.name) · \(index + 1) of \(targets.count)"
                    let initial = try await tuneForMeasurement(target.frequency, mode: target.mode)
                    var readings: [RFReading] = []
                    for _ in 0..<5 {
                        try await pause(0.09)
                        let snapshot = try measurementSnapshot(epoch: initial.tuneEpoch)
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

    func listenFromActivity(_ frequency: UInt32, service: ActivityService) {
        if activeBand == .activity(service) {
            activityListenFrequency = frequency
            cancelScan()
        } else {
            listen(frequency, mode: service.mode)
        }
    }

    func monitorActivity(_ service: ActivityService) {
        guard !scanning, !radio.snapshot().devices.isEmpty else { return }
        let saved = radio.settings()
        let bands = service.bands
        // GMRS channel 8–14 and the repeater inputs are measured during the same dwell.
        let segments = service == .gmrs ? [[bands[0]], Array(bands.dropFirst())] : bands.map { [$0] }
        scanning = true
        activeBand = .activity(service)
        activityLevels = [:]
        activityWaterfalls = [:]
        activityStatus = "Acquiring signal…"
        activityError[service] = nil
        activityListenFrequency = nil
        radio.setScanMuted(true)
        task = Task { [self] in
            defer {
                let requested = activityListenFrequency
                activityListenFrequency = nil
                if let requested {
                    _ = radio.scanTune(requested, mode: service.mode)
                    tuneRequest = ReceiverTuneRequest(frequency: requested, mode: service.mode)
                    if !radio.snapshot().running { radio.start(device: selectedDevice, frequency: requested) }
                } else {
                    _ = radio.scanTune(saved.frequency, mode: saved.mode)
                    radio.selectHDProgram(saved.program)
                    if !saved.running { radio.stop() }
                }
                radio.setScanMuted(false)
                scanning = false
                activeBand = nil
                activityLevels = [:]
                activityWaterfalls = [:]
                task = nil
            }
            var lastStrong: [UInt32: (time: ContinuousClock.Instant, level: Float)] = [:]
            var first = true
            do {
                while true {
                    for segment in segments {
                        try Task.checkCancellation()
                        let frequency = segment.map(\.tuneFrequency).max()!
                        activityStatus = segment.map(\.title).joined(separator: " + ")
                        let epoch = radio.scanTune(frequency, mode: service.mode)
                        if first && !saved.running { radio.start(device: selectedDevice, frequency: frequency) }
                        first = false
                        _ = try await sample(epoch: epoch, seconds: 5)
                        let deadline = ContinuousClock.now + .milliseconds(350)
                        var lastWaterfallFrame: Int?
                        repeat {
                            try Task.checkCancellation()
                            let snapshot = radio.snapshot()
                            guard snapshot.running && snapshot.tuneEpoch == epoch else {
                                throw RadioError.message("Receiver interrupted during band monitoring")
                            }
                            if lastWaterfallFrame != snapshot.frame {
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
                            lastStrong = lastStrong.filter { $0.value.time.duration(to: now) < .seconds(2) }
                            var levels = activityLevels
                            for band in segment {
                                for (channel, level) in band.levels(in: snapshot) {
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
                activityError[service] = error.localizedDescription
            }
        }
    }

    func findWeatherStation(frequencies: [UInt32] = FMScanSignal.frequencies,
                            lockSeconds: Double = 8, weatherSeconds: Double = 120,
                            persist: Bool = true) {
        guard !scanning else { return }
        scanning=true; activeBand = .weather; weatherSearchProgress=0
        let saved=radio.settings()
        radio.setScanMuted(true)
        task=Task { [self] in
            var found=false
            defer {
                if !found {
                    _ = radio.scanTune(saved.frequency,mode:saved.mode)
                    radio.selectHDProgram(saved.program)
                    if !saved.running { radio.stop() }
                }
                radio.setScanMuted(false)
                scanning=false; activeBand=nil; task=nil
            }
            do {
                for (index,frequency) in frequencies.enumerated() {
                    try Task.checkCancellation()
                    let label=String(format:"%.1f MHz",Double(frequency)/1_000_000)
                    weatherSearchStatus="Checking HD at \(label) · \(index+1) of \(frequencies.count)"
                    let epoch=radio.scanTune(frequency,mode:.hdRadio)
                    if index==0 && !saved.running { radio.start(device:selectedDevice,frequency:frequency) }
                    _ = try await sample(epoch:epoch,seconds:5)
                    var deadline=ContinuousClock.now + .seconds(lockSeconds)
                    var locked=false
                    while ContinuousClock.now < deadline {
                        try Task.checkCancellation()
                        let state=radio.snapshot()
                        guard state.running && state.tuneEpoch==epoch else { throw RadioError.message("Receiver interrupted during weather search") }
                        if !state.hd.weather.frames.isEmpty {
                            found=true; weatherPreset=frequency
                            if persist { UserDefaults.standard.set(Int(frequency),forKey:"HDWeatherStation") }
                            tuneRequest=ReceiverTuneRequest(frequency:frequency,mode:.hdRadio)
                            weatherSearchStatus="Weather image received at \(label) · station saved"
                            weatherSearchProgress=1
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
                weatherSearchStatus="No image received in this search. Slow data or weak reception may need a longer manual dwell. Previous tuning restored."
            } catch is CancellationError {
                weatherSearchStatus="Weather search stopped · previous tuning restored"
            } catch {
                weatherSearchStatus="Weather search ended: \(error.localizedDescription) · previous tuning restored"
            }
        }
    }
    func startScan(threshold: Float, rdsSeconds: Double) { startBand(.fm,threshold:threshold,rdsSeconds:rdsSeconds) }
    func startAMScan(threshold: Float) { startBand(.am,threshold:threshold,rdsSeconds:0) }
    private func status(_ text: String, band: ScanBand) { if band == .fm { scanStatus=text } else { amStatus=text } }
    private func startBand(_ band: ScanBand, threshold: Float, rdsSeconds: Double) {
        guard !scanning else { return }
        scanning=true; activeBand=band
        if band == .fm { results=[]; progress=0 } else { amResults=[]; amProgress=0 }
        let saved=radio.settings()
        radio.setScanMuted(true)
        task=Task { [self] in
            defer {
                _ = radio.scanTune(saved.frequency,mode:saved.mode)
                radio.selectHDProgram(saved.program)
                if !saved.running { radio.stop() }
                radio.setScanMuted(false)
                scanning=false; activeBand=nil; task=nil
            }
            do {
                let frequencies = band == .fm ? FMScanSignal.frequencies : AMScanSignal.frequencies
                for (index,frequency) in frequencies.enumerated() {
                    try Task.checkCancellation()
                    let label = band == .fm ? String(format:"%.1f MHz",Double(frequency)/1_000_000) : "\(frequency/1000) kHz"
                    status("Scanning \(label) · \(index+1) of \(frequencies.count)",band:band)
                    let epoch=radio.scanTune(frequency,mode:band == .fm ? .broadcastFM : .broadcastAM)
                    if index == 0 && !saved.running { radio.start(device:selectedDevice,frequency:frequency) }
                    _ = try await sample(epoch:epoch,seconds:5)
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
                status("Scan complete · \(count) candidates · previous receiver settings restored",band:band)
            } catch is CancellationError {
                status("Scan stopped · candidates kept · previous receiver settings restored",band:band)
            } catch { status("Scan ended: \(error.localizedDescription)",band:band) }
        }
    }
}

enum ScanBand: Equatable {
    case fm, am, weather, pins, antenna, fullFM, aircraft, wspr, ais, navtex, aprs, weatherFax, activity(ActivityService)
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
