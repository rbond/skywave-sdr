import CoreBluetooth
import Foundation

extension FerriteRadioHub {
    var diagnosticTargets: [RadioDiagnosticTarget] {
        let active = sessions.values.compactMap { $0.active ? $0.endpoint : nil }
        // Keep verified port numbers stable as detected cables come and go.
        let choices = connectionChoices(radios.flatMap(\.endpoints) + candidates + active)
        var targets: [RadioDiagnosticTarget] = []
        // Keep general troubleshooting available even if every known cable is unplugged.
        if choices.allSatisfy(\.savedOnly) {
            #if os(macOS)
            targets.append(diagnosticTarget(.init(id: "ferrite-usb", kind: .usbSerial, label: "USB"), title: "USB · Not detected"))
            #endif
            targets.append(diagnosticTarget(.init(id: "ferrite-ble", kind: .bluetoothLE, label: "Bluetooth"), title: "Bluetooth LE"))
        }
        for choice in choices {
            targets.append(diagnosticTarget(choice.endpoint, title: choice.title, savedOnly: choice.savedOnly))
        }
        return targets
    }
    private func diagnosticTarget(_ endpoint: RadioEndpoint, title: String, savedOnly: Bool = false) -> RadioDiagnosticTarget {
        .init(id: "ferrite:\(endpoint.id)", title: "Radtel / Ferrite · \(title)", savedOnly: savedOnly, capture: { [weak self] in
            self?.diagnosticSnapshot(endpoint) ?? .init(connection: endpoint.kind == .usbSerial ? .ferriteUSB : .ferriteBluetooth)
        })
    }
    func diagnosticSnapshot(_ endpoint: RadioEndpoint) -> RadioDiagnosticSnapshot {
        if let packets = packetActivities[endpoint.id] {
            var snapshot = RadioDiagnosticSnapshot(connection: endpoint.kind == .bluetoothLE ? .ferriteBluetooth : .ferriteUSB)
            snapshot.detected = packets.connected || candidates.contains { $0.id == endpoint.id }
            snapshot.running = true; snapshot.connected = packets.connected
            snapshot.activity = .packets; snapshot.packetCount = packets.packetCount
            snapshot.lastDataAt = packets.lastDataAt; snapshot.lastPacketAt = packets.lastPacketAt
            snapshot.reviewedBeaconEnabled = packets.beaconTransmitEnabled
            snapshot.beaconHandoffs = packets.beaconHandoffs
            snapshot.beaconRecoveryRequired = packets.beaconRecoveryRequired
            snapshot.messageTransmitEnabled = packets.messageTransmitEnabled
            snapshot.automaticAcknowledgements = packets.automaticAcknowledgements
            snapshot.messageHandoffs = packets.messageHandoffs
            snapshot.acknowledgementHandoffs = packets.acknowledgementHandoffs
            snapshot.stream = packets.stopping ? .stopping : packets.connected ? .receiving : .starting
            if endpoint.kind == .bluetoothLE { snapshot.bluetoothPermission = ferriteBluetoothPermission }
            return snapshot
        }
        let session = sessions[endpoint.id]
        var snapshot = RadioDiagnosticSnapshot(connection: endpoint.kind == .usbSerial ? .ferriteUSB : .ferriteBluetooth)
        snapshot.detected = candidates.contains { $0.id == endpoint.id }
        snapshot.running = session?.active == true
        snapshot.connected = session?.connected == true
        snapshot.activity = session?.active == true ? .other : .idle
        snapshot.ferrite = .init(firmware: session?.identity?.firmware ?? session?.hello?.firmware,
            identityVerified: session?.identity?.hardwareIdentity != nil,
            needsPIN: session?.phase == .pin, failure: session?.failure.map { error in
                switch error {
                case .timeout: .timeout
                case .incompatible: .incompatible
                case .identity: .identity
                case .malformed, .framing: .record
                case .authentication: .pin
                case .locked: .locked
                case .busy: .busy
                case .inventory: .inventory
                case .refused: .refused
                case .transport, .disconnected: .connection
                }
            },
            stateAt: session?.state?.readAt, rejectedFrames: session?.rejectedFrames ?? 0,
            cableAudioAdvertised: session?.hello?.supportsCableAudio == true)
        if endpoint.kind == .bluetoothLE {
            snapshot.bluetoothPermission = ferriteBluetoothPermission
        }
        if let gps = gpsActivities[endpoint.id], session?.phase == .live {
            snapshot.activity = .gps
            snapshot.gpsRecords = gps.readCount
            snapshot.fixAt = gps.fixAt
            snapshot.lastDataAt = gps.lastReadAt
            snapshot.stream = gps.readCount > 0 ? .receiving : .starting
        }
        if let audio = audioActivities[endpoint.id], session?.active == true {
            snapshot.activity = .audio
            snapshot.audioFrames = audio.sampleFrames; snapshot.audioMissingSequences = audio.missingSequences
            snapshot.audioRecording = audio.recording
            snapshot.lastAudioAt = audio.lastAudioAt
            snapshot.stream = audio.stopping ? .stopping : audio.lastAudioAt.map { (0...2).contains(Date.now.timeIntervalSince($0)) } == true ? .receiving : .starting
        }
        return snapshot
    }
    private var ferriteBluetoothPermission: DiagnosticPermission {
        switch CBManager.authorization {
        case .allowedAlways: .allowed
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notRequested
        @unknown default: .unknown
        }
    }
}
