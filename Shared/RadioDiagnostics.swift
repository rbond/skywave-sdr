import Foundation

enum DiagnosticConnection: String, CaseIterable, Codable, Sendable {
    case kenwoodUSB, kenwoodBluetooth, bbLink, rtlSDR, sdrplay, ferriteUSB, ferriteBluetooth
    var title: String {
        switch self {
        case .kenwoodUSB: "Kenwood · USB"
        case .kenwoodBluetooth: "Kenwood · Mac Bluetooth"
        case .bbLink: "Kenwood · iPhone B.B. Link"
        case .rtlSDR: "RTL-SDR · USB"
        case .sdrplay: "SDRplay · USB"
        case .ferriteUSB: "Radtel / Ferrite · USB programming cable"
        case .ferriteBluetooth: "Radtel / Ferrite · Bluetooth LE"
        }
    }
    var isSDR: Bool { self == .rtlSDR || self == .sdrplay }
    var isBluetooth: Bool { self == .kenwoodBluetooth || self == .bbLink || self == .ferriteBluetooth }
}

struct FerriteDiagnosticEvidence: Sendable {
    enum Issue: String, Sendable {
        case connection, timeout, incompatible, identity, record, pin, locked, busy, inventory, refused
        var detail: String {
            switch self {
            case .connection: "The transport closed or could not open. Check cable contact, Bluetooth access and other radio clients."
            case .timeout: "No matching Ferrite reply arrived. Check this endpoint's routing and close other clients. For Bluetooth, turn KISS off Bluetooth or assign it to Cable. For USB, keep KISS off Cable and explicitly select Cable Port → Link (0 9 2 3), rather than Auto. Link cannot share an endpoint routed to KISS."
            case .incompatible: "The firmware protocol or state schema is unsupported."
            case .identity: "No valid nonzero hardware identity was reported. No radios were merged."
            case .record: "An invalid or damaged record was rejected."
            case .pin: "The Bluetooth PIN was refused. No automatic retry was made."
            case .locked: "The radio is temporarily refusing PIN attempts. Wait before another explicit attempt."
            case .busy: "The radio reported that it is busy."
            case .inventory: "The local radio inventory is unavailable or full. Existing records were preserved."
            case .refused: "The radio refused the requested read in its current mode."
            }
        }
    }
    var firmware: String?
    var identityVerified = false
    var needsPIN = false
    var failure: Issue?
    var stateAt: Date?
    var rejectedFrames = 0
    var cableAudioAdvertised = false
}

enum DiagnosticSymptom: String, CaseIterable, Identifiable, Sendable {
    case overview = "General check", connection = "Can't connect", packets = "No packets",
         settings = "Settings won't read or apply", gps = "No GPS", audio = "No audio"
    var id: Self { self }
}

enum DiagnosticPermission: String, Sendable {
    case allowed = "Allowed", denied = "Denied", restricted = "Restricted",
         notRequested = "Not requested", unknown = "Unknown"
}

/// Command names only; command arguments and radio replies are never retained.
enum DiagnosticControlCommand: String, Sendable {
    case TN, ID, FV, AS, FQ, MD, VM, BC, DL, FO, MR
}

/// Only typed observations enter a support report. Never pass device names,
/// serial paths, Bluetooth addresses, packet bodies, coordinates or raw errors.
struct RadioDiagnosticSnapshot: Sendable {
    enum Activity: String, Sendable {
        case idle = "Idle", packets = "APRS", gps = "GNSS", audio = "Audio",
             settings = "Radio settings", other = "Another radio feature"
    }
    enum Stream: String, Sendable {
        case notObserved = "Not observed", starting = "Starting", receiving = "Receiving",
             failed = "Failed", stopping = "Stopping"
    }
    var connection: DiagnosticConnection
    var detected: Bool? = nil
    var running = false
    var connected: Bool? = nil
    var radioConfirmed: Bool? = nil
    var reconnecting = false
    var activity: Activity = .idle
    var otherOwner = false
    var bluetoothPermission: DiagnosticPermission? = nil
    var audioPermission: DiagnosticPermission? = nil
    var audioDeviceDetected: Bool? = nil
    var audioFrames: Int? = nil
    var audioMissingSequences: Int? = nil
    var audioRecording = false
    var lastAudioAt: Date? = nil
    var runtimePresent: Bool? = nil
    var stream: Stream = .notObserved
    var packetCount: Int? = nil
    var reviewedBeaconEnabled: Bool? = nil
    var beaconHandoffs: Int? = nil
    var beaconRecoveryRequired = false
    var messageTransmitEnabled: Bool? = nil
    var automaticAcknowledgements = false
    var messageHandoffs: Int? = nil
    var acknowledgementHandoffs: Int? = nil
    var undecodedFrames: Int? = nil
    var lastDataAt: Date? = nil
    var lastPacketAt: Date? = nil
    var settingsAt: Date? = nil
    var settingsBusy = false
    var settingsFailed = false
    var failedCommand: DiagnosticControlCommand? = nil
    var needsRecovery = false
    var controlModeBlocked = false
    var gpsSentences: Int? = nil
    var gpsRecords: Int? = nil
    var fixAt: Date? = nil
    var ferrite: FerriteDiagnosticEvidence? = nil
}

enum DiagnosticEventCode: String, Sendable {
    case connectRequested = "Connection requested", transportOpened = "Transport opened",
         radioConfirmed = "Radio connection confirmed", connectionLost = "Connection lost",
         stopped = "Session stopped", firstData = "First transport data received",
         firstPacket = "First packet decoded", settingsStarted = "Packet settings started",
         settingsSucceeded = "Packet settings verified", settingsFailed = "Packet settings failed",
         gpsStarted = "GPS listening started", gpsData = "First GPS sentence received",
         checksRun = "Diagnostic checks captured"
}

struct DiagnosticEvent: Sendable {
    let time: Date
    let connection: DiagnosticConnection
    let code: DiagnosticEventCode
    var command: DiagnosticControlCommand? = nil
}

/// Session-only, bounded, payload-free history. No disk logging or radio writes.
@MainActor final class RadioDiagnosticEvents {
    static let shared = RadioDiagnosticEvents()
    private(set) var events: [DiagnosticEvent] = []
    func record(_ code: DiagnosticEventCode, for connection: DiagnosticConnection, at date: Date = .now, command: DiagnosticControlCommand? = nil) {
        events.append(.init(time: date, connection: connection, code: code, command: command))
        if events.count > 120 { events.removeFirst(events.count - 120) }
    }
    func recent(for connection: DiagnosticConnection) -> [DiagnosticEvent] {
        Array(events.filter { $0.connection == connection }.suffix(40))
    }
}

struct RadioDiagnosticCheck: Identifiable, Sendable {
    enum State: String, Sendable {
        case passed = "Passed", attention = "Needs attention", waiting = "Waiting",
             unavailable = "Not supported", unknown = "Not checked"
    }
    let id: String
    let title: String
    let state: State
    let detail: String
    var nextStep: String? = nil
}

struct RadioDiagnosticReport: Sendable {
    let capturedAt: Date
    let snapshot: RadioDiagnosticSnapshot
    let symptom: DiagnosticSymptom
    let checks: [RadioDiagnosticCheck]
    let events: [DiagnosticEvent]

    init(snapshot: RadioDiagnosticSnapshot, symptom: DiagnosticSymptom,
         at date: Date = .now, events: [DiagnosticEvent] = []) {
        capturedAt = date; self.snapshot = snapshot; self.symptom = symptom
        checks = Self.evaluate(snapshot, symptom: symptom, at: date)
        self.events = Array(events.filter { $0.connection == snapshot.connection }.suffix(40))
    }

    private static func evaluate(_ s: RadioDiagnosticSnapshot, symptom: DiagnosticSymptom, at now: Date) -> [RadioDiagnosticCheck] {
        var checks: [RadioDiagnosticCheck] = []
        func add(_ id: String, _ title: String, _ state: RadioDiagnosticCheck.State, _ detail: String, _ next: String? = nil) {
            checks.append(.init(id: id, title: title, state: state, detail: detail, nextStep: next))
        }
        if s.connection == .ferriteUSB || s.connection == .ferriteBluetooth {
            if s.activity == .packets {
                let bluetooth = s.connection == .ferriteBluetooth
                let transport = bluetooth ? "Bluetooth" : "USB"
                if let permission = s.bluetoothPermission {
                    add("bluetooth-permission", "Bluetooth permission", permission == .allowed ? .passed : permission == .notRequested ? .unknown : .attention, permission.rawValue)
                }
                add("ownership", "Current radio use", .passed, "The app-owned \(transport) KISS APRS session holds this endpoint. Link cannot share it. Explicitly enabled beacons, messages and ACKs share one writer and physical-radio control reservation. The other transport's Link session remains independent.")
                add("connection", "\(transport) KISS connection", s.connected == true ? .passed : .waiting,
                    s.stream == .stopping ? "The packet receiver is closing; ownership remains held until transport closure is confirmed." : s.connected == true ? "The owning packet receiver has an open \(transport) transport." : "The packet receiver is opening \(transport).")
                add("identity", "Physical radio identity", .unknown, "KISS does not report hardware identity. The radio/endpoint association was verified earlier through Link and selected by the user; it is not current identity proof.")
                add("state", "Live slot state over \(transport)", .unavailable, bluetooth ? "Bluetooth carries KISS packets instead of Link. Use independent USB Link for live state/tuning, or stop reception and turn KISS off on Bluetooth before returning to Bluetooth Link." : "USB carries KISS packets instead of Link. Use independent Bluetooth Link for live state/tuning, or stop reception, turn KISS off on USB and explicitly select Cable Port → Link.")
                if symptom == .gps {
                    add("gps", "Radio GPS over KISS", .unavailable, "KISS packets do not supply the native radio GPS record. In GNSS Lab use the other transport's already-verified Link, or return this endpoint to Link on the handheld after stopping APRS.")
                }
                let fresh = s.lastPacketAt.map { (0...APRSPacket.recentReceptionInterval).contains(now.timeIntervalSince($0)) } == true
                add("packets", "Valid APRS packets", fresh ? .passed : .waiting,
                    fresh ? "A valid AX.25 APRS packet arrived within \(APRSPacket.recentReceptionMinutes) minutes. Packets this session: \(s.packetCount ?? 0)." : "No recent valid APRS packet is confirmed. An open cable or serial bytes alone do not prove reception; a quiet RF channel can be normal.",
                    fresh ? nil : "Check Ferrite KISS / \(bluetooth ? "Bluetooth" : "Cable"), APRS frequency/modem, antenna and a known nearby beacon. \(bluetooth ? "Close other Bluetooth clients; no automatic reconnect or USB fallback is attempted." : "The USB rate is 115200 baud.")")
                add("transmit", "Reviewed \(transport) beacons", s.beaconRecoveryRequired ? .attention : s.reviewedBeaconEnabled == true ? .passed : .waiting,
                    s.beaconRecoveryRequired ? "A packet write failed or is uncertain. Stop reception, restart the radio, restore the selected KISS port and acknowledge recovery before enabling transmit again. No automatic retry."
                    : s.reviewedBeaconEnabled == true ? "One-shot reviewed beacons are explicitly enabled. Successful transport submissions this session: \(s.beaconHandoffs ?? 0). Submission is not proof of RF transmission or reception."
                    : "Beacon access is off. One-shot beacons require a separate opt-in and review on a writable connection.")
                add("messages", "APRS messages and acknowledgements", s.beaconRecoveryRequired ? .attention : s.messageTransmitEnabled == true ? .passed : .waiting,
                    s.beaconRecoveryRequired ? "Packet transmit recovery is required; no further message retries or ACKs are armed."
                    : s.messageTransmitEnabled == true ? "Message sending is enabled with bounded retries. Automatic ACKs: \(s.automaticAcknowledgements ? "enabled for numbered personal messages" : "off"). Transport submissions: \(s.messageHandoffs ?? 0) messages, \(s.acknowledgementHandoffs ?? 0) ACKs. Only a matching peer acknowledgement confirms delivery."
                    : "Message sending and automatic ACKs are off. Reception alone never acknowledges or retransmits messages.")
                return checks
            }
            let f = s.ferrite ?? .init()
            if let permission = s.bluetoothPermission {
                add("bluetooth-permission", "Bluetooth permission", permission == .allowed ? .passed : permission == .notRequested ? .unknown : .attention, permission.rawValue)
            }
            add("discovery", s.connection == .ferriteUSB ? "Programming cable candidate" : "BLE serial candidate",
                s.detected == true ? .passed : s.detected == false ? .waiting : .unknown,
                s.detected == true ? "Present in the current discovery list. This alone does not identify a Radtel." : "Not present in current discovery. A saved endpoint is not proof of availability.")
            add("connection", "Connection", s.connected == true ? .passed : s.running ? .waiting : .unknown,
                s.connected == true ? "The owning session has an open transport." : "No open connection is confirmed.",
                s.connected == true ? nil : "Use Connect & Read in the Radtel panel. Diagnostics never opens another connection.")
            add("identity", "Physical radio identity", f.identityVerified ? .passed : .unknown,
                f.identityVerified ? "A valid hardware ID was verified by this session. Identifiers are excluded from the report." : "This session has not verified an identity. Candidates are not merged by their names.")
            let safeVersion = f.firmware.flatMap { $0.range(of: #"^v[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$"#, options: .regularExpression) != nil ? $0 : nil }
            add("protocol", "Ferrite Link", safeVersion != nil ? .passed : .unknown,
                safeVersion.map { "\($0) · Link protocol 1 accepted. Firmware git commit is not supplied by this handshake." } ?? "No compatible Ferrite handshake has been captured.")
            if f.needsPIN { add("authentication", "Bluetooth authentication", .attention, "The radio requires its PIN. Enter it in the connection panel; diagnostics never collects or exports it.") }
            if let issue = f.failure { add("failure", "Last session issue", .attention, issue.detail) }
            let fresh = s.connected == true && f.stateAt.map { (0..<12).contains(now.timeIntervalSince($0)) } == true
            add("state", "Live slot state", fresh ? .passed : f.stateAt == nil ? .unknown : .waiting,
                fresh ? "A validated A/B/C state record arrived within 12 seconds. This does not prove RF reception or a GPS position." : f.stateAt == nil ? "No validated live state has arrived." : "Only an older state is available; it must be displayed as Last read.")
            add("ownership", "Current radio use", .passed, "This endpoint is observed by its app-owned Link session. Reviewed VFO tuning acquires a separate control reservation. USB KISS reception requires this USB endpoint to be free; a different Bluetooth Link endpoint may continue observing.")
            if f.rejectedFrames > 0 { add("frames", "Rejected protocol frames", .attention, "\(f.rejectedFrames) malformed or damaged frames were discarded. No raw content is retained.") }
            if symptom == .gps || (symptom == .overview && s.activity == .gps) {
                let currentFix = fresh && s.fixAt.map { (0...30).contains(now.timeIntervalSince($0)) } == true
                add("gps", "Native radio GPS", currentFix ? .passed : .waiting,
                    currentFix ? "A current native GPS position is available; its coordinates are excluded."
                        : "No current native GPS fix is confirmed. \(s.gpsRecords.map { "\($0) binary GPS records observed." } ?? "GPS observation has not been started on this Link.")",
                    currentFix ? nil : "On Mac select Radtel USB GPS or Radtel Bluetooth GPS in GNSS Lab, using a verified Link opened in Receiver Setup. Enable GPS on the handheld and give it a clear view of the sky. KISS cannot share that endpoint; the other transport may remain in Link. Fixed or phone-supplied positions are not native radio GPS.")
                add("gps-details", "Satellite details and receiver UTC", .unavailable,
                    "The supported binary records provide position, fix status, age and a reported satellite count. Per-satellite sky/signal data, altitude, accuracy and GPS UTC are not exposed by this reader. No NMEA stream is inferred.")
            }
            if symptom == .audio || (symptom == .overview && s.activity == .audio) {
                let supported = s.connection == .ferriteUSB && f.cableAudioAdvertised
                let receiving = supported && s.connected == true && (s.audioFrames ?? 0) > 0 && s.lastAudioAt.map { (0...2).contains(now.timeIntervalSince($0)) } == true
                add("audio", "Cable receive audio", !supported ? .unavailable : receiving ? .passed : .waiting,
                    !supported ? "Ferrite cable audio requires a USB Link advertising receive audio. Bluetooth Link carries no audio."
                    : receiving ? "The existing USB session received decoded audio samples recently. Audible playback is not verified. Samples: \(s.audioFrames ?? 0)."
                    : "No recent audio samples are confirmed. A connected Link or advertised capability alone is not audio evidence; closed squelch can be normal.",
                    receiving ? nil : "Open the radio's USB Link in Receiver Setup with KISS off Cable, then Start Audio in Receiver Desk. Check the radio's receive activity and squelch without changing any transmitting settings.")
                add("audio-format", "Audio format / I/Q", supported ? .passed : .unavailable,
                    supported ? "The supported stream is 12 kHz mono G.711 mu-law, decoded for listening and WAV recording. It is receive audio, not RF I/Q; no remote relay or digital decoder is enabled here."
                    : "No supported cable receive-audio capability is available on this connection.")
                if let missing = s.audioMissingSequences, missing > 0 {
                    add("audio-continuity", "Audio sequence continuity", .attention, "\(missing) sequence numbers were missing. This is a lower bound on observed interruptions, not a complete measurement of radio-side drops. Recording splits at detected gaps and source changes.")
                }
            }
            if symptom == .settings || symptom == .packets {
                add("feature", symptom.rawValue, .unavailable,
                    "Link exposes identity, live slot state, native GPS reads, reviewed VFO tuning and supported Mac USB receive audio. Mac USB / Bluetooth and iPhone Bluetooth APRS use a separate KISS session in the APRS Map/tab. Broad configuration writes are not enabled here.")
            }
            return checks
        }
        if let permission = s.bluetoothPermission, s.connection.isBluetooth {
            add("bluetooth-permission", "Bluetooth permission", permission == .allowed ? .passed : permission == .notRequested || permission == .unknown ? .unknown : .attention,
                permission.rawValue, permission == .allowed ? nil : "Check Skywave's Bluetooth access in system privacy settings. Diagnostics does not request access.")
        }
        if let detected = s.detected {
            add("discovery", s.connection.isBluetooth ? "Paired radio / adapter" : "USB device", detected ? .passed : .attention,
                detected ? "Present in the available device list or current session." : "Not found in the current device list.",
                detected ? nil : s.connection == .bbLink ? "Power the adapter and use Scan for B.B. Link in APRS. Close other BLE clients."
                    : s.connection.isBluetooth ? "Wake the radio, enable Bluetooth, and refresh paired Kenwoods. Pair in macOS Bluetooth settings first."
                    : "Check the USB data cable and power, then use Check Again in Receiver Setup. SDR inventory uses the app's latest discovery.")
        } else {
            add("discovery", "Device discovery", .unknown, "No discovery result is available.", "Use the connection screen to discover devices, then run these checks again.")
        }
        add("ownership", "Current radio use", s.otherOwner ? .attention : .passed,
            s.otherOwner ? "Another Skywave feature owns this connection." : "Activity: \(s.activity.rawValue). Diagnostics has not acquired the radio.",
            s.otherOwner ? "Return to the owning feature and stop it before starting a different use. Other apps' ownership cannot be inspected." : nil)
        if s.controlModeBlocked {
            add("control-mode", "Kenwood radio control", .attention, "A saved D-STAR Text/Data recovery reminder is blocking Kenwood control. This is not a live reading of the radio mode.",
                "Check the handheld, then choose Review Radio Control Recovery in Receiver Setup, Kenwood APRS Map or D-STAR Text/Data to confirm the configuration for your USB or Bluetooth connection.")
        }
        if let present = s.runtimePresent {
            add("runtime", "Receiver runtime file", present ? .passed : .attention,
                present ? "The required library file is present. Compatibility and service operation are not verified by this check." : "The expected receiver library is missing.",
                present ? nil : s.connection == .sdrplay ? "Install the supported SDRplay Hardware API, then reopen Skywave." : "Reinstall the matching Skywave edition to restore its bundled RTL-SDR runtime.")
        }
        if let connected = s.connected {
            add("connection", "Connection", connected ? .passed : s.running || s.reconnecting ? .waiting : .unknown,
                connected ? "The current session reports an open connection." : s.reconnecting ? "Listening recovery is in progress." : s.running ? "The connection is starting or closing." : "No active connection is available to inspect.",
                connected ? nil : "Connect or start listening in the feature you are diagnosing, then run checks again. Diagnostics does not open a second connection.")
        }
        if let radio = s.radioConfirmed {
            add("radio", "Radio connection", radio ? .passed : .waiting,
                radio ? "The current session confirms the radio connection; this does not verify tuning or RF reception." : "The adapter has not confirmed its radio connection.",
                radio ? nil : "Check the adapter-to-radio pairing and keep the Kenwood awake with Bluetooth enabled.")
        }
        if symptom == .overview || symptom == .packets {
            if symptom == .overview, s.activity != .packets, s.activity != .idle, s.packetCount == nil {
                add("packets", "APRS packets", .unknown, "APRS is not the activity being inspected. Choose No packets to see packet setup guidance.")
            } else if s.connection.isSDR {
                add("packets", "APRS packets", .unknown, "SDR packet decoding depends on the selected decoder and received signal.", "Use Local APRS Map with the intended SDR and verify its tuning and signal. This check does not start a decoder.")
            } else if let count = s.packetCount, count > 0 {
                let recent = s.lastPacketAt.map { (0...APRSPacket.recentReceptionInterval).contains(now.timeIntervalSince($0)) } ?? false
                add("packets", "APRS packets", recent ? .passed : .waiting,
                    "\(count) packets decoded in this session. \(recent ? "A packet arrived within \(APRSPacket.recentReceptionMinutes) minutes." : "No recent packet is confirmed; a quiet channel can be normal.")",
                    recent ? nil : "Check the radio's packet band, frequency, speed and antenna. Wait for a known nearby beacon before concluding reception has failed.")
            } else {
                add("packets", "APRS packets", .waiting, "No packet has been decoded in the current session. Saved station history is not evidence of live reception.",
                    "Confirm KISS 12/96, packet band and frequency. Kenwood Menu 983 must match USB or Bluetooth. Start APRS reception and wait for a known beacon.")
            }
            if let frames = s.undecodedFrames, frames > 0 {
                add("frames", "Undecoded frames", .attention, "\(frames) data frames could not be decoded as supported APRS packets.", "Check packet speed and mode. Non-APRS traffic may also produce undecoded frames.")
            }
        }
        if symptom == .overview || symptom == .settings {
            if s.connection.isSDR {
                add("settings", "Handheld packet settings", .unavailable, "This SDR connection has no Kenwood packet-control interface.")
            } else {
                let recentRead = s.settingsAt.map { now.timeIntervalSince($0) >= 0 && now.timeIntervalSince($0) < 300 } ?? false
                let commandDetail = s.failedCommand.map { " Last command: \($0.rawValue); its arguments and reply are excluded." } ?? ""
                add("settings", "Packet settings / control reply", s.needsRecovery || s.settingsFailed ? .attention : s.settingsBusy ? .waiting : recentRead ? .passed : .unknown,
                    s.needsRecovery ? "A previous packet setup needs recovery.\(commandDetail)" : s.settingsFailed ? "The latest packet settings operation failed.\(commandDetail)" : s.settingsBusy ? "A settings operation is in progress." : s.settingsAt != nil ? "An earlier settings read was verified. It does not verify current tuning; settings are not monitored continuously." : "No settings read is available on this connection.",
                    s.settingsBusy ? "Wait for Packet Setup to finish before running checks again." : s.needsRecovery ? "Open Packet Setup and follow its recovery guidance before transmitting." : recentRead && !s.settingsFailed ? nil : "Use Packet Setup → Read Packet Settings. That operation may briefly pause KISS; diagnostics does not run it automatically. If replies time out while packets arrive, the receive path works but command forwarding remains unverified.")
            }
        }
        if symptom == .overview || symptom == .gps {
            if symptom == .overview, s.activity != .gps, s.fixAt == nil, s.connection != .bbLink {
                add("gps", "GPS input", .unknown, "GNSS is not the activity being inspected. Choose No GPS to see source and radio-output guidance.")
            } else if s.connection == .bbLink {
                add("gps", "Radio GPS stream", .unavailable, "The iPhone B.B. Link APRS workflow does not provide GNSS Lab's radio NMEA stream.", "Use the iPhone location control for beacon coordinates. Radio GPS-source selection is future work.")
            } else {
                let fresh = s.fixAt.map { now.timeIntervalSince($0) >= 0 && now.timeIntervalSince($0) < 30 } ?? false
                add("gps", "GPS input", fresh ? .passed : .waiting,
                    fresh ? "A current GPS fix is available; its coordinates are excluded." : "No current fix is confirmed. \(s.gpsSentences.map { "\($0) NMEA sentences observed." } ?? "GNSS Lab may not be listening on this connection.")",
                    fresh ? nil : s.connection.isSDR ? "Open GNSS Lab and check antenna, source and decoder availability. Give acquisition time outdoors."
                        : "In GNSS Lab select the intended connection. On the Kenwood verify GPS 400 On, PC output 405 On, destination 981 and sentence selection 406. Stop APRS/KISS before switching to the GPS stream.")
            }
        }
        if symptom == .overview || symptom == .audio {
            if s.connection.isBluetooth {
                add("audio", "Audio / I/Q", .unavailable, "This Kenwood Bluetooth packet/GPS connection carries no audio or I/Q.", "Use Kenwood USB audio for listening and digital modes. Use an SDR for RF I/Q.")
            } else {
                if let permission = s.audioPermission {
                    add("audio-permission", "Audio capture permission", permission == .allowed ? .passed : permission == .notRequested ? .unknown : .attention,
                        permission.rawValue, permission == .allowed ? nil : "Check microphone access in system privacy settings when using Kenwood USB audio. Diagnostics does not request access.")
                }
                add("audio", s.connection.isSDR ? "Sample stream" : "USB audio input",
                    s.stream == .failed ? .attention : s.stream == .receiving ? .passed : s.audioDeviceDetected == false ? .attention : .unknown,
                    s.stream == .receiving ? "The owning feature reports incoming samples. Audible content is not verified." : s.audioDeviceDetected == false ? "No Kenwood USB audio input was discovered." : "No receiving sample stream is confirmed by this connection snapshot.",
                    "Inspect the owning listening feature's input, volume, mute, squelch and radio AF output. A connected USB device alone does not prove audible reception.")
            }
        }
        return checks
    }

    func text(bundle: Bundle = .main) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown"
        let stamp = ISO8601DateFormatter()
        var lines = ["Skywave Diagnostics & Support · Report v1", "Captured: \(stamp.string(from: capturedAt))",
                     "App: \(version) (\(build))", "OS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
                     "Connection: \(snapshot.connection.title)", "Concern: \(symptom.rawValue)",
                     "Activity: \(snapshot.activity.rawValue)", "Stream: \(snapshot.stream.rawValue)",
                     "", "Privacy: Callsigns, locations, packet/message contents, device names, addresses, serial numbers, paths and credentials are excluded. Raw logs are not attached.",
                     "Checks inspect existing state only. No connection, radio settings change or RF transmission was initiated.", ""]
        for check in checks {
            lines += ["[\(check.state.rawValue)] \(check.title)", check.detail]
            if let next = check.nextStep { lines.append("Next: \(next)") }
            lines.append("")
        }
        for (title, date) in [("Last transport data (may include adapter status)", snapshot.lastDataAt), ("Last session packet", snapshot.lastPacketAt),
                              ("Last verified settings", snapshot.settingsAt), ("Last GPS fix", snapshot.fixAt)] {
            if let date { lines.append("\(title): \(stamp.string(from: date))") }
        }
        lines += ["", "Recent diagnostic events · this app session only"]
        if events.isEmpty { lines.append("No events recorded for this connection type.") }
        for event in events { lines.append("\(stamp.string(from: event.time)) · \(event.code.rawValue)\(event.command.map { " [\($0.rawValue)]" } ?? "")") }
        lines.append("Events may include more than one radio using this connection type. Device identifiers are omitted.")
        return lines.joined(separator: "\n") + "\n"
    }
}
