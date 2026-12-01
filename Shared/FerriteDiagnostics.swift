import CoreBluetooth
import Foundation

extension FerriteRadioHub {
    var diagnosticTargets: [RadioDiagnosticTarget] {
        var endpoints = candidates
        for endpoint in radios.flatMap(\.endpoints) where !endpoints.contains(where: { $0.id == endpoint.id }) { endpoints.append(endpoint) }
        if endpoints.isEmpty {
            endpoints = [.init(id: "ferrite-usb", kind: .usbSerial, label: "USB"), .init(id: "ferrite-ble", kind: .bluetoothLE, label: "Bluetooth")]
            #if os(iOS)
            endpoints.removeAll { $0.kind == .usbSerial }
            #endif
        }
        return endpoints.enumerated().map { index, endpoint in
            .init(id: "ferrite:\(endpoint.id)", title: "Radtel / Ferrite · \(endpoint.kind == .usbSerial ? "USB" : "Bluetooth LE") · \(index + 1)", capture: { [weak self] in
                self?.diagnosticSnapshot(endpoint) ?? .init(connection: endpoint.kind == .usbSerial ? .ferriteUSB : .ferriteBluetooth)
            })
        }
    }
    func diagnosticSnapshot(_ endpoint: RadioEndpoint) -> RadioDiagnosticSnapshot {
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
            switch CBManager.authorization {
            case .allowedAlways: snapshot.bluetoothPermission = .allowed
            case .denied: snapshot.bluetoothPermission = .denied
            case .restricted: snapshot.bluetoothPermission = .restricted
            case .notDetermined: snapshot.bluetoothPermission = .notRequested
            @unknown default: snapshot.bluetoothPermission = .unknown
            }
        }
        return snapshot
    }
}
