import SwiftUI

/// One recovery action beside the blocked controls. It never probes the serial
/// port: while DV data owns USB, even a CAT query can become outgoing RF data.
@MainActor struct KenwoodControlRecoveryView: View {
    @ObservedObject private var ownership: KenwoodUseMonitor
    let showsMessage: Bool
    let bluetooth: Bool
    @State private var showing = false
    @State private var restored = false

    init(ownership: KenwoodUseMonitor? = nil, showsMessage: Bool = true, bluetooth: Bool = false) {
        self.ownership = ownership ?? .shared
        self.showsMessage = showsMessage
        self.bluetooth = bluetooth
    }

    var body: some View {
        if ownership.dataModeNeedsAcknowledgement {
            HStack(spacing: 12) {
                if showsMessage {
                    Label("Kenwood controls paused after D-STAR data", systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                Button("Review Radio Control Recovery…") { restored = false; showing = true }
                    .fixedSize()
            }
            .sheet(isPresented: $showing) {
                KenwoodControlRecoverySheet(ownership: ownership, bluetooth: bluetooth,
                                            showing: $showing, restored: $restored)
            }
        }
    }
}

@MainActor struct KenwoodControlRecoverySheet: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var ownership: KenwoodUseMonitor
    let bluetooth: Bool
    @Binding var showing: Bool
    @Binding var restored: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 12 : 14) {
            let title = bluetooth ? "Restore Kenwood Bluetooth Control" : "Restore Kenwood USB Control"
            if studio {
                StudioToolHeading(title: title, symbol: "exclamationmark.shield")
            } else {
                Text(title).font(.title2.bold())
            }
            Text("Skywave saved a recovery reminder after a D-STAR text/data connection attempt. This is not a live reading of the radio's current mode. Confirm its configuration before allowing control again.")
            if bluetooth {
                Text("You are using Bluetooth. No USB cable or USB connection is required. This confirmation only clears Skywave's saved reminder; it sends no radio commands.")
            } else {
                Text("Normal DV data may still use USB even with DATA off. Disconnecting or restarting the radio does not clear this app reminder.")
            }
            VStack(alignment: .leading, spacing: studio ? 10 : 14) {
                Text("1. Disconnect D-STAR Text/Data and any other Kenwood data sessions.")
                if bluetooth {
                    Text("2. On the handheld, leave fast DATA off and select FM on both bands. For APRS, select KISS 12/96 and set Menu 983 (KISS) to Bluetooth.")
                    Text("3. Confirm below, then use Connect in the Kenwood Bluetooth panel. The selected connection remains Bluetooth.")
                } else {
                    Text("2. On the handheld, leave fast DATA off. Either select FM on both bands, or keep DV/DR and move Menu 984 (DV/DR) away from USB to Bluetooth, with no active Bluetooth data session.")
                    Text("3. Confirm below, then retry Read Radio or your APRS setup. This confirmation sends no radio commands and does not change radio settings.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioToolPanel(studio)
            if !ownership.canAcknowledgeControlMode {
                Text("Close the D-STAR data connection before confirming.").foregroundStyle(.orange)
            }
            Toggle(bluetooth ? "I restored the handheld for Bluetooth KISS control" : "I restored USB PC control on the handheld", isOn: $restored)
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
        .studioDetailCanvas(studio)
    }
}
