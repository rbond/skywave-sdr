import CoreBluetooth
import Foundation

extension DiagnosticPermission {
    static var bluetooth: Self {
        switch CBManager.authorization {
        case .allowedAlways: .allowed
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notRequested
        @unknown default: .unknown
        }
    }
}

extension BBLinkAPRSSession {
    /// Reading these properties performs no BLE queries or Packet Setup calls.
    func diagnosticSnapshot() -> RadioDiagnosticSnapshot {
        var s = RadioDiagnosticSnapshot(connection: diagnosticConnection)
        s.detected = adapterConnected || !devices.isEmpty ? true : nil
        s.running = running || stopping; s.connected = adapterConnected
        if usesAdapterStatus { s.radioConfirmed = radioConnected && !checkingRadio }
        s.reconnecting = reconnecting
        s.activity = configuringRadio ? .settings : running ? .packets : .idle
        s.bluetoothPermission = .bluetooth
        s.packetCount = running ? sessionPacketCount : 0; s.undecodedFrames = running ? undecodedFrames : 0
        s.lastDataAt = lastBytesAt
        // lastPacketAt also includes restored history; only current-session
        // counters and timestamps may establish live reception.
        s.lastPacketAt = running && sessionPacketCount > 0 ? lastPacketAt : nil
        s.settingsAt = packetSettings?.readAt
        s.settingsBusy = configuringRadio
        s.settingsFailed = diagnosticSettingsFailed
        s.failedCommand = diagnosticFailedCommand
        s.needsRecovery = packetSetup.needsManualRecovery
        return s
    }
}
