import Foundation
import Darwin

private typealias RTLCancel = @convention(c) (OpaquePointer) -> Int32
private typealias RTLCallback = @convention(c) (UnsafeMutablePointer<UInt8>?, UInt32, UnsafeMutableRawPointer?) -> Void
private final class RTLStreamContext {
    let receive: (UnsafeMutablePointer<UInt8>, Int) -> Void
    init(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Void) { self.receive = receive }
}

struct RadioDevice: Identifiable, Sendable { let id: UInt32; let name: String }
struct RadioSnapshot: Sendable {
    var devices: [RadioDevice] = []
    var status = "Ready to discover receivers"
    var running = false
    var spectrum: [Float] = []
    var activitySpectrum: [Float] = []
    var frame = 0
    var audioDiagnostics = ""
    var replaySeconds = 0
    var replaying = false
    var rfReading: RFReading?
    var rds = RDSInfo()
    var stereoLocked = false
    var hd = HDInfo()
    var aircraft: [AircraftTrack] = []
    var aircraftMessages = 0
    var aisVessels: [AISVessel] = []
    var aisMessages = 0
    var aisChannelCounts = [0, 0]
    var inputRate: UInt32 = 2_048_000
    var tunedFrequency: UInt32 = 0
    var tuneEpoch = 0
    var carrierMargin: Float = 0
    var mode: ReceiverMode = .broadcastFM
    var squelchOpen = false
    var tunerOffset: UInt32 = 0
}
// Additional hardware adapters implement this contract; displays only consume snapshots.
protocol RadioSource: Sendable {
    func discover()
    func start(device: UInt32, frequency: UInt32)
    func tune(_ frequency: UInt32)
    func stop()
    func snapshot() -> RadioSnapshot
}
protocol ScanRadio: RadioSource {
    func setCBSquelch(_ threshold: Float)
    func startReplay()
    func goLive()
    func setRFMeasurement(_ enabled: Bool)
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void)
    func clearAudioTap()
    func waitUntilStopped() async
    func setTransmissionCapture(_ enabled: Bool)
    func transmissionCapture(epoch: Int) -> TransmissionCapture?
    func setPersonalSquelch(_ threshold: Float)
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool)
    func setScanMuted(_ value: Bool)
    func selectHDProgram(_ value: UInt32)
    func setMode(_ mode: ReceiverMode)
    func setForceMono(_ value: Bool)
    func setAudio(volume: Float, muted: Bool)
    func tune(_ frequency: UInt32, mode: ReceiverMode?)
}
extension ScanRadio { func setCBSquelch(_ threshold: Float) {}
    func startReplay() {}
    func goLive() {}
    func setRFMeasurement(_ enabled: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) {}
    func clearAudioTap() {}
    func waitUntilStopped() async {}
    func setTransmissionCapture(_ enabled: Bool) {}
    func transmissionCapture(epoch: Int) -> TransmissionCapture? { nil }
    func setPersonalSquelch(_ threshold: Float) {} }
final class RTLRadio: ScanRadio, @unchecked Sendable {
    private let queue = DispatchQueue(label: "skywave.radio", qos: .userInitiated)
    private let lock = NSLock()
    private var state = RadioSnapshot()
    private var stopping = false
    private var activePlayback: RadioAudio?
    private var measuringRF = false
    private var audioTapForEpoch: (epoch: Int, receive: @Sendable ([Float], Date) -> Void)?
    private var captureTransmissions = false
    private var activeTransmissionCapture: (epoch: Int, buffer: TransmissionCapture)?

    func setTransmissionCapture(_ enabled: Bool) {
        lock.lock(); defer { lock.unlock() }
        captureTransmissions = enabled
    }

    func transmissionCapture(epoch: Int) -> TransmissionCapture? {
        lock.lock(); defer { lock.unlock() }
        guard captureTransmissions, activeTransmissionCapture?.epoch == epoch else { return nil }
        return activeTransmissionCapture?.buffer
    }
    func setRFMeasurement(_ enabled: Bool) { lock.lock(); measuringRF = enabled; lock.unlock() }
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) {
        lock.lock(); audioTapForEpoch = (epoch, receive); lock.unlock()
    }
    func clearAudioTap() {
        lock.lock(); audioTapForEpoch = nil; lock.unlock()
    }
    func waitUntilStopped() async {
        // The acquisition queue closes the USB handle before this barrier runs.
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }
    func startReplay() {
        lock.lock()
        let playback = audioMuted || scanMuted || measuringRF ? nil : activePlayback
        lock.unlock()
        playback?.startReplay()
    }
    func goLive() {
        lock.lock()
        let playback = activePlayback
        lock.unlock()
        playback?.goLive()
    }
    private var activeHandle: OpaquePointer?
    private var cancelStream: RTLCancel?
    private var requestedHDProgram: UInt32 = 0
    func selectHDProgram(_ value: UInt32) { lock.lock(); requestedHDProgram = value; lock.unlock() }
    private var requestedMode: ReceiverMode = .broadcastFM
    func setMode(_ mode: ReceiverMode) { lock.lock(); requestedMode = mode; lock.unlock() }
    private var scanMuted = false
    private var requestedEpoch = 0
    func setScanMuted(_ value: Bool) {
        lock.lock(); scanMuted = value; lock.unlock()
        if value { goLive() }
    }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode = .broadcastFM) -> Int {
        lock.lock(); defer { lock.unlock() }
        requestedFrequency = frequency; requestedMode = mode; requestedEpoch += 1
        return requestedEpoch
    }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (requestedFrequency,requestedMode,requestedHDProgram,state.running)
    }
    private var requestedFrequency: UInt32 = 100_000_000
    private var audioVolume: Float = 0.25
    private var audioMuted = false
    private var forceMono = false
    private var personalSquelch: Float = 0
    func setPersonalSquelch(_ value: Float) { lock.lock(); personalSquelch=value; lock.unlock() }
    private var cbSquelch: Float = 0
    func setCBSquelch(_ threshold: Float) { lock.lock(); cbSquelch=threshold; lock.unlock() }
    func setForceMono(_ value: Bool) { lock.lock(); forceMono = value; lock.unlock() }
    func setAudio(volume: Float, muted: Bool) {
        lock.lock(); audioVolume = volume; audioMuted = muted; lock.unlock()
        if muted { goLive() }
    }
    private var library: UnsafeMutableRawPointer?
    private func update(_ body: (inout RadioSnapshot) -> Void) { lock.lock(); defer { lock.unlock() }; body(&state) }
    func snapshot() -> RadioSnapshot { lock.lock(); defer { lock.unlock() }; return state }
    private func symbol<T>(_ name: String, _ type: T.Type) throws -> T {
        if library == nil,
           let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("librtlsdr.0.dylib") {
            library = dlopen(url.path, RTLD_NOW | RTLD_LOCAL)
        }
        guard let library else {
            throw RadioError.message("Skywave’s bundled USB driver couldn’t load. Check that you’re running the complete app on a supported Mac.")
        }
        guard let pointer = dlsym(library, name) else {
            throw RadioError.message("Skywave’s bundled USB driver is missing a required function.")
        }
        return unsafeBitCast(pointer, to: type)
    }
    func discover() {
        queue.async { [self] in
            do {
                let count = try symbol("rtlsdr_get_device_count", (@convention(c) () -> UInt32).self)
                let name = try symbol("rtlsdr_get_device_name", (@convention(c) (UInt32) -> UnsafePointer<CChar>?).self)
                let devices = (0..<count()).map { RadioDevice(id: $0, name: name($0).map { String(cString: $0) } ?? "RTL-SDR") }
                update { $0.devices = devices; $0.status = devices.isEmpty ? "No RTL-SDR found. Check USB connection." : "Select a receiver and start reception" }
            } catch { update { $0.status = error.localizedDescription } }
        }
    }
    func tune(_ frequency: UInt32, mode: ReceiverMode? = nil) { lock.lock(); requestedFrequency = frequency; if let mode { requestedMode = mode }; lock.unlock() }
    func tune(_ frequency: UInt32) { tune(frequency, mode:nil) }
    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopping = true
        if let handle = activeHandle, let cancel = cancelStream { _ = cancel(handle) }
    }
    func start(device: UInt32, frequency: UInt32) {
        lock.lock()
        guard !state.running else { lock.unlock(); return }
        state.hd = HDInfo(); state.stereoLocked = false; state.rds = RDSInfo(); state.running = true; stopping = false; requestedFrequency = frequency
        lock.unlock()
        queue.async { [self] in
            var handle: OpaquePointer?
            do {
                let open = try symbol("rtlsdr_open", (@convention(c) (UnsafeMutablePointer<OpaquePointer?>, UInt32) -> Int32).self)
                let close = try symbol("rtlsdr_close", (@convention(c) (OpaquePointer) -> Int32).self)
                let rate = try symbol("rtlsdr_set_sample_rate", (@convention(c) (OpaquePointer, UInt32) -> Int32).self)
                let frequencySetter = try symbol("rtlsdr_set_center_freq", (@convention(c) (OpaquePointer, UInt32) -> Int32).self)
                let gain = try symbol("rtlsdr_set_tuner_gain_mode", (@convention(c) (OpaquePointer, Int32) -> Int32).self)
                let reset = try symbol("rtlsdr_reset_buffer", (@convention(c) (OpaquePointer) -> Int32).self)
                let read = try symbol("rtlsdr_read_async", (@convention(c) (OpaquePointer, RTLCallback?, UnsafeMutableRawPointer?, UInt32, UInt32) -> Int32).self)
                let cancel = try symbol("rtlsdr_cancel_async", RTLCancel.self)
                guard open(&handle, device) == 0, let handle else { throw RadioError.message("Cannot open receiver. Quit other SDR apps, reconnect the USB receiver, then retry.") }
                lock.lock(); activeHandle = handle; cancelStream = cancel; lock.unlock()
                defer {
                    lock.lock(); activeHandle = nil; cancelStream = nil; lock.unlock()
                    _ = close(handle)
                }
                while true {
                    lock.lock()
                    let quit = stopping
                    let tuned = requestedFrequency
                    let currentMode = requestedMode
                    let epoch = requestedEpoch
                    lock.unlock()
                    if quit { break }
                    let inputRate = currentMode.radioRate
                    guard rate(handle,inputRate) == 0, gain(handle,0) == 0,
                          frequencySetter(handle,tuned+currentMode.tunerOffset) == 0, reset(handle) == 0 else {
                        throw RadioError.message("Receiver configuration failed")
                    }
                    let isAircraft = currentMode == .adsb
                    let isAIS = currentMode == .ais
                    let hasAudio = !isAircraft && !isAIS
                    lock.lock()
                    var captureReplay = hasAudio && !scanMuted && !measuringRF
                    let shouldCaptureTransmissions = hasAudio && captureTransmissions
                    lock.unlock()
                    let transmission = shouldCaptureTransmissions
                        ? TransmissionCapture(sampleRate: Int(currentMode.audioRate)) : nil
                    let playback = hasAudio ? RadioAudio(sampleRate: currentMode.audioRate, replaySeconds: captureReplay ? 60 : 0) : nil
                    try playback?.start()
                    lock.lock()
                    activePlayback = playback
                    activeTransmissionCapture = transmission.map { (epoch: epoch, buffer: $0) }
                    lock.unlock()
                    defer {
                        lock.lock()
                        activePlayback = nil
                        activeTransmissionCapture = nil
                        lock.unlock()
                        playback?.stop()
                    }
                    var decoder = FMDemodulator(mode:currentMode,frequency:tuned)
                    var aircraft = isAircraft ? AircraftSignalDecoder() : nil
                    var ais = isAIS ? AISSignalDecoder() : nil
                    var squelch = CBSquelch()
                    var carrierMargin: Float = 0
                    let hd = currentMode == .hdRadio ? try HDDecoder() : nil
                    var currentVolume: Float = 0
                    hd?.onAudio = { samples in
                        transmission?.append(samples)
                        playback?.write(samples, volume: currentVolume)
                    }
                    hd?.onDiscontinuity = { playback?.flush() }
                    var lastFrame = Date.distantPast
                    var streamError: Error?
                    update {
                        $0.rds = RDSInfo(); $0.hd = HDInfo(); $0.stereoLocked = false
                        $0.aircraft = []; $0.aircraftMessages = 0; $0.audioDiagnostics = ""
                        $0.aisVessels = []; $0.aisMessages = 0; $0.aisChannelCounts = [0, 0]
                        $0.mode=currentMode; $0.squelchOpen=false
                        $0.carrierMargin = 0; $0.tunerOffset = currentMode.tunerOffset
                        $0.inputRate = inputRate
                        $0.tunedFrequency = tuned; $0.tuneEpoch = epoch
                        $0.spectrum = []; $0.activitySpectrum = []; $0.rfReading = nil
                        $0.replaySeconds = 0; $0.replaying = false
                        $0.status = "Receiving · \(currentMode.rawValue) · automatic gain"
                    }
                    let context = RTLStreamContext { [self] pointer, length in
                        lock.lock()
                        let shouldCancel = stopping || requestedFrequency != tuned || requestedMode != currentMode || requestedEpoch != epoch
                        currentVolume = (audioMuted || scanMuted) ? 0 : audioVolume
                        let threshold = currentMode.isPersonalFM ? personalSquelch : cbSquelch
                        let measure = measuringRF
                        let shouldCaptureReplay = !scanMuted && !measuringRF
                        let mono = forceMono
                        let program = requestedHDProgram
                        let audioTap = audioTapForEpoch.flatMap { $0.epoch == epoch ? $0.receive : nil }
                        lock.unlock()
                        if shouldCancel { _ = cancel(handle); return }
                        guard length >= 2048, length % 2 == 0 else { return }
                        let receivedAt = audioTap.map { _ in Date() }
                        let bytes = Array(UnsafeBufferPointer(start:pointer,count:length))
                        if !hasAudio {
                            let now = Date()
                            aircraft?.ingest(bytes, now: now)
                            ais?.ingest(bytes, now: now)
                            if now.timeIntervalSince(lastFrame) >= 0.2 {
                                let tracks = aircraft?.tracks(now: now) ?? []
                                let count = aircraft?.messageCount ?? 0
                                let vessels = ais?.tracks(now: now) ?? []
                                let aisCount = ais?.messageCount ?? 0
                                let channels = ais?.channelCounts ?? [0, 0]
                                let spectrum = Self.spectrum(bytes)
                                update {
                                    $0.aircraft = tracks
                                    $0.aircraftMessages = count
                                    $0.aisVessels = vessels
                                    $0.aisMessages = aisCount
                                    $0.aisChannelCounts = channels
                                    $0.spectrum = spectrum
                                    $0.frame += 1
                                }
                                lastFrame = now
                            }
                            return
                        }
                        guard let playback else { return }
                        if !captureReplay && shouldCaptureReplay {
                            playback.enableReplay()
                            captureReplay = true
                        }
                        let processingStart = ProcessInfo.processInfo.systemUptime
                        var activitySpectrum: [Float] = []
                        if let hd {
                            hd.select(program)
                            do { try hd.process(bytes) }
                            catch { streamError = error; _ = cancel(handle); return }
                        } else {
                            decoder.forceMono = mono
                            var audio=decoder.process(bytes,count:length)
                            if let audioTap, let receivedAt, !audio.isEmpty { audioTap(audio, receivedAt) }
                            transmission?.append(audio)
                            if currentMode == .cbAM || currentMode.isPersonalFM {
                                let detailed=Self.spectrum(bytes,fftSize:8192,binCount:8192)
                                activitySpectrum = detailed
                                carrierMargin=currentMode.isPersonalFM ? VoiceSignalMeter.margin(detailed) : AMScanSignal.margin(detailed)
                                audio=squelch.process(audio,margin:carrierMargin,threshold:threshold)
                            }
                            playback.write(audio,volume:currentVolume)
                        }
                        let processingMS = (ProcessInfo.processInfo.systemUptime-processingStart)*1000
                        if Date().timeIntervalSince(lastFrame) > 0.05 {
                            let bins = Self.spectrum(bytes)
                            if currentMode == .broadcastAM || currentMode == .aviationAM || currentMode == .weather || currentMode == .amateurUSB {
                                activitySpectrum = Self.spectrum(bytes, fftSize: 8192, binCount: 8192)
                            }
                            let amMargin = currentMode == .broadcastAM ? AMScanSignal.margin(activitySpectrum) : carrierMargin
                            let audioStats = playback.stats()
                            let reading: RFReading?
                            if measure {
                                let wide = currentMode == .broadcastFM || currentMode == .hdRadio
                                let detail = wide ? bins : activitySpectrum.isEmpty
                                    ? Self.spectrum(bytes, fftSize: 8192, binCount: 8192) : activitySpectrum
                                reading = RFReading.measure(detail, rate: inputRate, offset: currentMode.tunerOffset,
                                                            wide: wide, upperSideband: currentMode == .amateurUSB)
                            } else { reading = nil }
                            update {
                                $0.rfReading = reading
                                $0.replaySeconds = audioStats.historySeconds
                                $0.replaying = audioStats.replaying
                                $0.squelchOpen=squelch.open
                                $0.carrierMargin = amMargin
                                $0.spectrum = bins; $0.activitySpectrum = activitySpectrum; $0.frame += 1
                                $0.rds = decoder.rdsInfo; $0.stereoLocked = decoder.stereoLocked
                                $0.hd = hd?.info ?? HDInfo()
                                $0.audioDiagnostics = String(format:"Audio buffer %d ms · gaps %d · dropped blocks %d · processing %.1f / %.1f ms · queued USB",Int(Double(audioStats.queuedFrames)/currentMode.audioRate*1000),audioStats.underruns,audioStats.overruns,processingMS,Double(length)/2/Double(inputRate)*1000)
                            }
                            lastFrame = Date()
                        }
                    }
                    let result = withExtendedLifetime(context) {
                        read(handle,{ pointer,length,opaque in
                            guard let pointer, let opaque else { return }
                            Unmanaged<RTLStreamContext>.fromOpaque(opaque).takeUnretainedValue().receive(pointer,Int(length))
                        },Unmanaged.passUnretained(context).toOpaque(),16,131072)
                    }
                    if let streamError { throw streamError }
                    lock.lock()
                    let finished = stopping, retune = requestedFrequency != tuned || requestedMode != currentMode || requestedEpoch != epoch
                    lock.unlock()
                    if finished { break }
                    guard result == 0, retune else { throw RadioError.message("USB stream ended (\(result)). Check the receiver connection.") }
                }
                update { $0.status = "Reception stopped" }
            } catch { update { $0.status = error.localizedDescription } }
            update { $0.running = false }
        }
    }
    // Windowed complex FFT. Values are relative dBFS, not calibrated RF power.
    static func spectrum(_ bytes: [UInt8], fftSize: Int = 1024, binCount: Int = 256) -> [Float] {
        let n = fftSize
        guard bytes.count >= n*2 else { return [] }
        var real = [Float](repeating: 0, count: n), imag = real
        for i in 0..<n {
            let w = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1)))
            real[i] = (Float(bytes[2*i]) - 127.5) / 128 * w
            imag[i] = (Float(bytes[2*i+1]) - 127.5) / 128 * w
        }
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { real.swapAt(i, j); imag.swapAt(i, j) }
        }
        var length = 2
        while length <= n {
            let angle = -2 * Double.pi / Double(length)
            for base in stride(from: 0, to: n, by: length) {
                for k in 0..<(length/2) {
                    let c = Float(cos(angle * Double(k))), s = Float(sin(angle * Double(k)))
                    let a = base+k, b = a+length/2
                    let tr = c*real[b] - s*imag[b], ti = s*real[b] + c*imag[b]
                    real[b] = real[a]-tr; imag[b] = imag[a]-ti
                    real[a] += tr; imag[a] += ti
                }
            }
            length *= 2
        }
        let bucket = n/binCount
        return (0..<binCount).map { bin in
            (0..<bucket).map { offset -> Float in
                let index = (bin*bucket+offset+n/2)%n
                return 10 * log10(max(1e-12, (real[index]*real[index]+imag[index]*imag[index])/Float(n*n)))
            }.max()!
        }
    }
}
