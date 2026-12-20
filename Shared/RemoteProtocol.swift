import Foundation

enum SkywaveRemote {
    static let version = 1
    static let serviceType = "_skywave._tcp"
    static let maximumFrameSize = 262_144
    static let spectrumCapability = "spectrum-v1"
    static let aprsCapability = "kenwood-aprs-v1"
    static let aprsSourceChoiceCapability = "aprs-source-choice-v1"
    static let aprsISViewCapability = "aprs-is-view-v1"
    static let aprsISReceiveCapability = "aprs-is-receive-v1"
    static let radtelAPRSControlCapability = "radtel-aprs-control-v1"
    static let radtelAPRSCapability = "radtel-aprs-relay-v1"
    static let kenwoodMessagesCapability = "kenwood-aprs-messages-v1"
    static let aprsControlCapability = "kenwood-aprs-control-v1"
    static let receiverCapability = "receiver-choice-v1"
    static let digitalCapability = "digital-v1"
    static let aircraftCapability = "aircraft-v1"
    static let kenwoodListeningCapability = "kenwood-listening-band-v1"
    static let dstarListeningCapability = "kenwood-dstar-audio-v1"
    static let signalControlsCapability = "signal-controls-v1"
    static let satelliteCapability = "satellite-planner-v1"
    static let satelliteLocationsCapability = "satellite-locations-v1"
    static let songIdentificationCapability = "song-identification-v1"

    static func frame(_ message: RemoteMessage) throws -> Data {
        let payload = try JSONEncoder().encode(message)
        guard !payload.isEmpty, payload.count <= maximumFrameSize else { throw RemoteError.invalidFrame }
        var size = UInt32(payload.count).bigEndian
        var data = withUnsafeBytes(of: &size) { Data($0) }
        data.append(payload)
        return data
    }

    static func frameSize(_ header: Data) throws -> Int {
        guard header.count == 4 else { throw RemoteError.invalidFrame }
        let size = header.reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0, size <= maximumFrameSize else { throw RemoteError.invalidFrame }
        return size
    }
}

enum RemoteError: LocalizedError {
    case invalidFrame, invalidKey, keychain(Int32)
    var errorDescription: String? {
        switch self {
        case .invalidFrame: "The remote sent an invalid message."
        case .invalidKey: "Enter the 32-character pairing key shown on the Mac."
        case .keychain(let code): "Couldn’t access the saved pairing key (\(code))."
        }
    }
}

enum RemoteMessage: Codable, Sendable {
    case hello(version: Int, name: String, capabilities: [String]? = nil)
    case status(RemoteRadioStatus)
    case tune(frequency: UInt32, mode: String)
    case stop
    case listen(Bool)
    case ping
    case audio(RemoteAudioChunk)
    case watchSpectrum(Bool)
    case spectrum(RemoteSpectrumFrame?)
    case watchAPRS(Bool)
    case selectAPRSRelaySource(RemoteAPRSRelaySource)
    case aprs(RemoteAPRSState)
    case prepareBeacon(RemoteBeaconDraft)
    case beaconPreview(RemoteBeaconPreview)
    case sendBeacon(token: UUID)
    case beaconResult(RemoteBeaconResult)
    case prepareKenwoodMessage(RemoteRadtelMessageDraft)
    case kenwoodMessagePreview(RemoteRadtelMessagePreview)
    case sendKenwoodMessage(token: UUID)
    case kenwoodMessageResult(RemoteBeaconResult)
    case cancelKenwoodMessage(context: UUID, id: UUID)
    case prepareRadtelMessage(RemoteRadtelMessageDraft)
    case radtelMessagePreview(RemoteRadtelMessagePreview)
    case sendRadtelMessage(token: UUID)
    case radtelMessageResult(RemoteBeaconResult)
    case cancelRadtelMessage(context: UUID, id: UUID)
    case setRadtelAPRSService(RemoteRadtelServiceRequest)
    case setAPRSService(id: UUID, running: Bool, allowTransmit: Bool)
    /// Starts only the Mac's configured receive-only Internet feed.
    case startAPRSISReceive(id: UUID)
    case aprsServiceResult(RemoteBeaconResult)
    case setSignalControls(RemoteSignalControls)
    case selectReceiver(String)
    case selectKenwoodListeningBand(Int)
    case startKenwoodListening
    case watchDigital(Bool)
    case startDigital(RemoteDigitalRequest)
    case stopDigital(UUID)
    case digital(RemoteDigitalState)
    case digitalSpectrum(RemoteDigitalSpectrum?)
    case digitalResult(RemoteDigitalResult)
    case watchAircraft(Bool)
    case aircraft(RemoteAircraftState)
    case startAircraft(id: UUID, receiverID: String)
    case stopAircraft(UUID)
    case aircraftResult(RemoteDigitalResult)
    case satelliteCatalogRequest(id: UUID, index: Int)
    case satelliteCatalogChunk(SatelliteCatalogChunk)
    case watchSongIdentification(RemoteSongIdentificationRequest?)
    case identifySong(RemoteSongIdentificationRequest)
    case cancelSongIdentification(UUID)
    case requestSongDetails(UUID)
    case songIdentification(RemoteSongIdentificationState)
    case failure(String)
}

struct RemotePin: Codable, Identifiable, Sendable {
    let frequency: UInt32
    let mode: String
    let name: String
    var id: String { "\(frequency):\(mode)" }
}

struct RemoteRadioStatus: Codable, Sendable {
    var receiver: String
    var detail: String
    var running: Bool
    var receiving: Bool
    var canControl: Bool
    var frequency: UInt32
    var mode: String
    var minimumFrequency: UInt32
    var maximumFrequency: UInt32
    var step: Int
    var modes: [String]
    var profile: String
    var pinCount: Int
    var pins: [RemotePin]
    var receivers: [RemoteReceiverChoice]? = nil
    var selectedReceiverID: String? = nil
    var kenwoodBands: [RemoteKenwoodBandStatus]? = nil
    var packetConnection: RemoteAPRSPacketConnection? = nil
    var listeningBand: Int? = nil
    var pinFilter: RemotePinFilter? = nil
    var signalControls: RemoteSignalControls? = nil
    var dstarAudio: RemoteDStarAudioStatus? = nil
}

/// Speaker-sample status, never a claim of D-STAR RF lock or voice activity.
/// Optional in Radio status for compatibility with older clients and servers.
struct RemoteDStarAudioStatus: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case stopped = "Stopped", permission = "Waiting for permission", starting = "Starting"
        case waiting = "Waiting for USB audio", listening = "Listening", stopping = "Stopping", failed = "Stopped · Error"
    }
    let sessionID: UUID?
    let phase: Phase
    var canListen: Bool { sessionID != nil && [.waiting, .listening].contains(phase) }
    var valid: Bool { (sessionID != nil) == ![.stopped, .failed].contains(phase) }
}

struct RemotePinFilter: Codable, Sendable {
    let total: Int
    let compatible: Int
    let context: String
    var hidden: Int { total - compatible }
    var valid: Bool {
        (0...100_000).contains(total) && (0...total).contains(compatible)
            && !context.isEmpty && context.utf8.count <= 320
    }
    var summary: String { "Compatible pins: \(compatible) of \(total). \(hidden) hidden for \(context)." }
}

struct RemoteReceiverChoice: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let kind: String
    let available: Bool
    let detail: String
    // Optional metadata; legacy choice IDs/commands remain the routing contract.
    var physicalRadioID: UUID? = nil
    var connectionID: String? = nil
    var capabilities: [String]? = nil
}

/// Mono, signed little-endian PCM16. The Mac performs all radio demodulation.
struct RemoteAudioChunk: Codable, Sendable {
    let sampleRate: Int
    let pcm: Data

    static func encode(stereo: [Float], sampleRate: Int) -> Self? {
        guard [44_100, 48_000].contains(sampleRate), !stereo.isEmpty,
              stereo.count.isMultiple(of: 2), stereo.count <= 96_000 else { return nil }
        var data = Data(capacity: stereo.count)
        for i in stride(from: 0, to: stereo.count, by: 2) {
            let value = (stereo[i] + stereo[i + 1]) * 0.5
            let finite = value.isFinite ? max(-1, min(1, value)) : 0
            var sample = Int16((finite * 32_767).rounded()).littleEndian
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
        return Self(sampleRate: sampleRate, pcm: data)
    }

    func stereoSamples() throws -> [Float] {
        guard [44_100, 48_000].contains(sampleRate), !pcm.isEmpty,
              pcm.count.isMultiple(of: 2), pcm.count <= 96_000 else { throw RemoteError.invalidFrame }
        let bytes = [UInt8](pcm)
        var samples = [Float]()
        samples.reserveCapacity(bytes.count)
        for i in stride(from: 0, to: bytes.count, by: 2) {
            let sample = Float(Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)) / 32_768
            samples.append(sample)
            samples.append(sample)
        }
        return samples
    }
}
