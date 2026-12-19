import SwiftUI

enum AntennaGuideTopic: String {
    case cb, murs, frs, gmrs, railroad, marine, wifi, bluetooth
    case amateurVHF, amateurUHF, amateurHF, aircraft

    init(service: PersonalRadioService) {
        switch service {
        case .murs: self = .murs
        case .frs: self = .frs
        case .gmrs: self = .gmrs
        case .railroad: self = .railroad
        case .marine: self = .marine
        }
    }

    struct Option: Identifiable {
        let id: String
        let title: String
        let detail: String
    }

    struct Guide {
        let band: String
        let options: [Option]
        let tip: String
    }

    var usesSDR: Bool { self != .wifi && self != .bluetooth }

    var guide: Guide {
        switch self {
        case .cb:
            Guide(
                band: "27 MHz · CB channels 1–40",
                options: [
                    Option(id: "cb-vertical", title: "27 MHz CB vertical",
                           detail: "For fixed listening, try a CB base antenna or a vertical dipole cut for 27 MHz. A quarter-wave whip is roughly 8½–9 feet long and needs a ground plane."),
                    Option(id: "cb-loaded-whip", title: "Loaded CB whip",
                           detail: "A shorter 27 MHz whip is easier to fit. Choose a CB model and use the mount or metal ground plane the antenna calls for.")
                ],
                tip: "A small VHF or UHF whip may hear very close CB traffic. Use a 27 MHz antenna when you want to hear weaker stations."
            )
        case .murs:
            Guide(
                band: "151.820–154.600 MHz · VHF",
                options: [
                    Option(id: "murs-vhf-vertical", title: "VHF vertical rated for 151–155 MHz",
                           detail: "Check that the published receive range covers both MURS frequency groups. An existing attic VHF antenna may already cover them."),
                    Option(id: "murs-adjustable-dipole", title: "Adjustable vertical dipole",
                           detail: "Start with about 18–19 inches per leg, one pointing up and one down. Try it near a window and compare signal levels.")
                ],
                tip: "Check the antenna on both the 151 MHz and 154 MHz channels before choosing a permanent spot."
            )
        case .frs:
            Guide(
                band: "462 and 467 MHz · UHF",
                options: [
                    Option(id: "frs-uhf-whip", title: "Short 462/467 MHz whip",
                           detail: "A quarter-wave UHF whip is roughly 6 inches long. Use a suitable ground plane, or choose a dipole if you need a freestanding indoor setup."),
                    Option(id: "frs-uhf-vertical", title: "UHF base or window antenna",
                           detail: "Choose an antenna rated to receive both 462 and 467 MHz. The same antenna can cover GMRS.")
                ],
                tip: "Try moving the antenna higher or nearer a window first. Keep the UHF coax run short where practical."
            )
        case .gmrs:
            Guide(
                band: "462 and 467 MHz · UHF",
                options: [
                    Option(id: "gmrs-uhf-vertical", title: "GMRS vertical for both channel groups",
                           detail: "Look for 462.550–462.725 MHz for repeater outputs and 467.550–467.725 MHz if you also monitor repeater inputs."),
                    Option(id: "gmrs-magnetic-mount", title: "GMRS magnetic mount",
                           detail: "A compact 462/467 MHz mag mount is a practical way to try different spots. Use the metal surface specified for the mount.")
                ],
                tip: "Start with the 462 MHz output channels when looking for a repeater. For a long cable run, use low-loss coax rated for UHF."
            )
        case .railroad:
            Guide(
                band: "160.215–161.565 MHz · AAR channels in Skywave",
                options: [
                    Option(id: "railroad-vhf-vertical", title: "Railroad or 160–162 MHz vertical",
                           detail: "For railroad-focused listening, look for a vertical rated around 161 MHz. A quarter-wave element is roughly 18 inches long."),
                    Option(id: "railroad-vhf-uhf-scanner", title: "Wideband scanner antenna",
                           detail: "A VHF/UHF scanner antenna or discone rated around 160–162 MHz can also serve MURS, FRS, and GMRS if its published range includes those bands.")
                ],
                tip: "Try an existing attic VHF antenna first if its receive range covers 160–162 MHz. Compare the same channels when you change position."
            )
        case .marine:
            Guide(
                band: "156–162 MHz · Marine VHF",
                options: [
                    Option(id: "marine-vhf-vertical", title: "Marine VHF vertical",
                           detail: "Use a vertically polarized antenna rated for 156–162 MHz. Mount it high and clear of metal obstructions for a better path to vessels and shore stations."),
                    Option(id: "marine-vhf-dipole", title: "Attic VHF antenna or vertical dipole",
                           detail: "Try your attic antenna if it covers the band. For a simple dipole, start with two 18–19 inch legs, one up and one down.")
                ],
                tip: "Channel 16 is used for calling and safety. Channel 1022 (22A) carries U.S. Coast Guard marine safety broadcasts, often announced on channel 16."
            )
        case .amateurVHF:
            Guide(
                band: "146.520 MHz · 2 meters",
                options: [
                    Option(id: "amateur-2m-vertical", title: "2-meter vertical",
                           detail: "Try a vertical rated for 144–148 MHz. A quarter-wave whip is roughly 19 inches long and uses a ground plane."),
                    Option(id: "amateur-2m-dipole", title: "Adjustable vertical dipole",
                           detail: "Start with about 19 inches per leg, one pointing up and one down. Try it by a window or in the attic.")
                ],
                tip: "An attic VHF antenna is a good first test if its receive range includes 146.520 MHz."
            )
        case .amateurUHF:
            Guide(
                band: "446.000 MHz · 70 centimeters",
                options: [
                    Option(id: "amateur-70cm-vertical", title: "70-centimeter vertical",
                           detail: "Check that the antenna covers 446 MHz. A quarter-wave whip is roughly 6½ inches long and uses a ground plane."),
                    Option(id: "amateur-dual-band", title: "2-meter and 70-centimeter dual-band vertical",
                           detail: "One dual-band antenna can cover both FM calling frequencies. Check the published receive range for 146.520 and 446.000 MHz.")
                ],
                tip: "Keep long UHF cable runs low-loss. A whip sold only for 462/467 MHz may be a poor fit at 446 MHz."
            )
        case .amateurHF:
            Guide(
                band: "14.300 MHz · 20 meters",
                options: [
                    Option(id: "amateur-20m-dipole", title: "20-meter wire dipole",
                           detail: "A half-wave dipole starts at roughly 33 feet total, split into two equal legs. Use a center-fed horizontal setup where you have room."),
                    Option(id: "amateur-hf-loop", title: "Compact HF receive loop",
                           detail: "For a smaller setup, try a receive loop rated for 14.3 MHz. Rotate it and compare signal and noise to find a useful position.")
                ],
                tip: "Use an HF antenna for this preset. A short VHF or UHF whip is a poor starting point for weak signals on 20 meters."
            )
        case .aircraft:
            Guide(
                band: "1090 MHz · ADS-B",
                options: [
                    Option(id: "adsb-window-whip", title: "1090 MHz window antenna",
                           detail: "Start with a dedicated 1090 MHz vertical whip near a high window with a clear view of the sky. A quarter-wave whip is about 2¾ inches (6.9 cm) long and needs a suitable ground plane."),
                    Option(id: "adsb-omni-vertical", title: "Outdoor 1090 MHz omnidirectional antenna",
                           detail: "For a fixed setup, use a vertical rated for 1090 MHz in a clear location. Keep the receiver close to the antenna, or use low-loss coax rated for 1090 MHz on longer runs.")
                ],
                tip: "A VHF attic antenna may have weak reception at 1090 MHz. Compare the map’s message count over similar tracking intervals when you change antennas or placement."
            )
        case .wifi:
            Guide(
                band: "2.4, 5, and 6 GHz · depends on the Mac",
                options: [
                    Option(id: "wifi-mac-adapter", title: "Use the Mac’s Wi-Fi radio",
                           detail: "The Wi-Fi window reads the interface reported by macOS. An antenna connected to the RTL-SDR does not affect its readings.")
                ],
                tip: "To compare placement, move the Mac closer to the access point or into a clearer path, then scan again."
            )
        case .bluetooth:
            Guide(
                band: "2.4 GHz · Bluetooth",
                options: [
                    Option(id: "bluetooth-mac-adapter", title: "Use the Mac’s Bluetooth radio",
                           detail: "The Bluetooth window reads devices and advertisements reported by macOS. It does not use the RTL-SDR or its antenna.")
                ],
                tip: "Bring the device closer, remove metal obstructions, and try moving USB hubs away from the Mac if readings are erratic."
            )
        }
    }
}

struct AntennaGuideView: View {
    @Environment(\.studioMapDetail) private var studio
    let topic: AntennaGuideTopic
    @State private var expanded: Bool

    init(topic: AntennaGuideTopic, expanded: Bool = false) {
        self.topic = topic
        _expanded = State(initialValue: expanded)
    }

    // The aircraft map presents just the contents in a separate popover.
    var contents: some View { GuideContents(topic: topic) }

    private struct GuideContents: View {
        @Environment(\.studioMapDetail) private var studio
        let topic: AntennaGuideTopic

        var body: some View {
            let guide = topic.guide
            return VStack(alignment: .leading, spacing: 10) {
                ForEach(guide.options) { option in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(option.title).font(.subheadline.weight(.semibold))
                            .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                        Text(option.detail).font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Label(guide.tip, systemImage: "lightbulb")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if topic.usesSDR {
                    Text("RTL-SDR Blog V4 uses a standard 50 Ω SMA input. Check the antenna cable’s connector and use the matching adapter if needed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            contents
                .padding(.top, 10)
                .padding(.bottom, 2)
        } label: {
            HStack(spacing: 10) {
                Label("Antenna Guide", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(topic.guide.band).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .studioInsetBackground(studio, opacity: 0.25)
    }
}
