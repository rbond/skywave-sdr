import AVFoundation
import Combine
import SwiftUI

/// Window routing only; this object never owns a radio or changes a session.
@MainActor final class MacDiagnosticsContext: ObservableObject {
    static let shared = MacDiagnosticsContext()
    @Published var preferredTargetID: String?
    @Published private(set) var requestRevision = 0
    var gpsSnapshot: (() -> RadioDiagnosticSnapshot?)?
    func selectTarget(_ id: String?) {
        preferredTargetID = id
        requestRevision &+= 1
    }
}

@MainActor struct MacRadioDiagnosticsView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    let session: RadioSession
    @StateObject private var hardware: KenwoodSetupHardware
    @ObservedObject private var context = MacDiagnosticsContext.shared
    @ObservedObject private var ferrite = FerriteRadioHub.shared

    init(session: RadioSession, hardware: KenwoodSetupHardware? = nil) {
        self.session = session
        _hardware = StateObject(wrappedValue: hardware ?? KenwoodSetupHardware())
    }

    private var targets: [RadioDiagnosticTarget] {
        var items: [RadioDiagnosticTarget] = []
        let ports = hardware.ports
        if ports.isEmpty {
            items.append(.init(id: "kenwood-usb", title: "Kenwood · USB", capture: { usbSnapshot(portID: nil) }))
        } else {
            for (index, port) in ports.prefix(16).enumerated() {
                items.append(.init(id: "kenwood-usb:\(port.id)", title: "Kenwood · USB \(index + 1) · \(port.name)",
                    capture: { usbSnapshot(portID: port.id) }))
            }
        }
        items.append(.init(id: "kenwood-bluetooth", title: "Kenwood · Bluetooth · Current APRS session", capture: {
            var s = session.kenwoodBluetoothAPRS.link.diagnosticSnapshot()
            s.detected = session.kenwoodBluetoothAPRS.active ? true : DiagnosticPermission.bluetooth == .allowed ? !hardware.bluetooth.isEmpty : nil
            s.otherOwner = !session.kenwoodBluetoothAPRS.active && session.kenwoodBluetoothAPRS.startBlocker != nil && !KenwoodUseMonitor.shared.uses.isEmpty
            return s
        }))
        let devices = session.receiverDevices
        for (index, device) in devices.prefix(32).enumerated() {
            items.append(.init(id: "sdr:\(device.id)", title: "SDR \(index + 1) · \(device.name)", capture: {
                sdrSnapshot(device: device, family: device.family)
            }))
        }
        for family in [ReceiverFamily.rtlSDR, .sdrplay] where !devices.contains(where: { $0.family == family }) {
            items.append(.init(id: family == .rtlSDR ? "rtl-sdr" : "sdrplay",
                title: family == .rtlSDR ? "RTL-SDR · Not in current inventory" : "SDRplay · Not in current inventory",
                capture: { sdrSnapshot(device: nil, family: family) }))
        }
        if let gps = context.gpsSnapshot?() {
            items.append(.init(id: "gnss-current", title: "GNSS Lab · Current radio input", capture: {
                // The source can close between constructing this view and Run Checks.
                context.gpsSnapshot?() ?? RadioDiagnosticSnapshot(connection: gps.connection)
            }))
        }
        items += ferrite.diagnosticTargets
        return items
    }
    private var preferredID: String? {
        let ids = targets.map(\.id)
        if let wanted = context.preferredTargetID {
            if ids.contains(wanted) { return wanted }
            if wanted == "kenwood-usb" { return ids.first { $0.hasPrefix("kenwood-usb") } }
        }
        if session.kenwoodBluetoothAPRS.active { return "kenwood-bluetooth" }
        if session.kenwoodRemoteAPRS.serial.isRunning { return ids.first { $0.hasPrefix("kenwood-usb") } }
        if let device = session.receiverDevices.first(where: { session.snapshot(forReceiver: $0.id)?.running == true }) {
            return "sdr:\(device.id)"
        }
        return ids.first
    }
    var body: some View {
        RadioDiagnosticsView(targets: targets, initialID: preferredID, refresh: {
            // Do not invoke Bluetooth discovery before privacy access is granted;
            // the system may otherwise prompt even without an explicit request.
            hardware.refresh(includeBluetooth: DiagnosticPermission.bluetooth == .allowed)
            FerriteMacDiscovery.refresh()
        })
            .id(context.requestRevision)
            .studioMapWindow(layout == .studio)
    }

    private func usbSnapshot(portID: String?) -> RadioDiagnosticSnapshot {
        var s = RadioDiagnosticSnapshot(connection: .kenwoodUSB)
        s.detected = portID != nil || !hardware.ports.isEmpty
        let uses = KenwoodUseMonitor.shared.uses
        let use = uses.first { $0.portID == portID }
        let serial = session.kenwoodRemoteAPRS.serial
        let serialMatches = use.map { [.kiss, .aprs].contains($0.owner) } == true && serial.activity?.kenwoodPortID == portID
        s.running = use != nil
        s.connected = use.map { $0.phase == .connected || $0.phase == .receiving } ?? false
        s.otherOwner = use == nil && portID.map { KenwoodUseMonitor.shared.use(for: $0) != nil } == true
        if let use {
            switch use.owner {
            case .kiss, .aprs: s.activity = .packets
            case .gnss, .beaconGPS: s.activity = .gps
            case .setup: s.activity = .settings
            case .bluetoothAPRS, .bluetoothGNSS, .dstarData: s.activity = .other
            default: s.activity = .audio
            }
            if use.phase == .stopping { s.stream = .stopping }
            else if use.phase == .starting { s.stream = .starting }
            // A reservation is not evidence of incoming audio samples.
        }
        if serialMatches {
            s.packetCount = serial.packetCount
            s.lastDataAt = serial.lastBytesAt
            s.lastPacketAt = serial.packetCount > 0 ? serial.lastPacketAt : nil
            s.settingsAt = serial.packetConnection?.verifiedAt
        }
        s.settingsBusy = use?.owner == .setup
        s.controlModeBlocked = KenwoodUseMonitor.shared.dataModeNeedsAcknowledgement
        if !serialMatches, let portID { s.settingsAt = KenwoodBandMonitor.shared.readings[portID]?.readAt }
        s.audioDeviceDetected = !hardware.audio.isEmpty
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: s.audioPermission = .allowed
        case .denied: s.audioPermission = .denied
        case .restricted: s.audioPermission = .restricted
        case .notDetermined: s.audioPermission = .notRequested
        @unknown default: s.audioPermission = .unknown
        }
        return s
    }

    private func sdrSnapshot(device: RadioDevice?, family: ReceiverFamily) -> RadioDiagnosticSnapshot {
        var s = RadioDiagnosticSnapshot(connection: family == .rtlSDR ? .rtlSDR : .sdrplay)
        s.detected = device != nil
        if family == .rtlSDR {
            s.runtimePresent = Bundle.main.privateFrameworksURL.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("librtlsdr.0.dylib").path) } ?? false
        } else {
            s.runtimePresent = FileManager.default.fileExists(atPath: "/usr/local/lib/libsdrplay_api.dylib")
        }
        guard let device else { return s }
        if let stream = session.snapshot(forReceiver: device.id) {
            s.running = stream.running; s.connected = stream.running
            s.stream = stream.streamFailure != nil ? .failed : stream.receiving ? .receiving : stream.running ? .starting : .notObserved
            s.activity = stream.running ? .audio : .idle
        }
        if let external = session.externalReceiverReservations.first(where: { $0.device.id == device.id }), let activity = external.activity {
            s.running = true
            s.connected = activity.state.isReceiving
            switch activity.state {
            case .starting: s.stream = .starting
            case .receiving, .listening: s.stream = .receiving
            case .stopping: s.stream = .stopping
            case .failed: s.stream = .failed
            }
            s.activity = .other
        }
        if !s.running, let radioID = session.registry.radio(for: device.connectionEndpoint.id)?.id {
            s.otherOwner = session.registry.leases.contains { $0.radioID == radioID }
        }
        return s
    }
}

extension GPSSignalReceiver {
    /// GNSS imports/examples are intentionally excluded from live diagnostics.
    func diagnosticSnapshot(fallback: DiagnosticConnection? = nil) -> RadioDiagnosticSnapshot? {
        if source?.isRadtel == true, let endpoint = radtelGPS.endpoint {
            return radtelGPS.hub.diagnosticSnapshot(endpoint)
        }
        let connection: DiagnosticConnection
        switch busy ? source : nil {
        case .kenwood: connection = .kenwoodUSB
        case .kenwoodBluetooth: connection = .kenwoodBluetooth
        case .live: connection = .rtlSDR
        case .sdrplay: connection = .sdrplay
        default:
            guard let fallback else { return nil }
            connection = fallback
        }
        var s = RadioDiagnosticSnapshot(connection: connection)
        s.running = busy; s.activity = busy ? .gps : .idle
        s.stream = problem ? .failed : busy ? .starting : .notObserved
        s.gpsSentences = busy ? diagnosticNMEACount : 0
        if connection == .kenwoodUSB {
            s.connected = busy && KenwoodUseMonitor.shared.uses.contains { $0.owner == .gnss && [.connected, .receiving].contains($0.phase) }
        }
        if connection.isBluetooth {
            s.bluetoothPermission = .bluetooth
            s.connected = bluetoothGPS.connected
            s.detected = bluetoothGPS.connected || !bluetoothGPS.devices.isEmpty ? true : nil
            s.gpsSentences = bluetoothGPS.active ? bluetoothGPS.sentenceCount : 0
        }
        s.fixAt = busy && fix != nil ? diagnosticFixAt : nil
        if s.fixAt != nil { s.stream = .receiving }
        return s
    }
}
