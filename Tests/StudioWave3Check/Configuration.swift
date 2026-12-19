import SwiftUI
@testable import SkywaveSDR

@MainActor func checkConfiguration(_ session: RadioSession, root: URL, prefs: UserDefaults) async throws {
    let port = SerialPacketPort(id: "simulated-usb", name: "TH-D74 · Simulated", path: "", isKenwood: true)
    let store = try RadioConfigurationStore(url: root.appendingPathComponent("configurations.sqlite"))
    let settings = KenwoodSettings(model: "TH-D74", firmware: "Simulated", mode: .off, band: .a, speed: .baud1200,
        bands: [
            .a: KenwoodBandSettings(frequency: 146_520_000, memoryMode: 0, modulation: 0, squelch: 2,
                                    power: .low, vfoFrequency: 146_520_000, vfoModulation: 0),
            .b: KenwoodBandSettings(frequency: 162_550_000, memoryMode: 0, modulation: 0, squelch: 3,
                                    power: .low, vfoFrequency: 162_550_000, vfoModulation: 0)
        ], beaconControl: 0, kissOnUSB: true, controlBand: 0, dualBand: 1, audioOutput: 0)
    let snapshot = RadioConfiguration(name: "Weather monitoring", radioID: port.id, settings: settings)
    try store.save(snapshot)
    let model = RadioConfigurationModel(port: port, store: store, discover: { [] },
                                        connect: { _ in throw RadioError.message("Unexpected USB access") })
    model.selectedID = snapshot.id
    try await render(RadioConfigurationsView(model: model), "radio-configurations",
                     width: 830, height: 650, compare: true)
    guard model.selected?.id == snapshot.id, model.name == snapshot.name, !model.busy, model.preview == nil else {
        throw RadioError.message("Switching layouts changed the saved configuration or initiated a restore")
    }
    try await render(KenwoodBandStatusView(portID: port.id, expanded: true).padding(),
                     "kenwood-band-status", width: 530, height: 160)

    let recovery = KenwoodUseMonitor(preferences: prefs)
    recovery.requireDataModeAcknowledgement()
    try await render(KenwoodControlRecoverySheet(ownership: recovery, bluetooth: false,
                                                  showing: .constant(true), restored: .constant(false)),
                     "radio-recovery", width: 590, height: 430, compare: true)
    guard recovery.dataModeNeedsAcknowledgement else {
        throw RadioError.message("Switching layouts acknowledged a radio recovery prompt")
    }
}
