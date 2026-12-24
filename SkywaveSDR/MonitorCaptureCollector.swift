import Foundation

struct MonitorCaptureSettings: Codable, Equatable, Sendable {
    var unknown = false
    var strong = false
    var watched = false
    var watchedAudio = false
    var strongAudio = false
    var training = false
    var trainingIQ = false
    var trainingDetail = false
    var trainingAudio = false
    var trainingPreview = false
    var trainingDigital: Bool?
    var limit = 100
    var clipLimit = 30
    var reserveGB = 2
    var retentionDays = 0

    var audioEnabled: Bool { clipLimit > 0 && (watchedAudio || strongAudio) }
    var enabled: Bool { training || audioEnabled || (limit > 0 && (unknown || strong || watched)) }

    func validate() throws {
        guard (0...500).contains(limit), (0...500).contains(clipLimit),
              (1...100).contains(reserveGB), (0...3650).contains(retentionDays) else {
            throw RadioError.message("Check the capture limits, minimum free space and retention period.")
        }
    }
}

extension DiscoveryFleet {
    /// Reading a stored watchlist must not make the SDR the owner of the
    /// original Desk's legacy watchlist or its Overnight files.
    func monitoringWatches(for device: RadioDevice) -> [HuntWatch] {
        if let hunt = hunts[device.physicalIdentity] { return hunt.watches }
        let stored = savedActivityDefaults
        let key = device.discoveryKey
        let data = stored.watches[stored.owner == key ? "" : key]
        return data.flatMap { try? JSONDecoder().decode([HuntWatch].self, from: $0) } ?? []
    }
}

/// One collector per worker. Preserve the run ID with the data before crossing
/// the journal actor, so a delayed save cannot be attributed to another profile.
@MainActor final class MonitorCaptureCollector {
    private let settings: MonitorCaptureSettings
    private let device: RadioDevice
    private let fleet: DiscoveryFleet
    private let engine: any ScanRadio
    private let recorder: BackgroundMonitorRecorder?
    private let hunting: Bool
    private let threshold: Float
    private let savedWatches: [HuntWatch]
    private let knownChannels: Set<UInt32>
    private var index: HuntIndex?
    private var directory = SpectrumDirectory()
    private var lookup: Task<Void, Never>?
    private var runID: UUID?
    private var epoch: Int?
    private var lastFrame: Int?
    private var lastDate = Date.distantPast
    private var rows = [[Float]]()
    private var rowDates = [Date]()
    private var channelDetector = WaterfallDetector()
    private var lastChannelCheck = Date.distantPast
    private var traces = 0, clips = 0
    private var recent = [PinnedStation.ID: Date]()
    private var trainingRecent = [PinnedStation.ID: Date]()
    private var previousTraining = Date.distantPast
    private var jobs = [UUID: Task<Void, Never>]()
    private var digitalTap: DigitalMonitorTap?
    private var checkedDigital = false
    private var decoding = Set<DigitalMonitorChannel>()
    private var lastDecoded = [DigitalMonitorChannel: Date]()
    private var retryAfter = Date.distantPast
    private(set) var issue: String?

    private struct Capture {
        var entry: SignalDiscovery
        var media: SignalDiscoveryMedia
        let start: Date
        let run: UUID
        let signal: WaterfallSignal
    }
    private var recording: (capture: Capture, buffer: TransmissionCapture, trace: Bool)?
    private var training: (capture: Capture, tap: TrainingTap, seconds: Double)?

    init(plan: ActivityMonitorPlan, device: RadioDevice, fleet: DiscoveryFleet, engine: any ScanRadio,
         recorder: BackgroundMonitorRecorder? = nil) {
        settings = plan.captures ?? MonitorCaptureSettings()
        self.device = device
        self.fleet = fleet
        self.engine = engine
        self.recorder = recorder
        hunting = plan.shortwaveHunting == true
        threshold = plan.threshold
        knownChannels = Set(plan.channels.map(\.frequency))
        savedWatches = settings.enabled ? fleet.monitoringWatches(for: device) : []
        if settings.enabled && settings.unknown {
            let location = fleet.monitoringOptions(for: device).location
            lookup = Task(priority: .utility) { [weak self] in
                let catalog = await SignalLibrary.shared.load()
                let guide = await ShortwaveSchedule.cached()
                let local = await SpectrumDirectory.load(near: location)
                guard !Task.isCancelled else { return }
                self?.index = HuntIndex(catalog: catalog, schedule: guide)
                self?.directory = local
            }
        }
    }

    private func frame(_ sample: RadioSnapshot, run: BackgroundMonitorRun, at date: Date) -> Bool {
        let bins = sample.activitySpectrum.isEmpty ? sample.spectrum : sample.activitySpectrum
        if runID != run.id {
            endVisit()
            runID = run.id
            traces = 0
            clips = 0
            recent.removeAll()
            trainingRecent.removeAll()
            previousTraining = .distantPast
        }
        if epoch != sample.tuneEpoch || rows.first?.count != bins.count ||
            !(0...1.5).contains(date.timeIntervalSince(lastDate)) {
            endVisit()
            epoch = sample.tuneEpoch
            if run.isBandDiscovery && settings.audioEnabled {
                engine.transmissionCapture(epoch: sample.tuneEpoch)?.clearPreRoll()
            }
        }
        guard lastFrame != sample.frame else { return false }
        guard sample.receiving, !sample.replaying, !sample.rfOverload, sample.streamFailure == nil,
              sample.mode == run.mode, sample.tunedFrequency == run.frequency,
              sample.inputRate == sample.mode.radioRate, sample.tunerOffset == sample.mode.tunerOffset,
              bins.count >= 256, bins.allSatisfy(\.isFinite) else {
            endVisit()
            return false
        }
        lastFrame = sample.frame
        lastDate = date
        rows.insert(bins, at: 0)
        rowDates.insert(date, at: 0)
        if rows.count > 64 {
            rows.removeLast()
            rowDates.removeLast()
        }
        if let recording, date.timeIntervalSince(recording.capture.start) >= 10 { finishAudio() }
        if let training, date.timeIntervalSince(training.capture.start) >= training.seconds { finishTraining() }
        return true
    }

    func band(_ sample: RadioSnapshot, run: BackgroundMonitorRun, detector: BackgroundBandDetector, at date: Date) {
        guard settings.enabled else { return }
        guard detector.valid else { endVisit(); return }
        guard frame(sample, run: run, at: date) else { return }
        if settings.training && settings.trainingDigital == true && !checkedDigital {
            beginDigital(sample, run: run)
        }
        for (frequency, signal) in detector.captureSignals.sorted(by: { $0.value.margin > $1.value.margin }) {
            consider(signal, frequency: frequency, row: detector.captureRow, run: run, at: date)
        }
    }

    func channel(_ sample: RadioSnapshot, run: BackgroundMonitorRun, active: Bool, at date: Date) {
        guard settings.enabled else { return }
        guard active else { endVisit(); return }
        guard frame(sample, run: run, at: date) else { return }
        channelDetector.receive(sample, rows: [rows[0]], sensitivity: .normal, threshold: threshold, now: date)
        channelDetector.clearHistory()
        guard date.timeIntervalSince(lastChannelCheck) >= 1 else { return }
        lastChannelCheck = date
        let candidates = channelDetector.active.filter { $0.endRow == channelDetector.row && $0.onDial }
        guard let signal = candidates.max(by: { $0.margin < $1.margin }) else { return }
        let rules = fleet.monitoringOptions(for: device).rules
        guard !rules.blocks(signal), !rules.exclusions.contains(where: {
            $0.lower <= run.frequency && run.frequency <= $0.upper
        }) else { return }
        consider(signal, frequency: run.frequency, row: channelDetector.row, run: run, at: date)
    }

    private func consider(_ signal: WaterfallSignal, frequency: UInt32, row: Int,
                          run: BackgroundMonitorRun, at date: Date) {
        guard date >= retryAfter, signal.duration >= 5, jobs.count < 8 else { return }
        let key = PinnedStation.ID(frequency: frequency, mode: run.mode)
        let canTrain = settings.training && training == nil && date.timeIntervalSince(previousTraining) >= 60 &&
            date.timeIntervalSince(trainingRecent[key] ?? .distantPast) >= 1800
        let canSave = date.timeIntervalSince(recent[key] ?? .distantPast) >= 1800
        guard canTrain || canSave else { return }
        let hunt = fleet.hunts[device.physicalIdentity]
        let watch = (hunt?.watches ?? savedWatches).first {
            $0.frequency == frequency || abs(Double($0.frequency) - signal.observedHz) <= signal.tolerance
        }
        let strong = signal.margin >= 12
        let audio = canSave && run.isBandDiscovery && recording == nil && signal.onDial &&
            clips < settings.clipLimit && ((settings.watchedAudio && watch != nil) || (settings.strongAudio && strong))
        let hint = index?.hint(signal, hunting: hunting, at: date)
        let profile = SpectrumProfile.automatic.resolved(signal.source.mode, hunting: hunting)
        let context = (hunt?.directory ?? directory).match(profile, hz: signal.observedHz)?.1
        let unknown = hint != nil && hint?.reference == nil && hint?.stations.isEmpty == true &&
            context == nil && !knownChannels.contains(frequency) && watch == nil
        let trace = canSave && traces < settings.limit && ((settings.unknown && unknown) ||
            (settings.strong && strong) || (settings.watched && watch != nil))
        guard canTrain || audio || trace else { return }
        let target = SignalObservation(snapshot: signal.source, rows: [], frequency: signal.observedHz, frozen: true,
            device: device.id, generation: nil, capturedAt: signal.last, receiverName: run.receiverName,
            antenna: signal.source.receiverAntenna?.label ?? run.setup.antenna)
        let measurement = signal.centered(signal.measurements(rows, row: row, dates: rowDates))
        guard !measurement.rows.isEmpty else { return }
        let suggestions = [watch?.name, hint?.title, context].compactMap { $0 }
        var entry = SignalDiscovery(target: target, measurements: measurement, filter: nil, suggestions: suggestions)
        entry.setup = run.setup
        entry.title = [run.name, watch?.name ?? target.frequencyLabel].joined(separator: " · ")
        entry.monitorRunID = run.id
        entry.monitorPlanID = run.planID
        entry.monitorPlanName = run.name
        entry.monitorReceiverID = run.receiverID
        entry.monitorBand = run.isBandDiscovery
        entry.monitorFrequency = frequency
        entry.monitorMargin = signal.margin
        let media = SignalDiscoveryMedia(target: target, measurements: measurement, clip: nil)
        let capture = Capture(entry: entry, media: media, start: date, run: run.id, signal: signal)

        if canTrain {
            previousTraining = date
            trainingRecent = trainingRecent.filter { date.timeIntervalSince($0.value) < 1800 }
            trainingRecent[key] = date
            beginTraining(capture)
        }
        guard audio || trace else { return }
        recent = recent.filter { date.timeIntervalSince($0.value) < 1800 }
        recent[key] = date
        if audio, let buffer = engine.transmissionCapture(epoch: signal.source.tuneEpoch) {
            _ = buffer.begin()
            recording = (capture, buffer, trace)
            clips += 1
        } else if trace {
            traces += 1
            save(capture)
        } else {
            issue = "No dial audio available for the selected band."
        }
    }

    private func finishAudio() {
        guard var pending = recording else { return }
        recording = nil
        let tail = pending.buffer.finish()
        if let audio = pending.buffer.takeCompletedSegments().first ?? tail, audio.duration >= 0.2 {
            let samples = Array(audio.samples.prefix(audio.sampleRate * 2 * 10))
            pending.capture.media.clip = TransmissionArchive.wav(.init(samples: samples, sampleRate: audio.sampleRate))
        } else {
            guard pending.trace, traces < settings.limit else { return }
            traces += 1
        }
        save(pending.capture)
    }

    private func save(_ capture: Capture) {
        let key = capture.entry.id
        jobs[key] = Task(priority: .utility) {
            defer { jobs[key] = nil }
            var entry = capture.entry
            let audio = capture.media.clip != nil
            entry.monitorAudio = audio
            if settings.retentionDays > 0 {
                entry.monitorExpires = Calendar.current.date(byAdding: .day, value: settings.retentionDays, to: entry.date)
            }
            do {
                try await fleet.journal.saveMonitorCapture(entry, media: capture.media, reserveGB: settings.reserveGB)
                recorder?.savedCapture(runID: capture.run, journalID: key, audio: audio)
                NotificationCenter.default.post(name: .huntSaved, object: nil)
                issue = nil
            } catch {
                retryAfter = Date().addingTimeInterval(60)
                issue = error.localizedDescription
            }
        }
    }

    private func beginTraining(_ capture: Capture) {
        let signal = capture.signal
        let state = signal.source
        let rate = settings.trainingAudio && signal.onDial ? Int(state.mode.audioRate) : 0
        let preview = settings.trainingPreview ? TrainingAudio(signal) : nil
        if let radio = engine as? ReceiverRadio, state.mode != .hdRadio,
           rate > 0 || preview != nil || settings.trainingIQ || settings.trainingDetail {
            let tap = TrainingTap(audioRate: rate, includeIQ: settings.trainingIQ,
                                  fineDetail: settings.trainingDetail, preview: preview)
            if radio.observeMonitorTraining(tap, epoch: state.tuneEpoch) {
                training = (capture, tap, rate > 0 || preview != nil ? 3.1 : 0.25)
                return
            }
        }
        saveTraining(capture, tap: nil)
    }

    private func finishTraining() {
        guard let training else { return }
        self.training = nil
        (engine as? ReceiverRadio)?.stopTraining(training.tap)
        saveTraining(training.capture, tap: training.tap)
    }

    private func saveTraining(_ capture: Capture, tap: TrainingTap?) {
        // An explicitly requested training sample belongs to the classifier
        // library. It is independently reviewable after a journal entry expires.
        let key = UUID()
        jobs[key] = Task(priority: .utility) {
            defer { jobs[key] = nil }
            let state = capture.signal.source
            do {
                let sample = try await fleet.journal.training.save(capture.entry, media: capture.media, tap: tap, run: capture.run,
                    center: state.tunedFrequency + state.tunerOffset, rate: state.inputRate, reserveGB: settings.reserveGB)
                recorder?.savedTrainingSample(sample)
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func beginDigital(_ sample: RadioSnapshot, run: BackgroundMonitorRun) {
        checkedDigital = true
        guard let radio = engine as? ReceiverRadio, run.isBandDiscovery,
              sample.inputRate == TrainingAudio.inputRate,
              let lower = run.lower, let upper = run.upper,
              let center = UInt32(exactly: Int(sample.tunedFrequency) + Int(sample.tunerOffset)) else { return }
        let channels = DigitalMonitorChannel.channels(lower: lower, upper: upper, center: center)
        let available = channels.filter { DigitalReceptionService.executable(mode: $0.mode) != nil }
        if available.count < channels.count {
            issue = "Digital training needs the matching WSJT-X decoder. Check Digital Modes on this Mac."
        }
        guard !available.isEmpty else { return }
        let epoch = sample.tuneEpoch
        let tap = DigitalMonitorTap(channels: available) { [weak self] channel, recording in
            Task { @MainActor in
                guard let self, self.runID == run.id, self.epoch == epoch, self.digitalTap != nil else { return }
                self.validate(recording, channel: channel, run: run)
            }
        }
        if radio.observeDigitalMonitor(tap, epoch: epoch) { digitalTap = tap }
        else { checkedDigital = false }
    }

    private func validate(_ recording: WSPRRecording, channel: DigitalMonitorChannel, run: BackgroundMonitorRun) {
        guard jobs.count < 8, !decoding.contains(channel), recording.start >= retryAfter,
              recording.start.timeIntervalSince(lastDecoded[channel] ?? .distantPast) >= 60,
              let executable = DigitalReceptionService.executable(mode: channel.mode) else { return }
        let mode = channel.mode
        let settings = FTDecodeSettings(mode: mode, period: mode.defaultPeriod, submode: "A",
            audioCenter: 1_500, tolerance: mode.defaultTolerance)
        let key = UUID()
        decoding.insert(channel)
        jobs[key] = Task(priority: .utility) {
            defer { jobs[key] = nil; decoding.remove(channel) }
            do {
                let result = await DigitalReceptionService.decodeSlot(recording, settings, channel.dial, executable)
                let hits = try result.get()
                guard !hits.isEmpty else { return }
                let example = await Task.detached(priority: .utility) {
                    DecoderExample.select(recording, decoded: hits, mode: mode, dial: channel.dial)
                }.value
                guard let example, let lower = run.lower, let upper = run.upper else { return }
                let crop = example.crop
                let low = crop.firstHz
                let high = low + Double((crop.rows.first?.count ?? 1) - 1) * crop.binHz
                let rules = fleet.monitoringOptions(for: device).rules
                guard low >= Double(lower), high <= Double(upper),
                      !rules.exclusions.contains(where: { Double($0.lower) <= high && Double($0.upper) >= low }) else { return }
                let source = DecoderTrainingSource(name: run.receiverName, setup: run.setup, monitor: run)
                let sample = try await fleet.journal.training.saveDecoded(example, source: source, reserveGB: self.settings.reserveGB)
                lastDecoded[channel] = recording.start
                recorder?.savedTrainingSample(sample)
            } catch {
                issue = "Digital training · " + error.localizedDescription
                lastDecoded[channel] = recording.start
            }
        }
    }

    func endVisit() {
        if let digitalTap { (engine as? ReceiverRadio)?.stopDigitalMonitor(digitalTap) }
        digitalTap = nil
        checkedDigital = false
        finishAudio()
        finishTraining()
        epoch = nil
        lastFrame = nil
        rows.removeAll(keepingCapacity: true)
        rowDates.removeAll(keepingCapacity: true)
        channelDetector = WaterfallDetector()
        lastChannelCheck = .distantPast
    }

    func drain() async {
        lookup?.cancel()
        endVisit()
        for task in Array(jobs.values) { await task.value }
    }
}
