import Foundation
import Network

enum CheckFailure: Error { case timeout(String) }

@main
@MainActor
struct RemoteChecks {
    private struct OriginalAudioChunk: Codable { let sampleRate: Int; let pcm: Data }
    private enum OriginalMessage: Codable {
        case hello(version: Int, name: String)
        case audio(OriginalAudioChunk)
    }
    static func wait(_ label: String, seconds: Double = 12, until condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { throw CheckFailure.timeout(label) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    static func main() async throws {
        try protocolChecks()
        try stereoPCMChecks()
        try digitalChecks()
        throughputChecks()
        spectrumChecks()
        try aprsChecks()
        try kenwoodBandChecks()
        jitterChecks()
        try await audioRelayChecks()
        try await mixedAudioChecks()
        try await transportChecks()
        try await audioThreadChecks()
        print("PASS: remote framing, PCM, pairing validation, TLS authentication, bidirectional commands/audio and disconnect cleanup")
    }

    static func kenwoodBandChecks() throws {
        var row = RemoteKenwoodBandStatus(band: 0, frequency: 144_390_000, mode: 0, memoryMode: 0,
            squelch: 2, power: 2, readAt: Date(), isDataBand: true)
        row.configuration = "Last restored: Field setup · bands match last read"
        row.memoryChannel = 12
        precondition(row.valid && row.detail.contains("Configured TX power: Low"))
        precondition(RemoteKenwoodBandStatus.validRows(nil))
        precondition(!RemoteKenwoodBandStatus.validRows([row, row]))
        let invalid = RemoteKenwoodBandStatus(band: 1, frequency: nil, mode: nil, memoryMode: nil,
            squelch: nil, power: 99, readAt: Date(), isDataBand: false)
        precondition(!invalid.valid)
        var state = RemoteAPRSState(revision: 1, receiver: "TH-D74", status: "Connected", connected: true,
            callsign: "N0TEST", path: "", beaconBlocker: nil, stations: [], packets: [])
        let legacy = try JSONDecoder().decode(RemoteAPRSState.self, from: JSONEncoder().encode(state))
        precondition(legacy.kenwoodBands == nil)
        let connection = RemoteAPRSPacketConnection(id: UUID(), band: 0, frequency: 144_390_000,
            bitsPerSecond: 1200, power: 2, verifiedAt: Date(), kiss: true)
        state.packetConnection = connection
        state.kenwoodBands = [row]
        let decoded = try JSONDecoder().decode(RemoteAPRSState.self, from: JSONEncoder().encode(state))
        precondition(decoded.valid && decoded.kenwoodBands == [row] && decoded.packetConnection == connection)
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as! [String: Any]
        object.removeValue(forKey: "kenwoodBands")
        object.removeValue(forKey: "packetConnection")
        let old = try JSONDecoder().decode(RemoteAPRSState.self, from: JSONSerialization.data(withJSONObject: object))
        precondition(old.valid && old.kenwoodBands == nil && old.packetConnection == nil)
        precondition(!RemoteAPRSPacketConnection(id: UUID(), band: 2, frequency: 144_390_000, bitsPerSecond: 1200, power: nil, verifiedAt: Date(), kiss: true).valid)
        precondition(!RemoteAPRSPacketConnection(id: UUID(), band: 0, frequency: 144_390_000, bitsPerSecond: 115200, power: nil, verifiedAt: Date(), kiss: true).valid)
        let preview = RemoteBeaconPreview(id: UUID(), token: UUID(), tnc2: "N0TEST>APRS:Test", expiresAt: Date(), positionDescription: "Test", packetConnection: connection)
        let decodedPreview = try JSONDecoder().decode(RemoteBeaconPreview.self, from: JSONEncoder().encode(preview))
        precondition(decodedPreview.valid && decodedPreview.packetConnection == connection)
        state.kenwoodBands = [invalid]
        precondition(!state.valid)
        print("PASS: optional Kenwood status round trip, legacy snapshots, duplicate bands and invalid power rejection")
    }

    static func protocolChecks() throws {
        let key = try RemotePairing.newKey()
        precondition(key.count == 32 && (try? RemotePairing.normalize(key.lowercased())) == key)
        let grouped = key.enumerated().map { ($0.offset.isMultiple(of: 4) ? "- " : "") + String($0.element) }.joined()
        precondition((try? RemotePairing.normalize(grouped)) == key)
        for invalid in ["", "123456", String(repeating: "G", count: 32), String(repeating: "0", count: 33)] {
            precondition((try? RemotePairing.normalize(invalid)) == nil)
        }
        let messages: [RemoteMessage] = [
            .hello(version: 1, name: "Test iPhone"), .tune(frequency: 146_520_000, mode: "Amateur FM"),
            .stop, .listen(true), .ping, .failure("Receiver busy"), .watchSpectrum(true), .spectrum(nil),
            .selectReceiver("sdr:rtl-unit-1"), .selectKenwoodListeningBand(0), .startKenwoodListening,
            .status(RemoteRadioStatus(receiver: "Test SDR", detail: "Ready", running: true, receiving: true, canControl: false,
                frequency: 146_520_000, mode: "Amateur FM", minimumFrequency: 500_000, maximumFrequency: 1_766_000_000,
                step: 12_500, modes: ["Amateur FM"], profile: "Home", pinCount: 1,
                pins: [RemotePin(frequency: 146_520_000, mode: "Amateur FM", name: "Calling")],
                receivers: [RemoteReceiverChoice(id: "sdr:rtl-unit-1", name: "RTL-SDR", kind: "rtl", available: true, detail: "Available"),
                    RemoteReceiverChoice(id: "kenwood:test", name: "TH-D74", kind: "kenwood", available: false, detail: "In use by KISS APRS")],
                selectedReceiverID: "sdr:rtl-unit-1"))
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for message in messages {
            let frame = try SkywaveRemote.frame(message)
            precondition((try? SkywaveRemote.frameSize(Data(frame.prefix(4)))) == frame.count - 4)
            let decoded = try JSONDecoder().decode(RemoteMessage.self, from: frame.dropFirst(4))
            let original = try encoder.encode(message)
            let roundTrip = try encoder.encode(decoded)
            precondition(original == roundTrip)
        }
        if case .status(var radio) = messages.last! {
            let legacy = try JSONDecoder().decode(RemoteRadioStatus.self, from: JSONEncoder().encode(radio))
            precondition(legacy.listeningBand == nil && legacy.pinFilter == nil && legacy.dstarAudio == nil)
            radio.listeningBand = 0
            radio.pinFilter = RemotePinFilter(total: 4, compatible: 1, context: "Kenwood Band A")
            let roundTrip = try JSONDecoder().decode(RemoteRadioStatus.self, from: JSONEncoder().encode(radio))
            precondition(roundTrip.listeningBand == 0 && roundTrip.pinFilter?.valid == true && roundTrip.pinFilter?.hidden == 3)
            let dstar = RemoteDStarAudioStatus(sessionID: UUID(), phase: .listening)
            precondition(dstar.valid && dstar.canListen)
            precondition(!RemoteDStarAudioStatus(sessionID: nil, phase: .listening).valid)
            precondition(!RemoteDStarAudioStatus(sessionID: UUID(), phase: .failed).valid)
            precondition(!RemoteDStarAudioStatus(sessionID: UUID(), phase: .stopping).canListen)
            radio.dstarAudio = dstar
            let audioRoundTrip = try JSONDecoder().decode(RemoteRadioStatus.self, from: JSONEncoder().encode(radio))
            precondition(audioRoundTrip.dstarAudio == dstar)
            for filter in [RemotePinFilter(total: -1, compatible: 0, context: "A"),
                           RemotePinFilter(total: 1, compatible: 2, context: "A"),
                           RemotePinFilter(total: 1, compatible: -1, context: "A"),
                           RemotePinFilter(total: 100_001, compatible: 0, context: "A"),
                           RemotePinFilter(total: 1, compatible: 0, context: ""),
                           RemotePinFilter(total: 1, compatible: 0, context: String(repeating: "x", count: 321))] {
                precondition(!filter.valid)
            }
        } else { preconditionFailure() }
        let legacy = try JSONDecoder().decode(RemoteMessage.self, from: Data(#"{"hello":{"version":1,"name":"Original Mac"}}"#.utf8))
        guard case .hello(1, "Original Mac", nil) = legacy else { preconditionFailure("Legacy hello no longer decodes") }
        let extendedHello = try JSONEncoder().encode(RemoteMessage.hello(version: 1, name: "Updated Mac",
            capabilities: [SkywaveRemote.spectrumCapability, SkywaveRemote.stereoPCMCapability]))
        guard case .hello(1, "Updated Mac") = try JSONDecoder().decode(OriginalMessage.self, from: extendedHello) else {
            preconditionFailure("Old phones no longer decode the new Mac hello")
        }
        for header in [Data(), Data([0, 0, 0]), Data([0, 0, 0, 0]), Data([255, 255, 255, 255]), Data([0, 4, 0, 1])] {
            precondition((try? SkywaveRemote.frameSize(header)) == nil)
        }
        precondition((try? SkywaveRemote.frame(.failure(String(repeating: "x", count: SkywaveRemote.maximumFrameSize)))) == nil)
        let chunk = RemoteAudioChunk.encode(stereo: [-1, -1, 0.5, 0.5, -0.5, 0.5, .nan, .infinity, 2, 2], sampleRate: 48_000)!
        let samples = try chunk.stereoSamples()
        precondition(samples.count == 10 && abs(samples[0] + 1) < 0.0001)
        precondition(abs(samples[2] - 0.5) < 0.0001 && samples[4] == 0 && samples[6] == 0)
        precondition(samples[8] <= 1 && samples[8] > 0.999)
        precondition(RemoteAudioChunk.encode(stereo: [0], sampleRate: 48_000) == nil)
        precondition(RemoteAudioChunk.encode(stereo: [0, 0], sampleRate: 12_000) == nil)
        precondition((try? RemoteAudioChunk(sampleRate: 48_000, pcm: Data([1])).stereoSamples()) == nil)
        precondition((try? RemoteAudioChunk(sampleRate: 12_000, pcm: Data([0, 0])).stereoSamples()) == nil)
        let original = OriginalMessage.audio(OriginalAudioChunk(sampleRate: chunk.sampleRate, pcm: chunk.pcm))
        let payload = try JSONEncoder().encode(original)
        guard case .audio(var stamped) = try JSONDecoder().decode(RemoteMessage.self, from: payload) else {
            preconditionFailure("Legacy audio no longer decodes")
        }
        precondition(stamped.sequence == nil && stamped.capturedAt == nil && stamped.channels == nil)
        precondition(stamped.channelCount == 1 && (try? stamped.stereoSamples()) == samples)
        stamped.sequence = 42
        stamped.capturedAt = Date(timeIntervalSinceReferenceDate: 800_000_000.125)
        let frame = try SkywaveRemote.frame(.audio(stamped)).dropFirst(4)
        guard case .audio(let legacyAudio) = try JSONDecoder().decode(OriginalMessage.self, from: frame),
              case .audio(let currentAudio) = try JSONDecoder().decode(RemoteMessage.self, from: frame) else {
            preconditionFailure("Stamped audio no longer decodes")
        }
        precondition(legacyAudio.sampleRate == chunk.sampleRate && legacyAudio.pcm == chunk.pcm)
        precondition(currentAudio.sequence == stamped.sequence && currentAudio.capturedAt == stamped.capturedAt)
        precondition(currentAudio.pcm == chunk.pcm && currentAudio.sampleRate == chunk.sampleRate)
        print("PASS: protocol bounds, all message kinds, key normalization and PCM conversion")
    }

    static func stereoPCMChecks() throws {
        for rate in [44_100, 48_000] {
            let source: [Float] = [1, -1, 0.5, 0, 0, -0.25, .nan, 2, -2, .infinity]
            let stereo = RemoteAudioChunk.encode(stereo: source, sampleRate: rate, channels: 2)!
            let mono = RemoteAudioChunk.encode(stereo: source, sampleRate: rate)!
            precondition(stereo.channels == 2 && stereo.pcm.count == source.count * 2)
            precondition(stereo.pcm.prefix(8) == Data([0xff, 0x7f, 1, 0x80, 0, 0x40, 0, 0]))
            precondition(mono.channels == nil && mono.pcm.count == source.count)
            let legacySamples = try mono.stereoSamples()
            precondition(legacySamples.count == source.count && legacySamples[0] == 0 && legacySamples[1] == 0)
            let payload = try SkywaveRemote.frame(.audio(stereo)).dropFirst(4)
            guard case .audio(let received) = try JSONDecoder().decode(RemoteMessage.self, from: payload) else {
                preconditionFailure("Stereo audio no longer decodes")
            }
            let samples = try received.stereoSamples()
            let expected: [Float] = [1, -1, 0.5, 0, 0, -0.25, 0, 1, -1, 0]
            precondition(received.channelCount == 2 && received.sampleRate == rate && samples.count == expected.count)
            precondition(zip(samples, expected).allSatisfy { abs($0 - $1) < 0.0001 })
        }
        for channels in [Int.min, -1, 0, 3, Int.max] {
            precondition(RemoteAudioChunk.encode(stereo: [0, 0], sampleRate: 48_000, channels: channels) == nil)
            let bad = RemoteAudioChunk(sampleRate: 48_000, pcm: Data(count: 4), channels: channels)
            precondition((try? bad.stereoSamples()) == nil)
        }
        for count in [0, 1, 2, 3, 6, 96_004] {
            let bad = RemoteAudioChunk(sampleRate: 48_000, pcm: Data(count: count), channels: 2)
            precondition((try? bad.stereoSamples()) == nil)
        }
        for channels in [1, 2] {
            // -1 as a signed PCM16 integer gives 0xff bytes, the worst case for escaped base64.
            let frames = channels == 2 ? RemoteAudioChunk.maximumStereoFrames : 48_000
            let source = [Float](repeating: -1 / 32_767, count: frames * 2)
            var largest = RemoteAudioChunk.encode(stereo: source, sampleRate: 48_000, channels: channels)!
            precondition(largest.pcm == Data(repeating: 0xff, count: 96_000))
            largest.capturedAt = Date()
            largest.sequence = .max
            let frame = try SkywaveRemote.frame(.audio(largest))
            precondition(frame.count - 4 <= SkywaveRemote.maximumFrameSize)
            precondition(RemoteAudioChunk.encode(stereo: source + [0, 0], sampleRate: 48_000, channels: channels) == nil)
        }
        print("PASS: stereo PCM16 separation, mono fallback, channel validation and worst-case framing")
    }

    static func throughputChecks() {
        var meter = RemoteThroughput(), other = RemoteThroughput()
        precondition(meter.sample(totalBytes: 0, now: 0) == 0)
        for step in 1...8 {
            precondition(meter.sample(totalBytes: UInt64(step * 64_000), now: Double(step) / 2) == 128_000)
        }
        precondition(other.sample(totalBytes: 9_000_000, now: 4) == 0)
        precondition(other.sample(totalBytes: 9_005_000, now: 4.5) == 10_000)
        for step in 9...12 { _ = meter.sample(totalBytes: 512_000, now: Double(step) / 2) }
        precondition(meter.bytesPerSecond == 0, "Idle throughput did not decay to zero")
        precondition(meter.sample(totalBytes: 100, now: 6.5) == 0, "Counter reset produced a spike")
        precondition(meter.sample(totalBytes: 10_000_000, now: 12) == 0, "Stale sampling gap produced a spike")
        precondition(meter.sample(totalBytes: 10_000_000, now: 11) == 0)
        precondition(meter.sample(totalBytes: 10_000_000, now: .nan) == 0)
        precondition(RemoteThroughput.label(128_000) == "1.02 Mb/s" && RemoteThroughput.label(96_000) == "768 kb/s")
        print("PASS: per-phone throughput, recent average, idle decay, stale/counter/clock resets and decimal bit-rate labels")
    }

    static func digitalChecks() throws {
        let id = UUID()
        let decode = RemoteDigitalDecode(id: "decode", time: Date(), mode: "FT8", frequency: 14_074_000,
            snr: -14, audioOffset: 1_500, timingOffset: 0.2, message: "CQ K1ABC FN31", station: "K1ABC", grid: "FN31", latitude: 41.5, longitude: -73)
        let state = RemoteDigitalState(sessionID: id, running: true, receiving: true, decoding: false, canControl: true,
            mode: "FT8", frequency: 14_074_000, receiverID: "sdr:test", receiver: "SDRplay", detail: "Receiving",
            availableModes: [.ft8, .ft4, .wspr], receivers: [.init(id: "sdr:test", name: "SDRplay", available: false, detail: "Digital Modes", minimum: 1_000, maximum: 2_000_000_000)], decodes: [decode])
        precondition(state.valid && decode.valid)
        let frame = RemoteDigitalSpectrum(sessionID: id, end: Date(), levels: Data(repeating: 90, count: 321), waterfall: Data(repeating: 50, count: 321))
        precondition(frame.valid)
        let request = RemoteDigitalRequest(id: UUID(), receiverID: nil, mode: .ft8, frequency: 14_074_000)
        precondition(request.valid)
        precondition(!RemoteDigitalRequest(id: UUID(), receiverID: nil, mode: .ft8, frequency: 100_000_000).valid)
        precondition(!RemoteDigitalSpectrum(sessionID: id, end: Date(), levels: Data(), waterfall: Data()).valid)
        precondition(!RemoteDigitalSpectrum(sessionID: id, end: Date(timeIntervalSince1970: 1e100), levels: frame.levels, waterfall: frame.waterfall).valid)
        let messages: [RemoteMessage] = [.watchDigital(true), .startDigital(request), .stopDigital(UUID()),
            .digital(state), .digitalSpectrum(frame), .digitalSpectrum(nil), .digitalResult(.init(id: request.id, success: true, message: "Started"))]
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        for message in messages {
            let encoded = try encoder.encode(message)
            let roundTrip = try JSONDecoder().decode(RemoteMessage.self, from: encoded)
            let reencoded = try encoder.encode(roundTrip)
            precondition(reencoded == encoded)
        }
        for mode in RemoteDigitalMode.allCases {
            precondition(mode.presets.contains { $0.frequency == mode.defaultFrequency })
            precondition(Set(mode.presets.map(\.frequency)).count == mode.presets.count)
        }
        print("PASS: Digital Modes capabilities/messages, FT8/FT4/WSPR presets, receiver/result/grid round trips and bounded signal validation")
    }

    static func aprsChecks() throws {
        let owner = UUID(), other = UUID(), context = UUID(), request = UUID(), now = Date()
        var approvals = RemoteBeaconApprovals()
        let entry = approvals.prepare(owner: owner, request: request, context: context, now: now)
        precondition(approvals.consume(owner: other, token: entry.token, context: context, now: now) == nil)
        precondition(approvals.consume(owner: owner, token: entry.token, context: context, now: now)?.request == request)
        precondition(approvals.consume(owner: owner, token: entry.token, context: context, now: now) == nil)
        let replaced = approvals.prepare(owner: owner, request: UUID(), context: context, now: now)
        let replacement = approvals.prepare(owner: owner, request: UUID(), context: context, now: now)
        precondition(approvals.consume(owner: owner, token: replaced.token, context: context, now: now) == nil)
        precondition(approvals.consume(owner: owner, token: replacement.token, context: UUID(), now: now) == nil)
        let expired = approvals.prepare(owner: owner, request: UUID(), context: context, now: now)
        precondition(approvals.consume(owner: owner, token: expired.token, context: context, now: now.addingTimeInterval(60)) == nil)
        let disconnected = approvals.prepare(owner: owner, request: UUID(), context: context, now: now)
        approvals.remove(owner)
        precondition(approvals.consume(owner: owner, token: disconnected.token, context: context, now: now) == nil)
        for (lat, lon) in [(Double.nan, 0), (0, .infinity), (91, 0), (0, -181)] {
            precondition(!RemoteBeaconDraft.validPosition(lat, lon))
        }
        let draft = RemoteBeaconDraft(id: request, latitude: 39.5, longitude: -104.5, symbol: "[", comment: "Test", positionDescription: "Manual")
        precondition(draft.valid)
        precondition(!RemoteBeaconDraft(id: request, latitude: 0, longitude: 0, symbol: "x", comment: "", positionDescription: "").valid)
        precondition(!RemoteBeaconDraft(id: request, latitude: 0, longitude: 0, symbol: "[", comment: "\n", positionDescription: "").valid)
        let stations = (0..<80).map { i in
            RemoteAPRSStation(id: "STATION\(i)", source: "N0TEST", heardAt: now, latitude: 39.5, longitude: -104.5,
                positionAt: now, detail: String(repeating: "\"", count: 256), weather: String(repeating: "x", count: 160))
        }
        let packets = (0..<60).map { _ in RemoteAPRSPacket(id: UUID(), time: now, source: "N0TEST",
            line: String(repeating: "\"", count: 512), message: String(repeating: "x", count: 256)) }
        let state = RemoteAPRSState(revision: 1, receiver: "TH-D74", status: "Connected", connected: true,
            callsign: "N0TEST", path: "WIDE1-1", beaconBlocker: nil, stations: stations, packets: packets)
        precondition(state.valid)
        var controlledState = state
        controlledState.service = RemoteAPRSServiceState(running: false, canStart: true, canStop: false,
            portName: "TH-D74", startBlocker: nil, transmitEnabled: false)
        precondition(controlledState.valid)
        let legacyAPRS = try JSONDecoder().decode(RemoteAPRSState.self, from: JSONEncoder().encode(state))
        precondition(legacyAPRS.service == nil, "Build 4 APRS snapshots must still decode")
        let messages: [RemoteMessage] = [.watchAPRS(true), .aprs(state), .aprs(controlledState), .prepareBeacon(draft),
            .setAPRSService(id: request, running: true, allowTransmit: false),
            .aprsServiceResult(RemoteBeaconResult(id: request, message: "Starting")),
            .beaconPreview(RemoteBeaconPreview(id: request, token: entry.token, tnc2: "N0TEST>APRS:=3930.00N/10430.00W[Test", expiresAt: now, positionDescription: "Manual")),
            .sendBeacon(token: entry.token), .beaconResult(RemoteBeaconResult(id: request, message: "Handed to TNC"))]
        for message in messages {
            let frame = try SkywaveRemote.frame(message)
            let decoded = try JSONDecoder().decode(RemoteMessage.self, from: frame.dropFirst(4))
            let encoded = try JSONEncoder().encode(message)
            let reencoded = try JSONEncoder().encode(decoded)
            precondition(encoded.count == reencoded.count)
        }
        let tooMany = RemoteAPRSState(revision: 2, receiver: "", status: "", connected: false, callsign: "", path: "", beaconBlocker: nil,
            stations: stations + stations, packets: packets)
        precondition(!tooMany.valid)
        print("PASS: APRS snapshot bounds/round trips, invalid positions, single-use/peer-bound approvals, expiry, replacement, context changes and disconnect")
    }

    static func spectrumChecks() {
        var bins = [Float](repeating: -95, count: 8192)
        bins[3584] = -12; bins[3500] = .nan
        let frame = RemoteSpectrumFrame.make(bins: bins, frequency: 100_000_000, mode: "Amateur USB", sequence: 10,
            sampleRate: 2_048_000, offset: 128_000, span: 48_000)!
        precondition(frame.valid && frame.levels.count == 192)
        precondition(frame.frequency(at: 0.5) == 100_000_000 && frame.powers[96] == -12)
        precondition(frame.frequency(at: .nan) == nil)
        precondition(RemoteSpectrumFrame.make(bins: [], frequency: 1, mode: "FM", sequence: 0, sampleRate: 0, offset: 0, span: 1) == nil)
        let reduced = RemoteSpectrumFrame.make(bins: bins, frequency: 100_000_000, mode: "FM", sequence: 11,
            sampleRate: 2_048_000, offset: 0, span: 2_048_000)!
        precondition(reduced.levels.count == 512 && reduced.powers.max() == -12)
        let extreme = RemoteSpectrumFrame.make(bins: [.greatestFiniteMagnitude, -.greatestFiniteMagnitude, .nan, .infinity],
            frequency: 1_000_000, mode: "FM", sequence: 0, sampleRate: 1_000_000, offset: 0, span: 1_000_000)!
        precondition(extreme.powers == [-0.5, -128, -128, -128])
        var history = RemoteWaterfallHistory(depth: 3)
        precondition(history.append(frame) && !history.append(frame))
        for sequence in 11...15 {
            precondition(history.append(RemoteSpectrumFrame(frequency: frame.frequency, mode: frame.mode, sequence: sequence,
                lowerHz: frame.lowerHz, upperHz: frame.upperHz, levels: frame.levels)))
        }
        precondition(history.rows.count == 3 && !history.append(frame))
        precondition(history.append(reduced) && history.rows.count == 1, "Waterfall geometry did not reset")
        history.clear(); precondition(history.frame == nil && history.rows.isEmpty)
        print("PASS: RF tuner-offset mapping, peak-preserving reduction, finite quantization, tap tuning and bounded waterfall history")
    }

    static func jitterChecks() {
        for rate in [48_000, 44_100] {
            let frames = rate / 100
            let buffered = AudioSampleBuffer(channels: 2, sampleRate: rate, prebufferSeconds: 0.35, capacitySeconds: 2)
            let old = AudioSampleBuffer(channels: 2, sampleRate: rate, prebufferSeconds: 0.15, capacitySeconds: 2)
            let block = [Float](repeating: 0.2, count: frames * 2)
            var held = 0
            var left = [Float](repeating: 0, count: frames), right = left
            for tick in 0..<6000 {
                // 200 ms of network jitter every five seconds, followed by the
                // delayed blocks. No samples are lost by the simulated transport.
                if tick >= 500 && tick % 500 < 20 { held += 1 }
                else {
                    for _ in 0...held { buffered.write(block, volume: 1); old.write(block, volume: 1) }
                    held = 0
                }
                for ring in [buffered, old] {
                    _ = left.withUnsafeMutableBufferPointer { l in
                        right.withUnsafeMutableBufferPointer { r in ring.render(into: l.baseAddress!, right: r.baseAddress!, frames: frames) }
                    }
                }
            }
            precondition(buffered.stats().underruns == 0 && buffered.stats().overruns == 0)
            precondition(old.stats().underruns > 0, "The jitter fixture did not reproduce gaps in the old buffer")
        }
        print("PASS: 60-second periodic-jitter simulations at 48/44.1 kHz reproduce old gaps and keep the new buffer continuous")
    }

    private final class AudioProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var chunks: [RemoteAudioChunk] = []
        var received: [RemoteAudioChunk] { lock.withLock { chunks } }
        func accept(_ chunk: RemoteAudioChunk) {
            precondition(chunk.sequence != nil && chunk.capturedAt != nil)
            lock.withLock { chunks.append(chunk) }
        }
    }

    static func audioRelayChecks() async throws {
        // Hold the first delivery while exactly 128 more chunks enter the FIFO.
        let gate = DispatchSemaphore(value: 0)
        let probe = AudioProbe()
        let relay = RemoteAudioRelay { chunk in
            probe.accept(chunk)
            if chunk.sequence == 1 { _ = gate.wait(timeout: .now() + 15) }
        }
        defer { gate.signal(); relay.stop() }
        let block = [Float](repeating: 0.25, count: 960)
        let started = Date()
        relay.receive(block, sampleRate: 48_000)
        try await wait("first relay block") { probe.received.count == 1 }
        for _ in 0..<129 { relay.receive(block, sampleRate: 48_000) }
        let beforeDrain = Date()
        precondition(relay.droppedFrames == 480)
        gate.signal()
        try await wait("full relay drain") { probe.received.count == 129 }
        for (index, chunk) in probe.received.enumerated() {
            precondition(chunk.sampleRate == 48_000 && chunk.pcm.count == 960)
            precondition(chunk.sequence == UInt64(index + 1))
            precondition((started...beforeDrain).contains(chunk.capturedAt!))
        }
        // The next recipient joins the same relay after the dropped chunk.
        let next = AudioProbe()
        relay.setDelivery { next.accept($0) }
        relay.receive(block, sampleRate: 48_000)
        try await wait("relay gap") { next.received.count == 1 }
        precondition(next.received[0].sequence == 131)
        let other = RemoteAudioRelay { next.accept($0) }
        defer { other.stop() }
        other.receive(block, sampleRate: 48_000)
        try await wait("independent receiver") { next.received.count == 2 }
        precondition(next.received[1].sequence == 1)
        print("PASS: optional audio telemetry, relay input times, FIFO loss and independent receiver sequences")
    }

    static func mixedAudioChecks() async throws {
        let legacy = AudioProbe(), phone = AudioProbe()
        let relay = RemoteAudioRelay { _ in preconditionFailure("Stale recipient") }
        defer { relay.stop() }
        relay.setListeners(mono: { legacy.accept($0) }, stereo: { phone.accept($0) })
        // Opposite channels cancel completely only on the legacy connection.
        let input: [Float] = (0..<96_000).map { $0.isMultiple(of: 2) ? 0.25 : -0.25 }
        relay.receive(input, sampleRate: 44_100, stereo: true)
        relay.receive([0.25, 0.25], sampleRate: 48_000)
        try await wait("dual format delivery") { legacy.received.count == 3 && phone.received.count == 3 }
        var joined: [Float] = []
        for (i, pair) in zip(legacy.received, phone.received).enumerated() {
            let (old, new) = pair
            precondition(old.channels == nil && old.sequence == UInt64(i + 1))
            precondition(new.sequence == old.sequence && new.capturedAt == old.capturedAt)
            if i < 2 {
                precondition(old.pcm.allSatisfy { $0 == 0 })
                precondition(new.channelCount == 2 && new.sampleRate == 44_100)
                joined += try new.stereoSamples()
            } else {
                precondition(new.channels == nil && new.pcm == old.pcm && new.sampleRate == 48_000)
            }
        }
        precondition(joined == input && relay.droppedFrames == 0)
        let output = AudioSampleBuffer(channels: 2, sampleRate: 44_100, prebufferSeconds: 0.35, capacitySeconds: 2)
        output.write(joined, volume: 0.7)
        var left = [Float](repeating: 0, count: 512), right = left
        output.render(into: &left, right: &right, frames: 512)
        precondition(left.allSatisfy { $0 == 0.175 } && right.allSatisfy { $0 == -0.175 })
        print("PASS: simultaneous legacy and stereo listeners, bounded HD packets and automatic mono fallback")
    }

    private static func stallUI() { Thread.sleep(forTimeInterval: 0.35) }

    static func audioThreadChecks() async throws {
        let key = try RemotePairing.newKey()
        let listener = try NWListener(using: RemotePairing.parameters(key: key), on: .any)
        var source: RemoteConnection?
        var listenerReady = false
        var connectionFailure: String?
        listener.stateUpdateHandler = { state in
            Task { @MainActor in if case .ready = state { listenerReady = true } }
        }
        listener.newConnectionHandler = { raw in
            Task { @MainActor in
                source = RemoteConnection(raw)
                source?.onClose = { connectionFailure = $0 }
                source?.start()
            }
        }
        listener.start(queue: .main)
        defer { listener.cancel(); source?.close(nil) }
        try await wait("audio listener") { listenerReady }
        let client = RemoteConnection(NWConnection(host: "127.0.0.1", port: listener.port!, using: try RemotePairing.parameters(key: key)))
        let probe = AudioProbe()
        client.setAudioReceiver { chunk in probe.accept(chunk) }
        client.onClose = { connectionFailure = $0 }
        client.start()
        defer { client.close(nil) }
        try await wait("background audio ready") { (client.ready && source?.ready == true) || connectionFailure != nil }
        precondition(connectionFailure == nil, connectionFailure ?? "")
        let sender = source!
        let relay = RemoteAudioRelay { chunk in sender.sendAudio(chunk) }
        defer { relay.stop() }
        DispatchQueue.global(qos: .userInitiated).async {
            for _ in 0..<40 {
                relay.receive([Float](repeating: 0.25, count: 960), sampleRate: 48_000)
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        stallUI()
        precondition(probe.received.count >= 5, "Audio delivery waited for the stalled main actor")
        try await wait("lossless background audio") { probe.received.count == 40 }
        precondition(probe.received.allSatisfy { $0.sampleRate == 48_000 && $0.pcm.count == 960 })
        for (index, chunk) in probe.received.enumerated() { precondition(chunk.sequence == UInt64(index + 1)) }
        precondition(relay.droppedFrames == 0)
        relay.setListeners(mono: nil, stereo: { sender.sendAudio($0) })
        let stereo: [Float] = (0..<480).map { $0.isMultiple(of: 2) ? 0.25 : -0.5 }
        relay.receive(stereo, sampleRate: 48_000, stereo: true)
        try await wait("encrypted stereo block") { probe.received.count == 41 }
        let received = probe.received[40]
        let samples = try received.stereoSamples()
        precondition(received.channelCount == 2 && received.sequence == 41 && samples == stereo)
        print("PASS: real TLS audio continues during a 350 ms UI stall and switches from mono to separate stereo channels")
    }

    static func transportChecks() async throws {
        let key = try RemotePairing.newKey()
        let listener = try NWListener(using: RemotePairing.parameters(key: key), on: .any)
        var port: NWEndpoint.Port?
        var accepted: [RemoteConnection] = []
        var hellos = 0
        var tunes = 0
        var stops = 0
        var audioReceived = 0
        var invalidFrameClosed = false
        var listenerError: NWError?
        listener.stateUpdateHandler = { state in
            Task { @MainActor in
                if case .ready = state { port = listener.port }
                if case .failed(let error) = state { listenerError = error }
            }
        }
        listener.newConnectionHandler = { raw in
            Task { @MainActor in
                let peer = RemoteConnection(raw)
                accepted.append(peer)
                peer.onMessage = { [weak peer] message in
                    switch message {
                    case .hello: hellos += 1; peer?.send(.hello(version: 1, name: "Test Mac"))
                    case .tune(let hz, let mode):
                        precondition(hz == 146_520_000 && mode == "Amateur FM")
                        tunes += 1
                        peer?.send(.audio(RemoteAudioChunk.encode(stereo: [0.25, 0.25, -0.25, -0.25], sampleRate: 48_000)!))
                    case .stop: stops += 1
                    default: break
                    }
                }
                peer.onClose = { reason in
                    if reason == RemoteError.invalidFrame.localizedDescription { invalidFrameClosed = true }
                }
                peer.start()
            }
        }
        listener.start(queue: .main)
        defer { listener.cancel(); accepted.forEach { $0.close(nil) } }
        try await wait("listener ready") { port != nil || listenerError != nil }
        if let listenerError { throw listenerError }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port!)
        let client = RemoteConnection(NWConnection(to: endpoint, using: try RemotePairing.parameters(key: key)))
        var paired = false
        var clientClosed = false
        client.onReady = { [weak client] in client?.send(.hello(version: 1, name: "Test iPhone")) }
        client.onMessage = { [weak client] message in
            if case .hello = message {
                paired = true
                client?.send(.tune(frequency: 146_520_000, mode: "Amateur FM"))
                client?.send(.stop)
            }
            if case .audio(let chunk) = message {
                let samples = try! chunk.stereoSamples()
                precondition(abs(samples[0] - 0.25) < 0.0001 && abs(samples[2] + 0.25) < 0.0001)
                audioReceived += 1
            }
        }
        client.onClose = { _ in clientClosed = true }
        client.start()
        defer { client.close(nil) }
        try await wait("pairing, tuning and audio") { paired && tunes == 1 && stops == 1 && audioReceived == 1 }
        let outbound: [RemoteMessage] = [.hello(version: 1, name: "Test iPhone"), .tune(frequency: 146_520_000, mode: "Amateur FM"), .stop]
        let inbound: [RemoteMessage] = [.hello(version: 1, name: "Test Mac"), .audio(RemoteAudioChunk.encode(stereo: [0.25, 0.25, -0.25, -0.25], sampleRate: 48_000)!)]
        let sent = try outbound.reduce(UInt64(0)) { try $0 + UInt64(SkywaveRemote.frame($1).count) }
        let received = try inbound.reduce(UInt64(0)) { try $0 + UInt64(SkywaveRemote.frame($1).count) }
        try await wait("exact processed application-byte counts") {
            client.transmittedByteCount == sent && accepted.first?.transmittedByteCount == received
        }

        let wrong = RemoteConnection(NWConnection(to: endpoint, using: try RemotePairing.parameters(key: RemotePairing.newKey())))
        var wrongReady = false
        var wrongClosed = false
        wrong.onReady = { wrongReady = true }
        wrong.onClose = { _ in wrongClosed = true }
        wrong.start()
        defer { wrong.close(nil) }
        try await wait("wrong key rejection") { wrongClosed }
        precondition(!wrongReady && hellos == 1)
        precondition(wrong.transmittedByteCount == 0 && !wrong.send(.ping))
        print("PASS: encrypted connection accepts the correct key and rejects a wrong key")

        // A real TCP stream may fragment a header or body arbitrarily.
        let raw = NWConnection(to: endpoint, using: try RemotePairing.parameters(key: key))
        var rawReady = false
        raw.stateUpdateHandler = { state in
            Task { @MainActor in if case .ready = state { rawReady = true } }
        }
        raw.start(queue: .main)
        defer { raw.cancel() }
        try await wait("raw connection") { rawReady }
        let frame = try SkywaveRemote.frame(.hello(version: 1, name: "Fragmented"))
        for byte in frame {
            raw.send(content: Data([byte]), completion: .contentProcessed { _ in })
            try await Task.sleep(for: .milliseconds(1))
        }
        try await wait("fragmented frame") { hellos == 2 }
        raw.send(content: Data([255, 255, 255, 255]), completion: .contentProcessed { _ in })
        try await wait("invalid frame closes transport") { invalidFrameClosed }
        precondition(accepted.filter(\.ready).count == 1)
        accepted.first?.close(nil)
        try await wait("server disconnect") { clientClosed }
        precondition(client.closed && !client.ready && !client.send(.ping))
    }
}
