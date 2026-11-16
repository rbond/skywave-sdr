import Foundation

final class FakeRadio: ScanRadio, @unchecked Sendable {
    var frequency: UInt32=94_900_000
    var mode=ReceiverMode.hdRadio
    var program: UInt32=1
    var running=true
    var muted=false
    var audioVolume:Float=0.25
    var audioMuted=false
    var squelch:Float=0
    var personalGate:Float=0
    var epoch=0
    var frame=0
    var measuring = false
    func setRFMeasurement(_ enabled: Bool) { measuring = enabled }
    var audioTapForEpochEpoch: Int?
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) { audioTapForEpochEpoch = epoch }
    func clearAudioTap() { audioTapForEpochEpoch = nil }
    static let captureSampleRate = 20
    var recordingEnabled = false
    private var capture: TransmissionCapture?
    func setTransmissionCapture(_ enabled: Bool) { recordingEnabled = enabled }
    func transmissionCapture(epoch: Int) -> TransmissionCapture? {
        guard recordingEnabled, self.epoch == epoch else { return nil }
        return capture
    }
    var weather=false
    var digitalLock=false
    var fmStereoLocked = false
    var fail=false
    var signals: [UInt32] = []
    var devices = [RadioDevice(id: 0, name: "Test receiver")]
    var startedDevice: UInt32?
    private var antenna = ReceiverAntenna.a
    var startedAntenna: ReceiverAntenna?
    func setAntenna(_ antenna: ReceiverAntenna) { self.antenna = antenna }
    func discover() {}
    func tune(_ f: UInt32) { frequency=f }
    func tune(_ f: UInt32,mode: ReceiverMode?) { frequency=f; if let mode { self.mode=mode } }
    func scanTune(_ f: UInt32, mode: ReceiverMode) -> Int {
        frequency = f
        self.mode = mode
        epoch += 1
        capture = recordingEnabled ? TransmissionCapture(sampleRate: Self.captureSampleRate) : nil
        return epoch
    }
    func settings()->(frequency:UInt32,mode:ReceiverMode,program:UInt32,running:Bool) { (frequency,mode,program,running) }
    func setScanMuted(_ value:Bool) { muted=value }
    func selectHDProgram(_ value:UInt32) { program=value }
    func setMode(_ value:ReceiverMode) { mode=value }
    func setForceMono(_ value:Bool) {}
    func setAudio(volume:Float,muted:Bool) { audioVolume=volume; audioMuted=muted }
    func setCBSquelch(_ value:Float) { squelch=value }
    func setPersonalSquelch(_ value:Float) { personalGate=value }
    func start(device:UInt32,frequency:UInt32) {
        startedDevice=device; startedAntenna=antenna; running=true; self.frequency=frequency
    }
    func stop() { running=false }
    func snapshot()->RadioSnapshot {
        var result=RadioSnapshot()
        result.running=running && !fail; result.status=fail ? "Disconnected" : "Receiving"
        frame += 1
        result.frame = frame
        result.mode = mode
        result.tunedFrequency=frequency; result.tuneEpoch=epoch
        result.spectrum=[Float](repeating:-75,count:256)
        for i in 124...132 { result.spectrum[i] = -35 }
        result.hd.synchronized=digitalLock
        result.stereoLocked = mode == .broadcastFM && fmStereoLocked
        if weather && mode == .hdRadio {
            let data=try! Data(contentsOf:URL(fileURLWithPath:"SkywaveSDR/Assets.xcassets/AppIcon.appiconset/icon_16x16@1x.png"))
            result.hd.weather.accept(type:13,sequence:1,timestamp:Date().timeIntervalSince1970,north:40,west: -80,south:30,east: -70,name:"test",data:data)
        }
        result.devices = devices
        result.tunerOffset = mode.tunerOffset
        result.activitySpectrum = [Float](repeating: -85, count: 8192)
        for signal in signals {
            let bin = 4096 + Int((Double(Int64(signal) - Int64(frequency) - Int64(result.tunerOffset)) / 250).rounded())
            if result.activitySpectrum.indices.contains(bin) { result.activitySpectrum[bin] = -40 }
        }
        if measuring {
            result.rfReading = RFReading.measure(result.activitySpectrum, rate: result.inputRate,
                                                offset: result.tunerOffset, wide: false)
        }
        result.carrierMargin=30
        result.rds.pi=0x1234; result.rds.station="TEST FM"; result.rds.text="Scan test"
        return result
    }
}

private final class ReindexingRTLBackend: IQReceiverBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var inventory = RTLDeviceInventory()
    private var enumerated = [
        RadioDevice(id: 0, name: "RTL A", identity: "rtl:A"),
        RadioDevice(id: 1, name: "RTL B", identity: "rtl:B")
    ]

    func discover() throws -> [RadioDevice] {
        lock.withLock { inventory.resolve(enumerated).map(\.device) }
    }

    func rtlDeviceIndex(for id: UInt32) throws -> UInt32 {
        try lock.withLock {
            guard let entry = inventory.resolve(enumerated).first(where: { $0.device.id == id }) else {
                throw RadioError.message("Receiver unavailable")
            }
            return entry.index
        }
    }

    func removeFirstDongle() {
        lock.withLock { enumerated = [RadioDevice(id: 0, name: "RTL B", identity: "rtl:B")] }
    }

    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        _ = try rtlDeviceIndex(for: device)
        return TestSweepConnection()
    }
}

private final class TestSweepConnection: IQReceiverConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func configure(frequency: UInt32, sampleRate: UInt32) throws {
        if CellularBand.low600.downlink.contains(frequency) {
            throw RadioError.message("Simulated transient tuner error")
        }
    }

    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        var block = [UInt8](repeating: 127, count: 4_096)
        while !lock.withLock({ cancelled }) {
            if !block.withUnsafeMutableBufferPointer({ receive($0.baseAddress!, $0.count) }) { return }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    func cancel() { lock.withLock { cancelled = true } }
    func close() {}
}

@main struct ScanChecks {
    @MainActor static func main() async throws {
        try await checkRTLReindexAndScanRecovery()
        checkGPSFixLossAndLicenseEdges()
        try checkLocationProfiles()
        await checkBackgroundPinScan()
        await checkGMRSAntennaSelection()
        precondition(FMScanSignal.frequencies.count==100 && FMScanSignal.frequencies.first==88_100_000 && FMScanSignal.frequencies.last==107_900_000)
        precondition(FMScanSignal.margin([Float](repeating:-75,count:256))==0)
        var spur=[Float](repeating:-75,count:256); spur[128] = -10
        precondition(FMScanSignal.margin(spur)==0,"Single DC spur mistaken for station")
        let database = URL(fileURLWithPath: ".build/scan-check-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: database) }
        let inboxFolder = database.deletingPathExtension().appendingPathExtension("clips")
        defer { try? FileManager.default.removeItem(at: inboxFolder) }
        let fake = FakeRadio()
        let session = RadioSession(radio: fake, pinDatabaseURL: database, transmissionFolder: inboxFolder)
        let released = await session.releaseForExternalReceiver("Weather Sensor Test", frequency: 433_920_000)
        precondition(released && !fake.running && session.externalReceiverName == "Weather Sensor Test" &&
                     session.externalReceiverFrequency == 433_920_000)
        let duplicate = await session.releaseForExternalReceiver("Satellite Test", frequency: 1_694_100_000)
        precondition(!duplicate && session.externalReceiverFrequency == 433_920_000,
                     "A second tool changed the active receiver assignment")
        session.startScan(threshold: 12, rdsSeconds: 0)
        precondition(session.activeBand == nil && !fake.running, "A scan interrupted the external receiver")
        session.restoreAfterExternalReceiver()
        precondition(!session.scanning && session.externalReceiverName == nil && session.externalReceiverFrequency == nil && fake.running &&
                     fake.frequency == 94_900_000 && fake.mode == .hdRadio && fake.program == 1)
        fake.running = false
        let releasedWhileStopped = await session.releaseForExternalReceiver("Satellite Test")
        precondition(releasedWhileStopped)
        session.restoreAfterExternalReceiver()
        precondition(!fake.running, "External mode resumed a previously stopped receiver")
        fake.running = true
        precondition(session.startWSPRListening(frequency: 14_095_600) { _, _ in })
        for _ in 0..<100 where fake.audioTapForEpochEpoch == nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.activeBand == .wspr && fake.frequency == 14_095_600 && fake.mode == .amateurUSB &&
                     fake.audioTapForEpochEpoch == fake.epoch && fake.muted)
        let duringWSPR = await session.releaseForExternalReceiver("Weather Sensor Test")
        precondition(!duringWSPR)
        session.stopWSPRListening()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.audioTapForEpochEpoch == nil && fake.running && fake.frequency == 94_900_000 &&
                     fake.mode == .hdRadio && !fake.muted)
        precondition(session.startNAVTEXListening { _, _ in })
        for _ in 0..<100 where fake.audioTapForEpochEpoch == nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.activeBand == .navtex && fake.frequency == 516_300 && fake.mode == .amateurUSB &&
                     fake.audioTapForEpochEpoch == fake.epoch && fake.muted)
        session.startAISTracking()
        precondition(session.activeBand == .navtex, "AIS interrupted NAVTEX")
        session.stopNAVTEXListening()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.audioTapForEpochEpoch == nil && fake.running && fake.frequency == 94_900_000 && !fake.muted)
        session.startAISTracking()
        for _ in 0..<100 where fake.mode != .ais { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.activeBand == .ais && fake.frequency == 162_000_000 && fake.mode == .ais && fake.muted)
        precondition(!session.startNAVTEXListening { _, _ in }, "NAVTEX interrupted AIS")
        session.stopAISTracking()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.running && fake.frequency == 94_900_000 && fake.mode == .hdRadio && !fake.muted)
        session.startScan(threshold:12,rdsSeconds:0)
        try? await Task.sleep(for:.seconds(1.2))
        precondition(session.results.first?.rds.station=="TEST FM","Station result missing")
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(!session.scanning && fake.frequency==94_900_000 && fake.mode == .hdRadio && fake.program==1 && fake.running && !fake.muted,"Cancellation did not restore listening settings")
        fake.running=false
        session.startScan(threshold:12,rdsSeconds:0)
        try? await Task.sleep(for:.milliseconds(100)); session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(!fake.running && !fake.muted && fake.mode == .hdRadio,"Stopped receiver not restored")
        fake.fail=true
        session.startScan(threshold:12,rdsSeconds:0)
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(!session.scanning && !fake.muted && session.scanStatus.contains("Disconnected"),"Receiver failure not handled")
        fake.fail=false; fake.running=true
        session.startAMScan(threshold:15)
        try? await Task.sleep(for:.seconds(1.2))
        precondition(session.amResults.first?.id==540_000 && session.amResults.first?.rds.pi==nil,"AM scan candidate/mode incorrect")
        precondition(session.activeBand == .am && fake.mode == .broadcastAM,"AM scan uses wrong decoder")
        session.startScan(threshold:12,rdsSeconds:0)
        precondition(session.activeBand == .am,"Second scan took over the tuner")
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(fake.mode == .hdRadio && !fake.muted,"AM did not restore prior mode")
        session.listen(810_000,mode:.broadcastAM)
        precondition(fake.frequency==810_000 && fake.mode == .broadcastAM && session.tuneRequest?.mode == .broadcastAM,"AM result tuning failed")
        precondition(AMScanSignal.frequencies.count==117 && AMScanSignal.frequencies.first==540_000 && AMScanSignal.frequencies.last==1_700_000)
        var seed:UInt64=42
        func noise()->Double { seed=seed &* 6364136223846793005 &+ 1; return (Double(seed>>32)/Double(UInt32.max)-0.5)*0.02 }
        func rf(station:Bool)->[UInt8] {
            var bytes:[UInt8]=[]
            for n in 0..<8192 {
                let t=Double(n)/2048000, p = -2*Double.pi*128000*Double(n)/2048000
                let envelope=station ? 0.35*(1+0.3*sin(2*Double.pi*1000*t)) : 0
                let adjacent = -2*Double.pi*118000*t
                let i=0.15+envelope*cos(p)+0.1*cos(adjacent)+noise()
                let q=envelope*sin(p)+0.1*sin(adjacent)+noise()
                bytes += [UInt8(max(0,min(255,127.5+127*i))),UInt8(max(0,min(255,127.5+127*q)))]
            }
            return bytes
        }
        let good=AMScanSignal.margin(ReceiverRadio.spectrum(rf(station:true),fftSize:8192,binCount:8192))
        let empty=AMScanSignal.margin(ReceiverRadio.spectrum(rf(station:false),fftSize:8192,binCount:8192))
        precondition(good>25 && empty<15,"AM carrier detection failed: \(good), \(empty)")
        session.volume=0.6; session.muted=true; session.cbSquelch=18
        precondition(fake.audioVolume==0.6 && fake.audioMuted && fake.squelch==18,"Shared audio controls not propagated")
        session.listen(CBChannel.all[18].frequency,mode:.cbAM)
        precondition(fake.frequency==27_185_000 && fake.mode == .cbAM && session.tuneRequest?.mode == .cbAM,"CB channel did not sync main tuning")
        session.personalSquelch=15
        precondition(fake.personalGate==15 && fake.squelch==18,"Personal and CB squelch settings mixed")
        for service in PersonalRadioService.allCases {
            session.listen(service.channels[0].frequency,mode:service.mode)
            precondition(fake.frequency==service.channels[0].frequency && fake.mode==service.mode && session.tuneRequest?.mode==service.mode,"Personal radio routing failed")
        }
        let original=fake.frequency, originalMode=fake.mode
        fake.digitalLock=true
        session.findWeatherStation(frequencies:[88_100_000],lockSeconds:0.1,weatherSeconds:0.2,persist:false)
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(!session.scanning && fake.frequency==original && fake.mode==originalMode && session.weatherSearchStatus.contains("No image"),"HD lock alone counted as weather")
        session.findWeatherStation(frequencies:[88_100_000],persist:false)
        try? await Task.sleep(for:.milliseconds(50)); session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(fake.frequency==original && fake.mode==originalMode && !fake.muted,"Weather cancellation failed")
        fake.weather=true
        session.findWeatherStation(frequencies:[88_100_000],persist:false)
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(!session.scanning && session.weatherPreset==88_100_000 && fake.frequency==88_100_000 && fake.mode == .hdRadio && !fake.muted,"Weather discovery failed")
        let cb = ActivityService.cb.bands[0]
        precondition(cb.channels.count == 40 && ActivityService.murs.bands.count == 2)
        precondition(ActivityService.frs.bands.flatMap(\.channels).count == 22)
        precondition(ActivityService.gmrs.bands.flatMap(\.channels).count == 30)
        let listening = fake.settings()
        fake.signals = [462_562_500, 467_550_000]
        session.monitorActivity(.gmrs)
        for _ in 0..<200 where session.activityLevels[467_550_000] == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition((session.activityLevels[462_562_500] ?? 0) >= ActivityBand.activeThreshold)
        precondition((session.activityLevels[467_550_000] ?? 0) >= ActivityBand.activeThreshold)
        precondition((session.activityLevels[467_575_000] ?? 0) < ActivityBand.activeThreshold)
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.frequency == listening.frequency && fake.mode == listening.mode && !fake.muted)
        session.monitorActivity(.cb)
        session.listenFromActivity(27_185_000, service: .cb)
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.frequency == 27_185_000 && fake.mode == .cbAM && !fake.muted)
        let calling = PinnedStation(frequency: 462_562_500, mode: .gmrsFM, name: "Calling")
        let quiet = PinnedStation(frequency: 462_587_500, mode: .gmrsFM, name: "Quiet")
        let saved = fake.settings()
        fake.signals = [calling.frequency]
        session.scanPins([quiet, calling], priority: [calling.id], threshold: 14)
        for _ in 0..<150 where session.pinScanHit == nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.pinScanHit == calling.id && !fake.muted, "Pinned scan did not pause and open audio")
        fake.signals = []
        for _ in 0..<250 where session.pinScanHit != nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.pinScanHit == nil && fake.muted, "Pinned scan did not resume after quiet")
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.frequency == saved.frequency && fake.mode == saved.mode && !fake.muted && !fake.measuring)
        precondition(session.transmissionInbox.clips.isEmpty, "Pinned scan recorded without opt-in")
        await session.channelActivity.flush()
        let recent = DateInterval(start: Date().addingTimeInterval(-7_200), end: Date().addingTimeInterval(3_600))
        let history = try! await session.channelActivity.read(calling.id, during: recent)
        let total = history.map(\.totals).reduce(into: ChannelActivityTotals()) { $0.add($1) }
        precondition(total.active > 0 && total.monitored > total.active,
                     "Scan My Pins did not log both active and quiet time without recording")
        let unchecked = PinnedStation.ID(frequency: 162_550_000, mode: .weather)
        let uncheckedHistory = try! await session.channelActivity.read(unchecked, during: recent)
        precondition(uncheckedHistory.isEmpty, "The scan attributed monitored time to an unchecked channel")
        await checkChannelActivityStorage()

        fake.signals = [calling.frequency]
        session.scanPins([calling], priority: [], threshold: 14, recordActivity: true)
        for _ in 0..<100 where session.pinScanHit != calling.id { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.pinScanHit == calling.id && fake.recordingEnabled)
        let recordingEpoch = fake.epoch
        guard let capture = fake.transmissionCapture(epoch: recordingEpoch) else {
            preconditionFailure("Pinned scan did not attach a capture buffer to the tuned channel")
        }

        // Feed a single decoded audio batch across two boundaries and into the final clip.
        // The receiver continues to report the same active signal the entire time.
        let framesPerClip = FakeRadio.captureSampleRate * TransmissionCapture.maximumSeconds
        let first = [Float](repeating: 0.1, count: framesPerClip * 2)
        let second = [Float](repeating: 0.4, count: framesPerClip * 2)
        let tail = [Float](repeating: 0.7, count: FakeRadio.captureSampleRate * 2)
        capture.append(first + second + tail)
        for _ in 0..<200 where session.transmissionInbox.clips.count < 2 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition(session.transmissionInbox.clips.count == 2 && session.scanning && session.pinScanHit == calling.id,
                     "Continuous signal did not save two clips while the scan stayed active")
        precondition(fake.epoch == recordingEpoch, "Rolling clips retuned the active channel")
        session.cancelScan()
        for _ in 0..<200 where session.scanning || session.transmissionInbox.clips.count < 3 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition(!session.scanning && !fake.recordingEnabled && fake.frequency == saved.frequency && fake.mode == saved.mode,
                     "Stopping capture did not restore previous reception")
        let clips = session.transmissionInbox.clips
        precondition(clips.count == 3 && clips.allSatisfy { $0.frequency == calling.frequency && $0.mode == calling.mode },
                     "Stopping capture did not save the partial clip with the right channel")
        let archive = TransmissionArchive(folder: inboxFolder)
        var clipsBySample: [Int16: (duration: TimeInterval, count: Int)] = [:]
        for clip in clips {
            let url = await archive.audioURL(clip.id)
            let pcm = try! Data(contentsOf: url).dropFirst(44)
            let samples = pcm.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: 2).map {
                    Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self))
                }
            }
            guard let firstSample = samples.first, samples.allSatisfy({ $0 == firstSample }) else {
                preconditionFailure("A clip contained missing audio or samples from another segment")
            }
            clipsBySample[firstSample] = (clip.duration, samples.count)
        }
        for (value, expectedCount) in [(Float(0.1), first.count), (0.4, second.count), (0.7, tail.count)] {
            let expectedSample = Int16(value * Float(Int16.max))
            let expectedDuration = Double(expectedCount / 2) / Double(FakeRadio.captureSampleRate)
            precondition(clipsBySample[expectedSample]?.count == expectedCount
                         && clipsBySample[expectedSample]?.duration == expectedDuration,
                         "Clip audio was lost, duplicated, or truncated across a rollover")
        }
        print("PASS: opt-in recording, two gapless rolls on a continuous channel, and partial clip on stop")

        // An existing clip from the previous two-minute format must still load.
        let legacyAudio = TransmissionAudio(samples: [Int16](repeating: 1, count: 30 * 2 * FakeRadio.captureSampleRate),
                                            sampleRate: FakeRadio.captureSampleRate)
        let legacyClip = TransmissionClip(id: UUID(), stationName: "Older clip", frequency: calling.frequency,
                                          mode: calling.mode, capturedAt: Date.distantPast, duration: legacyAudio.duration,
                                          audioBytes: legacyAudio.samples.count * MemoryLayout<Int16>.size)
        try! await archive.save(legacyClip, audio: legacyAudio)
        let reloaded = try! await archive.list()
        precondition(reloaded.contains { $0.id == legacyClip.id }, "Shorter recording segments hid a previously saved clip")

        session.togglePin(calling)
        fake.signals = [calling.frequency]
        session.measureAntenna(.pins, second: false)
        for _ in 0..<150 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.antennaA[calling.id]?.margin ?? 0 > 14)
        session.togglePin(calling)
        session.togglePin(quiet)
        fake.signals = []
        session.measureAntenna(.pins, second: true)
        for _ in 0..<150 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.antennaB[calling.id]?.margin == 0 && session.antennaB[quiet.id] == nil,
                     "Run B did not reuse run A's channel list")
        print("PASS: pinned scanner hold and resume, restoration, and paired antenna runs")
        // Each retained slice starts where the preceding slice ends on the 8 kHz grid.
        var nextEdge = FullFMSpectrum.lowerHz
        for slice in FullFMSpectrum.slices {
            let captureEdge = slice.center - 1_024_000
            precondition(captureEdge + UInt32(slice.source.lowerBound) * FullFMSpectrum.binWidth == nextEdge)
            nextEdge = captureEdge + UInt32(slice.source.upperBound) * FullFMSpectrum.binWidth
        }
        precondition(nextEdge == FullFMSpectrum.upperHz)
        var setupBins = [Float](repeating: -85, count: FullFMSpectrum.binCount)
        for frequency: UInt32 in [88_100_000, 107_900_000] {
            let center = Int((frequency - FullFMSpectrum.lowerHz) / FullFMSpectrum.binWidth)
            for bin in (center - 4)...(center + 4) { setupBins[bin] = -45 }
        }
        let setupSweep = FullFMSpectrum(bins: setupBins, capturedAt: Date(), duration: 4)
        let setupCandidates = Set(SetupFMCandidate.from(setupSweep).map(\.id))
        precondition(setupCandidates == [88_100_000, 107_900_000], "Setup did not pick the two strong edge stations")
        let beforeFullSweep = fake.settings()
        session.refreshFullFMSpectrum()
        for _ in 0..<700 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.fullFMSpectrum?.bins.count == 2_500 && !session.scanning)
        precondition(fake.frequency == beforeFullSweep.frequency && fake.mode == beforeFullSweep.mode && !fake.muted)
        let completed = session.fullFMSpectrum?.capturedAt
        session.refreshFullFMSpectrum()
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.fullFMSpectrum?.capturedAt == completed && !fake.muted)
        print("PASS: full FM coverage, stitched snapshot, restore and cancellation")
        let beforeTracking = fake.settings()
        session.startAircraftTracking()
        for _ in 0..<100 where fake.mode != .adsb { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.activeBand == .aircraft && fake.frequency == 1_090_000_000 && fake.muted)
        session.listen(94_900_000)
        precondition(fake.frequency == 1_090_000_000, "A tuning request interrupted aircraft tracking")
        session.stopAircraftTracking()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.frequency == beforeTracking.frequency && fake.mode == beforeTracking.mode &&
                     fake.running == beforeTracking.running && !fake.muted)
        print("PASS: aircraft tuner ownership and restoration")
        print("PASS: band activity channel coverage, offset mapping, sweep, cancellation and listen handoff")
        print("PASS: weather discovery, HD lock without image, cancellation and restoration")
        print("PASS: GMRS/FRS/MURS tuning and independent squelch")
        print("PASS: shared volume/mute/squelch and CB channel routing")
        print("PASS: AM band plan, carrier detection with DC/adjacent interference, scan ownership, metadata isolation, restoration and result tuning")
        print("PASS: US band plan, signal/DC screening, RDS results, cancellation/settings restoration, stopped receiver restoration, failure cleanup")
    }

    private final class ProfilePreferences: UserDefaults {
        private var selected = 0
        private var strings: [String: String] = [:]
        override func integer(forKey defaultName: String) -> Int { selected }
        override func set(_ value: Int, forKey defaultName: String) { selected = value }
        override func string(forKey defaultName: String) -> String? { strings[defaultName] }
        override func set(_ value: Any?, forKey defaultName: String) { strings[defaultName] = value as? String }
        override func data(forKey defaultName: String) -> Data? { nil }
    }

    @MainActor private static func checkGMRSAntennaSelection() async {
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay)
        for usesSpare in [false, true] {
            let name = "gmrs-antenna-\(UUID())"
            let preferences = UserDefaults(suiteName: name)!
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).sqlite")
            defer {
                preferences.removePersistentDomain(forName: name)
                try? FileManager.default.removeItem(at: url)
            }
            let desk = FakeRadio()
            let spare = FakeRadio()
            let gmrsRadio = usesSpare ? spare : desk
            desk.devices = usesSpare ? [RadioDevice(id: 0, name: "RTL-SDR"), rsp] : [rsp]
            desk.running = false
            spare.running = false
            let session = RadioSession(radio: desk, preferences: preferences, pinDatabaseURL: url, backgroundRadio: spare)
            session.updateReceiverSelection(desk.devices)
            session.selectAntenna(.highZ)
            session.listen(1_000_000, mode: .broadcastAM)

            session.monitorActivity(.gmrs, antenna: .a)
            for _ in 0..<100 where session.activityWaterfalls.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(session.assignedReceiver(for: .activity(.gmrs)) == rsp && gmrsRadio.startedAntenna == .a)
            await session.changePersonalRadioAntenna(.b, service: .gmrs, frequency: 462_562_500, receiver: rsp)
            for _ in 0..<100 where session.activityWaterfalls.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(session.assignedReceiver == rsp && gmrsRadio.startedAntenna == .b)
            precondition(usesSpare ? desk.frequency == 1_000_000 : desk.mode == .gmrsFM)

            session.listenFromActivity(462_562_500, service: .gmrs)
            for _ in 0..<100 where gmrsRadio.frequency != 462_562_500 || !gmrsRadio.running {
                try? await Task.sleep(for: .milliseconds(10))
            }
            precondition(session.assignedReceiver(for: .channel("GMRS")) == rsp && gmrsRadio.startedAntenna == .b)
            await session.changePersonalRadioAntenna(.a, service: .gmrs, frequency: 462_562_500, receiver: rsp)
            for _ in 0..<100 where gmrsRadio.startedAntenna != .a { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(gmrsRadio.frequency == 462_562_500 && gmrsRadio.startedAntenna == .a)
            session.listenOnChannel(462_587_500, mode: .gmrsFM, owner: "GMRS", antenna: .a)
            precondition(gmrsRadio.frequency == 462_587_500 && gmrsRadio.startedAntenna == .a)
            session.stopChannel(owner: "GMRS")
            for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(!session.scanning && desk.running && desk.frequency == 1_000_000 && desk.startedAntenna == .highZ)

            if !usesSpare {
                desk.stop()
                session.selectAntenna(.a)
                session.monitorActivity(.gmrs, antenna: .a)
                for _ in 0..<100 where session.activityWaterfalls.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
                session.listenFromActivity(462_562_500, service: .gmrs)
                for _ in 0..<100 where desk.frequency != 462_562_500 || !desk.running {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                await session.changePersonalRadioAntenna(.b, service: .gmrs, frequency: 462_562_500, receiver: rsp)
                for _ in 0..<100 where desk.startedAntenna != .b { try? await Task.sleep(for: .milliseconds(10)) }
                precondition(desk.running && desk.frequency == 462_562_500 && desk.startedAntenna == .b)
                session.stopChannel(owner: "GMRS")
                for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
                precondition(!desk.running)
            }

            let rtl = RadioDevice(id: 0, name: "RTL-SDR")
            desk.devices = [rtl, rsp]
            session.updateReceiverSelection(desk.devices)
            let leased = await session.releaseForExternalReceiver("Test decoder", receiverID: rtl.id)
            precondition(leased)
            precondition(session.receiverForChannel(462_562_500, mode: .gmrsFM, owner: "GMRS",
                                                   requestedID: rtl.id, antenna: .b) == nil)
            precondition(session.receiverForChannel(462_562_500, mode: .gmrsFM, owner: "GMRS",
                                                   requestedID: nil, antenna: .b) == rsp)
            session.listenOnChannel(462_562_500, mode: .gmrsFM, owner: "GMRS", antenna: .b)
            for _ in 0..<100 where gmrsRadio.frequency != 462_562_500 || !gmrsRadio.running {
                try? await Task.sleep(for: .milliseconds(10))
            }
            precondition(session.channelSnapshot(owner: "GMRS").tunedFrequency == 462_562_500)
            precondition(gmrsRadio.startedAntenna == .b && session.externalReceiverDevice == rtl)
            await session.changePersonalRadioAntenna(.a, service: .gmrs, frequency: 462_562_500, receiver: rsp)
            for _ in 0..<100 where gmrsRadio.startedAntenna != .a { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(gmrsRadio.startedAntenna == .a && session.externalReceiverDevice == rtl)
            session.stopChannel(owner: "GMRS")
            for _ in 0..<100 where session.assignedReceiver(for: .channel("GMRS")) != nil {
                try? await Task.sleep(for: .milliseconds(10))
            }
            precondition(session.assignedReceiver(for: .channel("GMRS")) == nil && session.externalReceiverDevice == rtl)
            session.restoreAfterExternalReceiver()
        }
        print("PASS: GMRS switches SDRplay ports and can listen alongside another receiver activity")
    }

    @MainActor private static func checkBackgroundPinScan() async {
        let url = URL(fileURLWithPath: ".build/background-pins-\(UUID().uuidString).sqlite")
        let inbox = url.deletingPathExtension().appendingPathExtension("clips")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: inbox)
        }
        let rtl = RadioDevice(id: 0, name: "RTL-SDR V4")
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay)
        let listening = FakeRadio()
        listening.devices = [rtl, rsp]
        listening.running = false
        let scanner = FakeRadio()
        scanner.running = false
        scanner.fmStereoLocked = true
        let session = RadioSession(radio: listening, preferences: ProfilePreferences(), pinDatabaseURL: url,
                                   transmissionFolder: inbox, backgroundRadio: scanner)
        session.updateReceiverSelection(listening.devices)
        session.selectReceiver(rsp.id)
        precondition(session.receptionIssue(94_900_000, mode: .hdRadio) == nil)
        precondition(session.receptionIssue(162_000_000, mode: .ais) == nil)
        session.listen(94_900_000)
        let pin = PinnedStation(frequency: 99_100_000, mode: .broadcastFM, name: "Background FM")
        session.scanPins([pin], priority: [], threshold: 12, recordActivity: true)
        for _ in 0..<100 where session.pinScanHit == nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.backgroundScanReceiver == rtl && session.pinScanHit == pin.id && scanner.recordingEnabled)
        precondition(scanner.startedDevice == rtl.id && scanner.frequency == pin.frequency && scanner.muted)
        precondition(!session.listeningBusy && listening.startedDevice == rsp.id && listening.frequency == 94_900_000 && !listening.muted)
        session.listen(101_100_000)
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(listening.running && listening.frequency == 101_100_000 && !scanner.running && !session.scanning)
        print("PASS: independent listening and recording scan receivers, retune and cancellation")

        session.startScan(threshold: 12, rdsSeconds: 0)
        for _ in 0..<100 where session.results.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.backgroundScanReceiver == rtl && session.results.first?.id == 88_100_000)
        precondition(listening.frequency == 101_100_000 && !listening.muted)
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        session.startAMScan(threshold: 12, receiverID: rtl.id)
        for _ in 0..<100 where scanner.mode != .broadcastAM { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.backgroundScanReceiver == rtl && scanner.frequency == 540_000 && listening.frequency == 101_100_000)
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }

        session.monitorActivity(.gmrs)
        for _ in 0..<100 where session.activityWaterfalls.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.backgroundScanReceiver == rtl && !session.activityWaterfalls.isEmpty)
        session.listenFromActivity(462_562_500, service: .gmrs)
        for _ in 0..<100 where session.channelReceiver(owner: "GMRS") == nil || !scanner.running {
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition(session.channelReceiver(owner: "GMRS") == rtl && scanner.frequency == 462_562_500 && !scanner.muted)
        session.listenOnChannel(462_587_500, mode: .gmrsFM, owner: "GMRS")
        precondition(scanner.frequency == 462_587_500 && listening.frequency == 101_100_000 && !listening.muted)
        session.stopChannel(owner: "GMRS")
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(!scanner.running && listening.running)

        session.startAISTracking()
        for _ in 0..<100 where !scanner.running { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.backgroundScanReceiver == rtl && scanner.mode == .ais && listening.mode == .broadcastFM)
        session.stopAISTracking()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        let helperStarted = await session.releaseForExternalReceiver("GOES Satellite Weather", frequency: 1_694_100_000)
        precondition(helperStarted && session.externalReceiverDevice == rtl && !session.listeningBusy && listening.running &&
                     session.externalReceiverFrequency == 1_694_100_000 && listening.frequency == 101_100_000)
        session.restoreAfterExternalReceiver()
        precondition(!session.scanning && session.externalReceiverFrequency == nil && listening.frequency == 101_100_000)

        let startedOnSpare = session.startFTListening(frequency: 14_074_000, receiverID: rtl.id, antenna: nil) { _, _ in }
        precondition(startedOnSpare)
        for _ in 0..<100 where !scanner.running { try? await Task.sleep(for: .milliseconds(10)) }
        session.receiverDeskClosed()
        precondition(!listening.running && scanner.running && session.activeBand == .ftDigital,
                     "Closing Receiver Desk must leave the spare service running")
        session.stopFTListening()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(!scanner.running && !listening.running)

        session.receiverDeskOpened()
        session.listen(101_100_000)
        let startedOnMain = session.startFTListening(frequency: 14_074_000, receiverID: rsp.id, antenna: nil) { _, _ in }
        precondition(startedOnMain && session.listeningBusy)
        for _ in 0..<100 where listening.frequency != 14_074_000 { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(listening.frequency == 14_074_000)
        session.receiverDeskClosed()
        precondition(listening.running && session.activeBand == .ftDigital,
                     "Closing Receiver Desk must leave a foreground service running")
        session.stopFTListening()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(!listening.running, "A finished service must not restart closed Receiver Desk playback")

        let wx1 = WeatherChannel.all[0]
        let weatherBand = ScanBand.noaaWeather(wx1.id)
        let sensors = WeatherSensorReceiver.receiverOwner
        for deskReceiver in [rtl, rsp] {
            session.selectReceiver(deskReceiver.id)
            let digital = deskReceiver == rtl ? listening : scanner
            let weather = deskReceiver == rsp ? listening : scanner
            precondition(session.startFTListening(frequency: 14_074_000, receiverID: rtl.id, antenna: nil) { _, _ in })
            precondition(session.receiverForDigitalReception(weatherBand, frequency: wx1.frequency, mode: .weather,
                                                             requestedID: nil, antenna: .b) == rsp)
            precondition(session.receiverForDigitalReception(weatherBand, frequency: wx1.frequency, mode: .weather,
                                                             requestedID: rtl.id, antenna: .b) == nil)
            precondition(session.startNOAAWeather(wx1, receiverID: nil, antenna: .b) { _, _ in })
            for _ in 0..<100 where !digital.running || !weather.running { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(session.assignedReceiver(for: weatherBand) == rsp && weather.mode == .weather && weather.startedAntenna == .b)
            precondition(digital.mode == .amateurUSB && digital.frequency == 14_074_000)
            session.stopNOAAWeather(channelID: wx1.id)
            for _ in 0..<100 where session.noaaWeatherChannelID != nil { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(!weather.running && digital.running && session.assignedReceiver(for: .ftDigital) == rtl)

            precondition(session.receiverForExternalReception(sensors, requestedID: nil) == rsp)
            precondition(session.receiverForExternalReception(sensors, requestedID: rtl.id) == nil)
            precondition(session.receiverForExternalReception("Another decoder", requestedID: rsp.id) == nil)
            let sensorReception = await session.releaseForExternalReceiver(sensors, frequency: 433_920_000)
            precondition(sensorReception && session.externalReceiver(for: sensors) == rsp && digital.running)
            precondition(session.externalReceiverUsesListeningReceiver == (deskReceiver == rsp))
            session.stopFTListening()
            for _ in 0..<100 where session.assignedReceiver(for: .ftDigital) != nil {
                try? await Task.sleep(for: .milliseconds(10))
            }
            precondition(!digital.running && session.scanning && session.externalReceiver(for: sensors) == rsp)
            precondition(session.startFTListening(frequency: 14_074_000, receiverID: nil, antenna: nil) { _, _ in })
            for _ in 0..<100 where !digital.running { try? await Task.sleep(for: .milliseconds(10)) }
            session.restoreAfterExternalReceiver()
            precondition(digital.running && session.assignedReceiver(for: .ftDigital) == rtl)
            session.stopFTListening()
            for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        }
        print("PASS: Digital Modes on RTL-SDR leaves SDRplay and its antenna input available for NOAA WX1")
        print("PASS: Backyard Sensors and Digital Modes share separate receivers and stop independently")
        print("PASS: independent FM/AM scans, band monitor handoff, channel audio, native decoding, and helper leases")
    }

    @MainActor private static func checkLocationProfiles() throws {
        let database = URL(fileURLWithPath: ".build/profiles-\(UUID().uuidString).sqlite")
        let inbox = database.deletingPathExtension().appendingPathExtension("clips")
        defer {
            try? FileManager.default.removeItem(at: database)
            try? FileManager.default.removeItem(at: inbox)
        }
        var handle: OpaquePointer?
        precondition(sqlite3_open(database.path, &handle) == SQLITE_OK)
        precondition(sqlite3_exec(handle, """
            CREATE TABLE pinned_stations (position INTEGER PRIMARY KEY, frequency_hz INTEGER NOT NULL,
                mode TEXT NOT NULL, name TEXT NOT NULL, UNIQUE (frequency_hz, mode));
            INSERT INTO pinned_stations VALUES (3, 94900000, '\(ReceiverMode.broadcastFM.rawValue)', 'Home FM');
            INSERT INTO pinned_stations VALUES (7, 810000, '\(ReceiverMode.broadcastAM.rawValue)', 'Home AM');
            PRAGMA user_version = 1;
            """, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)

        let preferences = ProfilePreferences()
        let session = RadioSession(radio: FakeRadio(), preferences: preferences, pinDatabaseURL: database, transmissionFolder: inbox)
        precondition(session.activeProfile?.name == "Default")
        precondition(session.pinnedStations.map(\.name) == ["Home FM", "Home AM"])
        let marietta = session.activeProfileID
        try session.renameProfile(marietta, to: "Marietta")
        try session.createProfile(name: " Baltimore ")
        precondition(session.activeProfile?.name == "Baltimore" && session.pinnedStations.isEmpty)
        let baltimore = session.activeProfileID
        do {
            try session.createProfile(name: "marietta")
            preconditionFailure("A duplicate profile name was accepted")
        } catch {
            precondition(session.activeProfileID == baltimore && session.locationProfiles.count == 2)
        }
        let pin = PinnedStation(frequency: 94_900_000, mode: .broadcastFM, name: "Baltimore FM")
        session.togglePin(pin)
        try session.editPin(pin.id, name: "Trip FM", frequencyMHz: "94.9", mode: .broadcastFM)
        session.selectProfile(marietta)
        precondition(session.pinnedStations.map(\.name) == ["Home FM", "Home AM"])
        session.selectProfile(baltimore)
        let reopened = RadioSession(radio: FakeRadio(), preferences: preferences, pinDatabaseURL: database, transmissionFolder: inbox)
        precondition(reopened.activeProfileID == baltimore && reopened.pinnedStations.map(\.name) == ["Trip FM"])
        try reopened.removePin(pin.id)
        precondition(reopened.pinnedStations.isEmpty)
        reopened.selectProfile(marietta)
        precondition(reopened.activeProfile?.name == "Marietta" && reopened.pinnedStations.map(\.name) == ["Home FM", "Home AM"])
        print("PASS: location profile migration, switching, independent pin edits, and relaunch")
    }

    @MainActor private static func checkRTLReindexAndScanRecovery() async throws {
        let folder = URL(fileURLWithPath: ".build/reindex-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let backend = ReindexingRTLBackend()
        let radio = ReceiverRadio(backend: backend, monitorAudio: false)
        let session = RadioSession(radio: radio, preferences: ProfilePreferences(),
                                   pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
                                   transmissionFolder: folder.appendingPathComponent("clips"))
        radio.discover()
        for _ in 0..<100 where radio.snapshot().devices.count != 2 { try await Task.sleep(for: .milliseconds(10)) }
        guard let receiver = radio.snapshot().devices.last, receiver.identity == "rtl:B" else {
            preconditionFailure("Test receiver missing")
        }
        session.updateReceiverSelection(radio.snapshot().devices)
        session.selectReceiver(receiver.id)
        session.listen(94_900_000)
        for _ in 0..<100 where radio.snapshot().spectrum.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        precondition(radio.snapshot().running && radio.snapshot().tunedFrequency == 94_900_000)

        backend.removeFirstDongle()
        radio.discover()
        for _ in 0..<100 where radio.snapshot().devices.count != 1 { try await Task.sleep(for: .milliseconds(10)) }
        let helperIndex = try session.rtlDeviceIndex(for: receiver)
        precondition(radio.snapshot().devices == [receiver] && session.receiverForService(nil) == receiver &&
                     helperIndex == 0, "Live dongle duplicated or opened with an obsolete USB index")

        let original = radio.snapshot()
        session.startCellularSweep(.low600, repeating: false, receiverID: receiver.id, antenna: .a)
        for _ in 0..<100 where session.scanning { try await Task.sleep(for: .milliseconds(10)) }
        precondition(session.cellularStatus == "Simulated transient tuner error")
        for _ in 0..<100 where radio.snapshot().tuneEpoch == original.tuneEpoch || radio.snapshot().spectrum.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        let restored = radio.snapshot()
        precondition(!session.scanning && restored.running && restored.tuneEpoch > original.tuneEpoch &&
                     !restored.spectrum.isEmpty && restored.tunedFrequency == 94_900_000 && restored.mode == .broadcastFM,
                     "Failed scan did not resume the prior station")
        radio.stop()
        await radio.waitUntilStopped()
        print("PASS: RTL USB reindexing, decoder index resolution, and failed-scan playback recovery")
    }

    private static func checkGPSFixLossAndLicenseEdges() {
        var gps = GPSSignalData()
        let start = Date()
        func sentence(_ body: String) -> String {
            "$" + body + String(format: "*%02X", body.utf8.reduce(UInt8(0), ^))
        }
        gps.ingestNMEA(sentence("GPGGA,123519,3748.246,N,12224.738,W,1,06,0.9,25.2,M,-30.2,M,,"), now: start)
        gps.ingestNMEA(sentence("GPGSA,A,3,03,06,10,14,22,29,,,,,,,1.4,0.9,1.1,1"), now: start)
        let sky = sentence("GPGSV,1,1,01,03,19,178,32")
        gps.ingestNMEA(sky, now: start)
        precondition(gps.satellites(now: start, live: true).first?.used == true)
        let expired = start.addingTimeInterval(20)
        gps.ingestNMEA(sky, now: expired)
        precondition(gps.currentFix(now: expired, live: true) == nil &&
                     gps.satellites(now: expired, live: true).first?.used == false)
        gps.ingestNMEA(sentence("GPGGA,123539,,,,,0,00,99.9,,,,,,"), now: expired)
        precondition(gps.satellites(now: expired, live: false).first?.used == false)

        let band = CellularBand.low850
        var bins = [Float](repeating: -95, count: Int(band.width / FullFMSpectrum.binWidth))
        bins[1_562] = -30 // 881.496 MHz, 4 kHz below the block
        bins[1_687] = -60 // 882.496 MHz, 4 kHz inside the upper edge
        let sweep = CellularSpectrum(band: band, bins: bins, duration: 1)
        precondition(sweep.peak(in: 881_500_000..<882_500_000) == -60,
                     "Cellular peak included the adjacent bin or skipped the last in-range bin")
        precondition(sweep.peak(in: 881_496_000..<881_504_000) == -30)
        precondition(sweep.peak(in: 894_000_000..<894_008_000) == nil)
        print("PASS: GPS used-satellite expiry and cellular license block boundaries")
    }

    @MainActor private static func checkChannelActivityStorage() async {
        let url = URL(fileURLWithPath: ".build/channel-activity-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let boundary = calendar.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 15))!
        let period = DateInterval(start: boundary.addingTimeInterval(-3_600), duration: 7_200)
        let pin = PinnedStation.ID(frequency: 146_520_000, mode: .amateurFM)
        let otherMode = PinnedStation.ID(frequency: pin.frequency, mode: .broadcastFM)
        let log = ChannelActivityLog(url: url)
        log.note(pin, period: DateInterval(start: boundary.addingTimeInterval(-0.2), duration: 0.4),
                 active: true, calendar: calendar)
        log.note(pin, period: DateInterval(start: boundary.addingTimeInterval(4), duration: 0.3),
                 active: false, calendar: calendar)
        log.note(otherMode, period: DateInterval(start: boundary, duration: 0.3),
                 active: true, calendar: calendar)
        await log.flush()
        let reopened = ChannelActivityLog(url: url)
        let buckets = try! await reopened.read(pin, during: period)
        precondition(buckets.count == 2 && buckets[1].start == boundary,
                     "Stored activity did not split at the local hour boundary")
        precondition(abs(buckets[0].totals.active - 0.2) < 0.001)
        precondition(abs(buckets[1].totals.active - 0.2) < 0.001 &&
                     abs(buckets[1].totals.monitored - 0.5) < 0.001,
                     "Persisted coverage included a gap or another mode")

        var observation = ChannelActivityObservation()
        let instant = ContinuousClock.now
        precondition(observation.measure(frame: 1, active: true, time: boundary, instant: instant) == nil)
        precondition(observation.measure(frame: 1, active: true, time: boundary.addingTimeInterval(0.1),
                                         instant: instant.advanced(by: .milliseconds(100))) == nil)
        let valid = observation.measure(frame: 2, active: false, time: boundary.addingTimeInterval(0.2),
                                        instant: instant.advanced(by: .milliseconds(200)))
        precondition(valid?.1 == true && abs((valid?.0.duration ?? 0) - 0.2) < 0.001)
        precondition(observation.measure(frame: 3, active: true, time: boundary.addingTimeInterval(1),
                                         instant: instant.advanced(by: .seconds(1))) == nil,
                     "A receiver gap was counted as monitored time")
        print("PASS: pin scan activity without recording, durable hourly buckets, quiet coverage, stale-frame gaps")
    }

}
