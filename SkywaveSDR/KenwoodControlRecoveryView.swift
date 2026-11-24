import SwiftUI

/// One recovery action beside the blocked controls. It never probes the serial
/// port: while DV data owns USB, even a CAT query can become outgoing RF data.
struct KenwoodControlRecoveryView: View {
    @ObservedObject private var ownership = KenwoodUseMonitor.shared
    @State private var showing = false
    @State private var restored = false

    var body: some View {
        if ownership.dataModeNeedsAcknowledgement {
            HStack(spacing: 12) {
                Label("Kenwood USB controls paused after D-STAR data", systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Restore USB Controls…") { restored = false; showing = true }
                    .fixedSize()
            }
            .sheet(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Restore Kenwood USB Controls").font(.title2.bold())
                    Text("Skywave paused PC commands after D-STAR text/data. Disconnecting, turning DATA off or restarting the radio does not clear this app reminder. Normal DV data may still use USB even with DATA off.")
                    Text("1. Disconnect D-STAR Text/Data and any other Kenwood data sessions.")
                    Text("2. On the handheld, leave fast DATA off. Either select FM on both bands, or keep DV/DR and move Menu 984 (DV/DR) away from USB to Bluetooth, with no active Bluetooth data session.")
                    Text("3. Confirm below, then retry Read Radio or your APRS setup. This confirmation sends no radio commands and does not change radio settings.")
                    if !ownership.canAcknowledgeControlMode {
                        Text("Close the D-STAR data connection before confirming.").foregroundStyle(.orange)
                    }
                    Toggle("I restored USB PC control on the handheld", isOn: $restored)
                        .disabled(!ownership.canAcknowledgeControlMode)
                    HStack {
                        Button("Cancel") { showing = false; restored = false }
                        Spacer()
                        Button("Allow Kenwood Controls Again") {
                            showing = false; restored = false
                            ownership.acknowledgeControlMode()
                        }.buttonStyle(.borderedProminent)
                            .disabled(!restored || !ownership.canAcknowledgeControlMode)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(20).frame(width: 590)
            }
        }
    }
}
