import SwiftUI

/// Feature navigation only. Connections, supported controls, reception and
/// transmit permissions remain explicit actions in the existing feature views.
struct RadtelSetupFeaturesView: View {
    let open: (String) -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                Label("2. Choose a Radtel feature", systemImage: "radio").font(.headline)
                Text("Open a feature, choose your verified Radtel and connection, then start the activity there.")
                    .font(.callout).foregroundStyle(.secondary)

                feature("Receiver Desk", detail: "Choose Radtel in the Desk to inspect live radio state and use supported VFO tuning and squelch controls over USB or Bluetooth Link.", window: "receiver")
                feature("USB Cable Audio & Recording", detail: "In Receiver Desk, choose Radtel and use Start Audio to listen, record WAV files, and view the audio spectrum and waterfall. Requires a verified USB Link with firmware advertising cable audio; keep KISS off Cable.", window: "receiver")
                feature("Radtel APRS Map, Messages & Beacons", detail: "Choose USB or Bluetooth KISS for packet reception, maps, history and conversations. Sending messages or beacons requires transmit permission and review in the APRS window.", window: "radtel-aprs")
                feature("GNSS Lab", detail: "Choose Radtel USB GPS or Radtel Bluetooth GPS to read native position and the radio-reported satellite count through an already-open, verified Link. Enable GPS on the handheld and wait for a fresh fix.", window: "gps-lab")

                Text("These features use Ferrite firmware. Available controls depend on firmware support and current radio state. Link and KISS share each connection exclusively; a separate Link can supply state or GPS while the other transport carries KISS APRS.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Cable audio, WAV recording, audio plots and GNSS Lab run on the Mac. Cable audio uses USB; iPhone Radtel features cover state and supported controls, APRS maps, messages and reviewed beacons.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(5)
        }
    }

    private func feature(_ title: String, detail: String, window: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button("Open") { open(window) }
                .accessibilityLabel("Open \(title)")
        }
    }
}
