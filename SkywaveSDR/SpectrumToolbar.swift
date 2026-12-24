import SwiftUI

struct SpectrumToolbar<Readouts: View>: View {
    let title: String
    @Binding var expanded: Bool
    @Binding var spectrumRange: SpectrumLevelRange
    @Binding var spectrumSmoothing: SpectrumSmoothing
    @ViewBuilder let readouts: Readouts

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                expanded.toggle()
            } label: {
                Label(title, systemImage: expanded ? "chevron.down" : "chevron.right")
            }
            .help(expanded ? "Collapse spectrum and waterfall" : "Show spectrum and waterfall")

            if expanded {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        spectrumDisplayControls
                        Spacer(minLength: 0)
                        readouts
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        spectrumDisplayControls
                        readouts
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        spectrumRangePicker
                        spectrumSmoothingPicker
                        readouts
                    }
                }
            }
        }
        .font(.caption)
        .controlSize(.small)
    }

    private var spectrumDisplayControls: some View {
        HStack(spacing: 8) {
            spectrumRangePicker
            spectrumSmoothingPicker
        }
    }

    private var spectrumRangePicker: some View {
        Picker("Spectrum level range", selection: $spectrumRange) {
            ForEach(SpectrumLevelRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
        .help("Set the vertical range of the spectrum in decibels")
    }

    private var spectrumSmoothingPicker: some View {
        Picker("Spectrum smoothing", selection: $spectrumSmoothing) {
            ForEach(SpectrumSmoothing.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
        .help("Average successive spectrum frames to steady the trace")
    }

}

struct SpectrumReadouts: View {
    let frequencyLabel: String?
    let noiseFloor: Float?
    let rfOverload: Bool?
    let cpuCores: Double?
    var overloadLabel = "RF overload"

    var body: some View {
        HStack(spacing: 8) {
            if let frequencyLabel {
                Text(frequencyLabel).help("Tuned frequency")
            }
            if let noiseFloor {
                Text(String(format: "Floor %.1f dBFS", Double(noiseFloor)))
                    .help("Estimated background level from the median spectrum bin")
            }
            if let rfOverload {
                Text(rfOverload ? overloadLabel : "RF OK")
                    .foregroundStyle(rfOverload ? Color.orange : Color.green)
                    .help("Receiver overload or I/Q clipping status")
            }
            if let cpuCores {
                Text(String(format: "CPU %.2f cores", cpuCores))
                    .help("Skywave process CPU usage over the last sample interval")
            }
        }
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .fixedSize()
        .padding(.vertical, 3)
    }
}

struct SpectrumPeakReadout: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let peak: SpectrumPeak

    var body: some View {
        let bars = peak.bars
        HStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<5) { index in
                    let lit = index < bars
                    Capsule()
                        .fill(Color.cyan)
                        .frame(width: 3, height: CGFloat(4 + index * 3))
                        .opacity(lit ? 1 : 0.19)
                        .animation(reduceMotion ? nil : .easeOut(duration: lit ? 0.06 : 0.42), value: lit)
                }
            }
            Text(String(format: "Peak %.1f dBFS", peak.dbFS))
                .monospacedDigit().font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .fixedSize()
        .help("Strongest signal across the full spectrum trace, including adjacent stations")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Full-span peak")
        .accessibilityValue(String(format: "%.1f dBFS, %d of 5 bars", peak.dbFS, bars))
    }
}
