import CoreLocation
import SwiftUI

struct FTDecodeDetailsView: View {
    let decode: FTDecode
    let receiverGrid: String
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Decode Details").font(.headline)
                Spacer()
                Button("Close", systemImage: "xmark", action: onClose)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                    .help("Return to Recent Decodes")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    Text(decode.message).font(.callout.monospaced())
                    if let frequency = decode.signalFrequency {
                        LabeledContent("USB signal", value: String(format: "%.6f MHz", Double(frequency) / 1_000_000))
                            .help("Dial frequency plus audio offset, before any external converter offset.")
                    }
                    if let timing = decode.timingOffset {
                        let seconds = timing.formatted(.number.sign(strategy: .always(includingZero: false))
                            .precision(.fractionLength(1...2)))
                        LabeledContent("Timing offset (DT)", value: "\(seconds) s")
                            .help("Decoder estimate of the arrival time relative to the expected slot.")
                    }
                    LabeledContent("Received SNR", value: "\(decode.snr) dB")
                    LabeledContent("Message type", value: decode.details.kind.rawValue)
                    if let station = decode.details.station {
                        LabeledContent("Callsign", value: station)
                    }
                    if let recipient = decode.details.recipient {
                        LabeledContent("Addressed to", value: recipient)
                    }
                    if let report = decode.details.reportedSNR {
                        LabeledContent("SNR sent in message", value: "\(report.formatted(.number.sign(strategy: .always(includingZero: false)))) dB")
                    }
                    if let power = decode.details.transmitPower {
                        LabeledContent("Reported transmit power", value: "\(power) dBm")
                    }
                    if let grid = decode.details.locator {
                        LabeledContent("Reported grid", value: grid)
                        stationPath(to: grid)
                    }
                }
                .font(.callout)
                .monospacedDigit()
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 6)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func stationPath(to locator: String) -> some View {
        if let origin = WSPRGrid(receiverGrid.trimmingCharacters(in: .whitespacesAndNewlines)),
           let destination = WSPRGrid(locator) {
            let from = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            let to = CLLocation(latitude: destination.latitude, longitude: destination.longitude)
            let km = (from.distance(from: to) / 1_000).formatted(.number.precision(.fractionLength(0...1)))
            LabeledContent("Approx. distance", value: "\(km) km")
            if let bearing = origin.bearing(to: destination) {
                LabeledContent("Initial bearing", value: "\(Int(bearing.rounded()) % 360)° true")
            }
        }
    }
}
