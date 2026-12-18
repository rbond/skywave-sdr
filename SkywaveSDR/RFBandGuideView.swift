import SwiftUI

struct RFBand: Identifiable {
    struct Example: Identifiable {
        let title: String
        let frequency: String
        let use: String
        var id: String { title }

        init(_ title: String, _ frequency: String, _ use: String) {
            self.title = title
            self.frequency = frequency
            self.use = use
        }
    }

    let id: String
    let lowerGHz: Double
    let upperGHz: Double
    let examples: [Example]

    var frequency: String {
        if lowerGHz < 1 { return "\(Int((lowerGHz * 1_000).rounded()))–\(Int((upperGHz * 1_000).rounded())) MHz" }
        if upperGHz == 1_000 { return "\(Int(lowerGHz)) GHz–1 THz" }
        return "\(Int(lowerGHz))–\(Int(upperGHz)) GHz"
    }

    var pickerFrequency: String {
        switch id {
        case "UHF": "0.3–1 GHz"
        case "THz": "0.3–1 THz"
        default: frequency
        }
    }

    var wavelength: String {
        let longest = 0.299_792_458 / lowerGHz
        let shortest = 0.299_792_458 / upperGHz
        let (scale, unit): (Double, String) = longest >= 1 ? (1, "m") : shortest >= 0.01 ? (100, "cm") : (1_000, "mm")
        let digits = unit == "mm" && shortest * scale < 1 ? 2 : 1
        return String(format: "%.*f–%.*f %@", digits, longest * scale, digits, shortest * scale, unit)
    }

    static let all: [Self] = [
        .init(id: "HF", lowerGHz: 0.003, upperGHz: 0.03, examples: [
            .init("International shortwave", "5.9–6.2 MHz", "An example broadcast band for overseas news and programming. Check Shortwave Guide for airtimes."),
            .init("Amateur digital modes", "7.074 and 14.074 MHz", "Common FT8 frequencies on 40 and 20 meters. Open the Digital Modes Activity Map to decode signals."),
            .init("WWV time signals", "5, 10, 15 and 20 MHz", "Listen in AM for UTC announcements and second ticks. The best frequency varies with propagation."),
            .init("Marine Mobile Service Net", "14.300 MHz", "Amateur radio voice traffic using upper sideband. Find the frequency under Amateur Radio."),
            .init("CB radio", "26.965–27.405 MHz", "The U.S. 40-channel CB band includes AM voice. Open CB Radio to browse the channels."),
            .init("Marine weather fax", "9.110 MHz", "A Boston weather chart carrier. Shortwave Weather Fax handles the tuning offset and decodes the chart.")
        ]),
        .init(id: "VHF", lowerGHz: 0.03, upperGHz: 0.3, examples: [
            .init("FM broadcast", "88–108 MHz", "Local stations use wideband FM. Skywave can also display RDS and decode HD Radio where available."),
            .init("Aviation voice", "118–137 MHz", "Air traffic control and pilot communications use AM. Listen for a nearby airport or an airborne aircraft."),
            .init("Two-meter amateur radio", "144–148 MHz", "The U.S. band includes repeaters, simplex voice, and North American APRS on 144.390 MHz."),
            .init("Marine voice and AIS", "156.800, 161.975 and 162.025 MHz", "Channel 16 carries voice. The other two channels carry the vessel reports used by Live Ship Map."),
            .init("NOAA Weather Radio", "162.400–162.550 MHz", "Seven U.S. channels carry forecasts and alerts. Try the NOAA Weather presets."),
            .init("Railroad voice", "160.215–161.565 MHz", "The U.S. railroad channel plan includes dispatch and yard communications. Open Railroad to browse channels.")
        ]),
        .init(id: "UHF", lowerGHz: 0.3, upperGHz: 1, examples: [
            .init("Weather balloon telemetry", "Around 403 MHz", "Radiosondes send temperature, humidity, and position during a flight. Try Weather Balloon Tracker."),
            .init("70-centimeter amateur radio", "420–450 MHz", "U.S. amateur repeaters and simplex channels share this band. Local band plans determine where to listen."),
            .init("Wireless sensors", "433.92 and 915 MHz", "Some weather stations, thermometers, and door sensors use these frequencies. Try Backyard Sensors."),
            .init("FRS and GMRS", "462 and 467 MHz", "Handheld and repeater channels carry short-range voice. Skywave lists both channel plans."),
            .init("Over-the-air television", "470–608 MHz", "U.S. UHF TV RF channels 14–36. In the ATSC build, Broadcast TV uses the RSP2pro for playback."),
            .init("UAT aviation data", "978 MHz", "U.S. aircraft and ground stations broadcast traffic and weather data. Try Cockpit Weather for FIS-B.")
        ]),
        .init(id: "L", lowerGHz: 1, upperGHz: 2, examples: [
            .init("1090ES ADS-B", "1090 MHz", "Aircraft transmit position and altitude. Open Live Aircraft Map with an antenna tuned near 1090 MHz."),
            .init("GPS L1", "1575.42 MHz", "GNSS Lab tracks the L1 C/A navigation signal with a suitable GPS antenna."),
            .init("GOES weather imagery", "1694.1 MHz", "GOES-R satellites broadcast HRIT/EMWIN images and weather products. Use a directional antenna and filtered preamp."),
            .init("Neutral hydrogen", "1420.406 MHz", "Radio astronomers use this spectral line to map neutral gas. Detection typically requires a directional antenna and averaging."),
            .init("Earth imaging radar", "Around 1.257 GHz", "NISAR’s L-band radar measures surface changes over land and ice.")
        ]),
        .init(id: "S", lowerGHz: 2, upperGHz: 4, examples: [
            .init("Wi-Fi and Bluetooth", "Around 2.4 GHz", "Home networks and wireless accessories share this band. Skywave’s Wi-Fi and Bluetooth views use the Mac’s radios."),
            .init("Weather radar", "2.7–3.0 GHz", "U.S. NEXRAD radars measure precipitation and motion in storms."),
            .init("Spacecraft communications", "Around 2.2 GHz", "Some spacecraft use S-band for telemetry, tracking, and command."),
            .init("Earth imaging radar", "Around 3.2 GHz", "NISAR’s S-band radar complements its longer-wavelength L-band measurements.")
        ]),
        .init(id: "C", lowerGHz: 4, upperGHz: 8, examples: [
            .init("Wi-Fi", "5 and 6 GHz", "Access points use channels around 5 GHz and, where available, in the 6 GHz band."),
            .init("Weather radar", "Around 5.6 GHz", "Some weather radar networks use C-band to map rainfall and storm motion."),
            .init("Satellite earth stations", "5.925–6.425 GHz", "An example C-band uplink range used by earth stations to send data to satellites.")
        ]),
        .init(id: "X", lowerGHz: 8, upperGHz: 12, examples: [
            .init("Deep Space Network", "Around 8.4 GHz", "Ground stations receive telemetry and science data from distant spacecraft."),
            .init("Marine radar", "Around 9.4 GHz", "Ship radars use reflected pulses to detect nearby vessels, land, and obstacles."),
            .init("Satellite imaging radar", "Around 9.65 GHz", "Systems such as TerraSAR-X use short radar wavelengths for detailed surface imagery.")
        ]),
        .init(id: "Ku", lowerGHz: 12, upperGHz: 18, examples: [
            .init("Direct-broadcast satellite TV", "12.2–12.7 GHz", "U.S. home satellite dishes receive TV programming in this part of Ku."),
            .init("Satellite uplinks", "14–14.5 GHz", "An example range for ground terminals sending data to communications satellites."),
            .init("Precipitation radar", "13.6 GHz", "NASA and JAXA’s GPM mission uses a Ku-band radar channel to profile rain and snow.")
        ]),
        .init(id: "K", lowerGHz: 18, upperGHz: 27, examples: [
            .init("Speed and motion radar", "Around 24 GHz", "Used by some vehicle speed sensors, motion detectors, and short-range radars."),
            .init("Atmospheric water vapor", "22.235 GHz", "A natural absorption line used in atmospheric measurements."),
            .init("Satellite weather sensing", "23.8 GHz", "Microwave sounders measure brightness temperature to help estimate moisture and cloud conditions.")
        ]),
        .init(id: "Ka", lowerGHz: 27, upperGHz: 40, examples: [
            .init("Satellite broadband", "Around 28–30 GHz", "Some broadband ground terminals use this part of Ka to transmit to satellites."),
            .init("Deep Space Network", "Around 32 GHz", "Some spacecraft send science data back to Earth over a Ka-band downlink."),
            .init("Precipitation radar", "35.5 GHz", "GPM pairs this Ka-band channel with a Ku-band channel to study rain and snow."),
            .init("Radio astronomy", "35–40 GHz", "The lower portion of ALMA Band 1 falls here and supports observations of cold material in space.")
        ]),
        .init(id: "V", lowerGHz: 40, upperGHz: 75, examples: [
            .init("60 GHz wireless", "Around 60 GHz", "WiGig and short wireless bridges use directional links for high data rates."),
            .init("Atmospheric temperature", "Around 51–57 GHz", "Satellite sounders use oxygen absorption to estimate temperatures at different altitudes."),
            .init("Fixed wireless backhaul", "71–75 GHz", "The lower portion of the 71–76 GHz fixed-link band sits here. Narrow beams can connect rooftops.")
        ]),
        .init(id: "W", lowerGHz: 75, upperGHz: 110, examples: [
            .init("Automotive radar", "76–81 GHz", "Vehicle radars measure distance and relative speed for driver-assistance features."),
            .init("Fixed wireless backhaul", "81–86 GHz", "Directional point-to-point links can carry data between buildings or network sites."),
            .init("Cloud radar", "Around 94 GHz", "Research radars measure the vertical structure of clouds and precipitation."),
            .init("Radio astronomy", "84–110 GHz", "This portion of ALMA Band 3 covers molecular lines used to study cold gas.")
        ]),
        .init(id: "mm", lowerGHz: 110, upperGHz: 300, examples: [
            .init("Atmospheric oxygen", "118.75 GHz", "Research radiometers use this oxygen line to help estimate atmospheric temperature."),
            .init("Atmospheric water vapor", "Around 183.31 GHz", "Satellite sounders use channels around this line to estimate humidity at different heights."),
            .init("Radio astronomy", "211–275 GHz", "ALMA Band 6 observes molecular lines and dust emission in star-forming regions."),
            .init("Short-range wireless research", "116–123 and 244–246 GHz", "Examples of U.S. Spectrum Horizons bands for devices and research above 95 GHz.")
        ]),
        .init(id: "THz", lowerGHz: 300, upperGHz: 1_000, examples: [
            .init("Submillimeter astronomy", "602–720 and 787–950 GHz", "ALMA Bands 9 and 10 observe warm dust and molecular gas with specialized receivers."),
            .init("Material spectroscopy", "Around 0.3–1 THz", "Lab instruments measure how materials absorb or transmit terahertz radiation."),
            .init("Non-destructive imaging", "Sub-THz and THz frequencies", "Specialized instruments can examine layered materials such as coatings without cutting them.")
        ])
    ]

    static func scalePosition(_ frequency: Double, within range: ClosedRange<Double>) -> Double {
        log(frequency / range.lowerBound) / log(range.upperBound / range.lowerBound)
    }
}

struct RFBandGuideView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var selected = RFBand.all[3]
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
    private let exampleColumns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 2)
    private let reference = URL(string: "https://explorers.larc.nasa.gov/APSMEX26/SMEX/pdf_files/Prog05a_SOMA%20Spectrum%20Guidance%20Document%20for%20AO%20Proposers.pdf#page=12")!

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                if studio {
                    StudioToolHeading(title: "RF Band Guide", symbol: "chart.bar.xaxis",
                                      subtitle: "Select a range to explore frequencies, wavelengths and uses")
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("RF Band Guide").font(.title.bold())
                        Text("Select a band to see its frequencies and examples.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Link(destination: reference) {
                    Label("NASA Band Reference", systemImage: "arrow.up.right")
                }
                .font(.callout)
            }
            if !studio { Divider() }
            VStack(spacing: 10) {
                bandStrip("HF through UHF", unit: "MHz", range: 0.003...1, ticks: [0.003, 0.03, 0.3, 1])
                bandStrip("Microwave and beyond", unit: "GHz", range: 1...1_000, ticks: [1, 2, 4, 10, 27, 40, 110, 300, 1_000])
            }
            .studioToolPanel(studio)
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(RFBand.all) { band in bandButton(band) }
                    }
                }
                .frame(width: 244)
                .accessibilityLabel("Choose a band")
                selectionDetails.studioToolPanel(studio, padding: 0)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(studio ? 14 : 18)
        .frame(minWidth: 720, minHeight: 450)
        .background(studio ? StudioDeskColors.workArea : Color(red: 21.0 / 255, green: 27.0 / 255, blue: 35.0 / 255))
        .preferredColorScheme(studio ? nil : .dark)
        .studioToolWindow()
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
                            Button { selected = band } label: {
                                Text(band.id)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(active ? Color.black : Color.primary)
                                    .frame(width: max(0, right - left - 1), height: 31)
                                    .background(active ? Color.cyan : bandColor(band).opacity(0.32))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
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
                Text(band.pickerFrequency)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.82)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .background(active ? Color.cyan.opacity(0.17) : bandColor(band).opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(active ? (studio ? StudioDeskColors.highlight : Color.cyan) : Color.secondary.opacity(0.30))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(band.id) band, \(band.frequency)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var selectionDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(selected.id) band examples")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Text("\(selected.frequency) · Free-space wavelength \(selected.wavelength)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: exampleColumns, alignment: .leading, spacing: 10) {
                        ForEach(selected.examples) { example in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(example.title).font(.callout.weight(.semibold))
                                Text(example.frequency).font(.caption.monospacedDigit()).foregroundStyle(studio ? StudioDeskColors.highlight : Color.cyan)
                                Text(example.use).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .background(.quaternary.opacity(0.40), in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityElement(children: .combine)
                        }
                    }
                    Text(selected.lowerGHz >= 2
                         ? "This band is above the direct tuning ranges of the RTL-SDR V4 and RSP2pro. It takes dedicated hardware or a suitable downconverter to receive these frequencies."
                         : "These examples include U.S. channel plans. Frequencies and services can vary by region.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.trailing, 5)
            }
            .id(selected.id)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(studio ? 0 : 0.30), in: RoundedRectangle(cornerRadius: 8))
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
