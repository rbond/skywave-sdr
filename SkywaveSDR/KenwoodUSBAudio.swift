import Accelerate
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

struct KenwoodAudioDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let sampleRate: Double

    static func discover() -> [Self] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var value: CFString?; var size = UInt32(MemoryLayout<CFString?>.size)
            let result = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
            guard result == noErr, let value else { return "" }
            return value as String
        }
        return ids.compactMap { id in
            guard string(id, kAudioObjectPropertyManufacturer).localizedCaseInsensitiveContains("KENWOOD") else { return nil }
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size >= MemoryLayout<AudioBufferList>.size else { return nil }
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { buffer.deallocate() }
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, buffer) == noErr,
                  UnsafeMutableAudioBufferListPointer(buffer.assumingMemoryBound(to: AudioBufferList.self)).contains(where: { $0.mNumberChannels > 0 }) else { return nil }
            address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var rate: Float64 = 0; size = UInt32(MemoryLayout<Float64>.size)
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr else { return nil }
            let uid = string(id, kAudioDevicePropertyDeviceUID)
            guard !uid.isEmpty else { return nil }
            return Self(id: uid, name: string(id, kAudioObjectPropertyName), sampleRate: rate)
        }.sorted { $0.id < $1.id }
    }

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await withCheckedContinuation { c in AVCaptureDevice.requestAccess(for: .audio) { c.resume(returning: $0) } }
        default: return false
        }
    }
}

protocol KenwoodAudioInput: AnyObject, Sendable {
    func start(device: KenwoodAudioDevice, receive: @escaping @Sendable ([Float]) -> Void) throws
    func stop()
}

/// Selects a particular device UID before starting. Never captures the default microphone.
final class KenwoodUSBInput: KenwoodAudioInput, @unchecked Sendable {
    private var queue: AudioQueueRef?
    private var receive: (@Sendable ([Float]) -> Void)?

    func start(device: KenwoodAudioDevice, receive: @escaping @Sendable ([Float]) -> Void) throws {
        guard queue == nil, KenwoodAudioDevice.discover().contains(device), device.sampleRate == 48_000 else {
            throw KenwoodControlError.message("Select a connected Kenwood USB audio input running at 48 kHz.")
        }
        var format = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
            mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        self.receive = receive
        var created: AudioQueueRef?
        try check(AudioQueueNewInput(&format, { context, queue, buffer, _, _, _ in
            guard let context else { return }
            let input = Unmanaged<KenwoodUSBInput>.fromOpaque(context).takeUnretainedValue()
            let samples = buffer.pointee.mAudioData.assumingMemoryBound(to: Float.self)
            input.receive?(Array(UnsafeBufferPointer(start: samples, count: Int(buffer.pointee.mAudioDataByteSize) / 4)))
            AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        }, Unmanaged.passUnretained(self).toOpaque(), nil, nil, 0, &created))
        guard let created else { throw KenwoodControlError.message("The Kenwood USB audio queue could not be created.") }
        queue = created
        do {
            var uid = device.id as CFString
            try check(withUnsafePointer(to: &uid) { AudioQueueSetProperty(created, kAudioQueueProperty_CurrentDevice, $0, UInt32(MemoryLayout<CFString>.size)) })
            var actual: CFString = "" as CFString; var size = UInt32(MemoryLayout<CFString>.size)
            try check(withUnsafeMutablePointer(to: &actual) { AudioQueueGetProperty(created, kAudioQueueProperty_CurrentDevice, $0, &size) })
            guard actual as String == device.id else { throw KenwoodControlError.message("The audio input did not select the requested Kenwood device.") }
            for _ in 0..<3 {
                var buffer: AudioQueueBufferRef?
                try check(AudioQueueAllocateBuffer(created, 2_048 * 4, &buffer))
                guard let buffer else { throw KenwoodControlError.message("The USB audio buffer could not be allocated.") }
                try check(AudioQueueEnqueueBuffer(created, buffer, 0, nil))
            }
            try check(AudioQueueStart(created, nil))
        } catch { stop(); throw error }
    }
    func stop() {
        if let queue { AudioQueueStop(queue, true); AudioQueueDispose(queue, true) }
        queue = nil; receive = nil
    }
    deinit { stop() }
    private func check(_ result: OSStatus) throws {
        if result != noErr { throw KenwoodControlError.message("Kenwood USB audio failed (OSStatus \(result)). Check audio-input permission and the USB connection.") }
    }
}

struct KenwoodDeskAudioState: Sendable {
    var frames = 0
    var level: Float = -120
    var spectrum: [Float] = []
    var replaying = false
    var replaySeconds = 0
}

final class KenwoodDeskAudio: @unchecked Sendable {
    private let lock = NSLock()
    private var state = KenwoodDeskAudioState()
    private var volume: Float = 0.25
    private var muted = false
    private var playback: RadioAudio?
    private var nextSpectrum = ContinuousClock.now

    func start(monitor: Bool, equalizer: PlaybackEqualizerControls) throws {
        if monitor {
            let audio = RadioAudio(replaySeconds: 60, equalizer: equalizer)
            audio.setPlaybackVolume(lock.withLock { muted ? 0 : volume })
            try audio.start(); playback = audio
        }
    }
    func stop() { playback?.stop(); playback = nil }
    func setAudio(volume: Float, muted: Bool) {
        lock.withLock { self.volume = volume; self.muted = muted }
        playback?.setPlaybackVolume(muted ? 0 : volume)
    }
    func replay(_ enabled: Bool) { if enabled { playback?.startReplay() } else { playback?.goLive() } }
    func receive(_ mono: [Float]) {
        guard !mono.isEmpty else { return }
        let samples = mono.map { $0.isFinite ? max(-1, min(1, $0)) : 0 }
        var stereo: [Float] = []; stereo.reserveCapacity(samples.count * 2)
        for value in samples { stereo.append(value); stereo.append(value) }
        playback?.write(stereo, volume: 1)
        let level = 20 * log10f(max(0.000001, sqrt(samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count))))
        var spectrum: [Float]?
        if ContinuousClock.now >= nextSpectrum, samples.count >= 2_048 {
            spectrum = Self.spectrum(Array(samples.suffix(2_048)))
            nextSpectrum = .now.advanced(by: .milliseconds(100))
        }
        lock.withLock { state.frames += samples.count; state.level = level; if let spectrum { state.spectrum = spectrum } }
    }
    func snapshot() -> KenwoodDeskAudioState {
        var result = lock.withLock { state }
        if let stats = playback?.stats() { result.replaying = stats.replaying; result.replaySeconds = stats.historySeconds }
        return result
    }
    static func spectrum(_ samples: [Float]) -> [Float] {
        let n = 2_048
        guard samples.count == n, let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        let window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n - 1))) }
        var real = zip(samples, window).map(*), imaginary = [Float](repeating: 0, count: n)
        real.withUnsafeMutableBufferPointer { r in imaginary.withUnsafeMutableBufferPointer { i in
            var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
            vDSP_fft_zip(setup, &split, 1, 11, FFTDirection(FFT_FORWARD))
        } }
        let gain = window.reduce(0, +); let scale = 4 / (gain * gain)
        return (0..<(n / 2)).map { 10 * log10f(max(1e-12, (real[$0] * real[$0] + imaginary[$0] * imaginary[$0]) * scale / ($0 == 0 ? 4 : 1))) }
    }
}
