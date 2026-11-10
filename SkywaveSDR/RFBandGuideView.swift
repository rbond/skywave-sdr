import SwiftUI

struct RFBand: Identifiable {
    let id: String
    let lowerGHz: Double
    let upperGHz: Double
    let examples: String

    var frequency: String {
        if lowerGHz < 1 { return "\(Int((lowerGHz * 1_000).rounded()))–\(Int((upperGHz * 1_000).rounded())) MHz" }
        if upperGHz == 1_000 { return "\(Int(lowerGHz)) GHz–1 THz" }
        return "\(Int(lowerGHz))–\(Int(upperGHz)) GHz"
    }

    var wavelength: String {
        let longest = 0.299_792_458 / lowerGHz
        let shortest = 0.299_792_458 / upperGHz
        let (scale, unit): (Double, String) = longest >= 1 ? (1, "m") : shortest >= 0.01 ? (100, "cm") : (1_000, "mm")
        let digits = unit == "mm" && shortest * scale < 1 ? 2 : 1
        return String(format: "%.*f–%.*f %@", digits, longest * scale, digits, shortest * scale, unit)
    }

    static let all: [Self] = [
        .init(id: "HF", lowerGHz: 0.003, upperGHz: 0.03, examples: "Amateur shortwave · Maritime Mobile Service Net"),
        .init(id: "VHF", lowerGHz: 0.03, upperGHz: 0.3, examples: "FM broadcast · NOAA Weather Radio"),
        .init(id: "UHF", lowerGHz: 0.3, upperGHz: 1, examples: "433 MHz sensors · GMRS"),
        .init(id: "L", lowerGHz: 1, upperGHz: 2, examples: "GPS L1 · ADS-B · GOES HRIT"),
        .init(id: "S", lowerGHz: 2, upperGHz: 4, examples: "2.4 GHz Wi-Fi · Spacecraft telemetry"),
        .init(id: "C", lowerGHz: 4, upperGHz: 8, examples: "5 GHz Wi-Fi · Satellite downlinks"),
        .init(id: "X", lowerGHz: 8, upperGHz: 12, examples: "Deep-space links · Imaging radar"),
        .init(id: "Ku", lowerGHz: 12, upperGHz: 18, examples: "Satellite TV · Satellite links"),
        .init(id: "K", lowerGHz: 18, upperGHz: 27, examples: "24 GHz radar · Satellite links"),
        .init(id: "Ka", lowerGHz: 27, upperGHz: 40, examples: "Satellite broadband · High-rate spacecraft links"),
        .init(id: "V", lowerGHz: 40, upperGHz: 75, examples: "60 GHz wireless links"),
        .init(id: "W", lowerGHz: 75, upperGHz: 110, examples: "77 GHz automotive radar"),
        .init(id: "mm", lowerGHz: 110, upperGHz: 300, examples: "Millimeter-wave sensing and research"),
        .init(id: "THz", lowerGHz: 300, upperGHz: 1_000, examples: "Submillimeter astronomy · Spectroscopy")
    ]

    static func scalePosition(_ frequency: Double, within range: ClosedRange<Double>) -> Double {
        log(frequency / range.lowerBound) / log(range.upperBound / range.lowerBound)
    }
}

struct RFBandGuideView: View {
    @State private var selected = RFBand.all[3]
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 7), count: 7)
    private let reference = URL(string: "https://explorers.larc.nasa.gov/APSMEX26/SMEX/pdf_files/Prog05a_SOMA%20Spectrum%20Guidance%20Document%20for%20AO%20Proposers.pdf#page=12")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Spectrum", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.cyan)
                        Text("RF Band Guide").font(.title.bold())
                        Text("Radar and microwave band names · 3 MHz to 1 THz")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Link(destination: reference) {
                        Label("NASA Band Reference", systemImage: "arrow.up.right")
                    }
                    .font(.callout)
                }
                Divider()
                bandStrip("HF through UHF", unit: "MHz", range: 0.003...1, ticks: [0.003, 0.03, 0.3, 1])
                bandStrip("Microwave and beyond", unit: "GHz", range: 1...1_000, ticks: [1, 2, 4, 10, 27, 40, 110, 300, 1_000])
                LazyVGrid(columns: columns, spacing: 7) {
                    ForEach(RFBand.all) { band in bandButton(band) }
                }
                selectionDetails
            }
            .padding(22)
        }
        .frame(minWidth: 720, minHeight: 450)
        .background(Color(red: 21.0 / 255, green: 27.0 / 255, blue: 35.0 / 255))
        .preferredColorScheme(.dark)
    }

    private func bandStrip(_ title: String, unit: String, range: ClosedRange<Double>, ticks: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text("Log scale · \(unit)").font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 5).fill(.quaternary.opacity(0.35)).frame(height: 31)
                    ZStack(alignment: .topLeading) {
                        ForEach(RFBand.all.filter { $0.lowerGHz >= range.lowerBound && $0.upperGHz <= range.upperBound }) { band in
                            let left = width * RFBand.scalePosition(band.lowerGHz, within: range)
                            let right = width * RFBand.scalePosition(band.upperGHz, within: range)
                            let active = selected.id == band.id
                            Text(band.id)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(active ? Color.black : Color.primary)
                                .frame(width: max(0, right - left - 1), height: 31)
                                .background(active ? Color.cyan : bandColor(band).opacity(0.32))
                                .position(x: (left + right) / 2, y: 15.5)
                        }
                    }
                    .frame(width: width, height: 31)
                    .clipShape(RoundedRectangle(cornerRadius: 5))

                    ForEach(ticks, id: \.self) { tick in
                        let first = tick == range.lowerBound
                        let last = tick == range.upperBound
                        let x = first ? 32 : last ? width - 32 : width * RFBand.scalePosition(tick, within: range)
                        Text(tickLabel(tick, range: range))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .frame(width: 64, alignment: first ? .leading : last ? .trailing : .center)
                            .position(x: x, y: 43)
                    }
                }
            }
            .frame(height: 52)
            .accessibilityHidden(true)
        }
    }

    private func tickLabel(_ value: Double, range: ClosedRange<Double>) -> String {
        if value == 1_000 { return "1 THz" }
        if value == 1 { return "1 GHz" }
        if value == range.lowerBound { return "3 MHz" }
        return String(Int((value < 1 ? value * 1_000 : value).rounded()))
    }

    private func bandButton(_ band: RFBand) -> some View {
        let active = band.id == selected.id
        return Button { selected = band } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(band.id).font(.subheadline.weight(.semibold))
                Text(band.frequency)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.82)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 49, alignment: .leading)
            .background(active ? Color.cyan.opacity(0.17) : bandColor(band).opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(active ? Color.cyan : Color.secondary.opacity(0.30))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(band.id) band, \(band.frequency)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var selectionDetails: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(selected.id)
                .font(.title3.weight(.bold)).foregroundStyle(.black)
                .frame(minWidth: 48, minHeight: 42)
                .background(.cyan, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("Selected band \(selected.id)")
            detail("Frequency", selected.frequency).frame(minWidth: 117, alignment: .leading)
            detail("Free-space wavelength", selected.wavelength).frame(minWidth: 145, alignment: .leading)
            detail("Examples", selected.examples).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(.quaternary.opacity(0.30), in: RoundedRectangle(cornerRadius: 8))
    }

    private func detail(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium)).monospacedDigit()
        }
    }

    private func bandColor(_ band: RFBand) -> Color {
        switch band.lowerGHz {
        case ..<1: .blue
        case ..<12: .cyan
        case ..<40: .purple
        default: .orange
        }
    }
}
