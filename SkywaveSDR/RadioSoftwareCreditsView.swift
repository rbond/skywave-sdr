import SwiftUI

struct RadioSoftwareCreditsView: View {
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                Label("Behind the Signal", systemImage: "waveform.path")
                    .font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text("The radio tools, decoders, and libraries Skywave uses.")
                    .foregroundStyle(.secondary)
                TextField("Find a tool or Skywave feature", text: $query, prompt: Text("Find a tool or Skywave feature"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 300)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))

            let groups = visibleGroups
            if groups.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(group.name).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 10)], spacing: 10) {
                                    ForEach(group.entries) { entry in
                                        credit(entry)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 540, minHeight: 470)
    }

    private var visibleGroups: [RadioSoftwareGroup] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return RadioSoftwareGroup.catalog }
        return RadioSoftwareGroup.catalog.compactMap { group in
            if group.name.localizedStandardContains(search) { return group }
            let entries = group.entries.filter {
                [$0.name, $0.feature, $0.use].contains { $0.localizedStandardContains(search) }
            }
            return entries.isEmpty ? nil : RadioSoftwareGroup(name: group.name, entries: entries)
        }
    }

    private func credit(_ entry: RadioSoftwareCredit) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Link(destination: entry.project) {
                HStack {
                    Text(entry.name).font(.headline)
                    Spacer(minLength: 5)
                    Image(systemName: "arrow.up.right").font(.caption).accessibilityHidden(true)
                }
            }
            Text(entry.feature).font(.subheadline.weight(.medium))
            Text(entry.use).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.24), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct RadioSoftwareCredit: Identifiable {
    let name: String
    let feature: String
    let use: String
    let project: URL
    var id: String { name }

    init(_ name: String, _ feature: String, _ use: String, _ project: String) {
        self.name = name
        self.feature = feature
        self.use = use
        self.project = URL(string: project)!
    }
}

private struct RadioSoftwareGroup: Identifiable {
    let name: String
    let entries: [RadioSoftwareCredit]
    var id: String { name }

    // Update this inventory whenever a Skywave feature adds, removes, or switches software.
    static let catalog: [Self] = {
        var groups = [
            Self(name: "Receiver access", entries: [
                .init("Ferrite Link protocol", "Radtel RT-950 Pro · Receiver Setup · Receiver Desk · Reviewed VFO tuning · Direct iPhone radio state and tuning · Diagnostics & Support",
                      "Skywave implements Ferrite Link v1 natively in shared Swift code. It reads firmware, verified hardware identity and A/B/C slot state through the Mac USB programming cable or native Mac/iPhone Bluetooth LE. Reviewed tuning writes only one slot’s VFO frequency and receive mode, followed by independent readback. It sends no saved-channel edits, terminal commands, packet transmissions or PTT. USB and BLE endpoints associate only after the radio reports a valid matching MCU identity. Firmware runs on the owner’s radio; no Ferrite or Console runtime is bundled. Diagnostics inspects existing sessions and excludes radio identifiers, locations, PINs and payloads from support reports.",
                      "https://github.com/FerriteFW/ferrite"),
                .init("B.B. Link", "Shared radio identities and connections · Direct iPhone APRS, saved history/trails, messages and notifications, listening recovery, Packet Setup/presets, APRS Live Activity and reviewed beacons · Diagnostics & Support · Reception Inspector · Station Watchlist Alerts · Telemetry and Bulletins",
                      "Island Magic's adapter firmware bridges the Kenwood Bluetooth Classic serial TNC to the BLE KISS service used by Skywave's native CoreBluetooth packet connection. The iPhone reuses Skywave’s APRS decoder, persistent station/trail history and message/acknowledgement engine, continues receiving through native Bluetooth background events, and adds single-use foreground beacon reviews. Its native ActivityKit display shows received packet/station counts without adding a radio runtime. Adapter telemetry confirms its paired radio connection. Packet Setup temporarily exits KISS and passes native TH-D74 PC commands through the bridge for identity/settings reads, reviewed VFO packet presets, read-back and recovery. Phone reviews can explicitly switch the selected band from Call or memory to VFO, retaining saved channels and backing up its underlying VFO and memory selection before changing source. This adapter is used by the iPhone only; the Mac connects directly to the Kenwood with native Bluetooth Classic. Verified tuning feeds the iPhone APRS card as a historical read. This feature provides no audio, I/Q or USB configuration snapshot support. The firmware runs on the owner's adapter; Skywave bundles no third-party Bluetooth runtime. Diagnostics & Support inspects existing connection/stream observations and runtime-file availability without opening another radio; exported reports omit device identifiers and payloads. Reception Inspector reads the recorded packet header through shared native code; it adds no radio command, transmit path or runtime. Station Watchlist Alerts observes already-decoded live packets in shared native code, with exact source callsigns, quiet intervals and opt-in local notifications; it opens no additional radio connection and sends no RF. Dedicated telemetry and bulletin sheets interpret retained packets with native code, without new queries, RF or a decoder runtime.",
                      "https://github.com/islandmagic/bb-link"),
                .init("Apple IOBluetooth", "Receiver Desk, Receiver Setup, Local APRS Map and GNSS Lab GPS · direct Kenwood Bluetooth · Diagnostics & Support · Reception Inspector · Station Watchlist Alerts · Telemetry and Bulletins",
                      "Uses macOS Bluetooth Classic SPP/RFCOMM to connect directly to an already-paired TH-D74 without B.B. Link, a generated serial port or an external driver. The paired radio's cached SPP service supplies the serial channel, with native SDP discovery when missing; asynchronous RFCOMM carries KISS packets, reviewed beacons and the shared Packet Setup/recovery commands. The Mac does not send B.B. Link hardware telemetry. Desk and Map share one app-owned connection; Receiver Setup lists paired radios and displays that connection without opening another. Shared APRS tools add persistent history, favorites/trails, reviewed messaging, local notifications, health and opt-in receive-only recovery. Paired phones can view the Mac Bluetooth session through the existing authenticated remote link without taking over the radio. USB ownership, bounded submission and sleep/quit cleanup preserve existing receiver workflows. GNSS Lab also uses the same native driver for receive-only GPS/NMEA positions and satellite reports, with exclusive radio ownership and no control or RF writes. This system framework ships with macOS; Skywave bundles no third-party Bluetooth runtime. B.B. Link remains the iPhone transport. Diagnostics & Support inspects existing connection/stream observations and runtime-file availability without opening another radio; exported reports omit device identifiers and payloads. Reception Inspector reads the recorded packet header through shared native code; it adds no radio command, transmit path or runtime. Station Watchlist Alerts observes already-decoded live packets in shared native code, with exact source callsigns, quiet intervals and opt-in local notifications; it opens no additional radio connection and sends no RF. Dedicated telemetry and bulletin sheets interpret retained packets with native code, without new queries, RF or a decoder runtime.",
                      "https://developer.apple.com/documentation/iobluetooth"),
                .init("APRS protocol reference", "Telemetry and Bulletins · Reception Inspector · Mac USB/Bluetooth/SDR and iPhone B.B. Link/Through Mac",
                      "The APRS protocol reference documents TNC2 path markings and third-party encapsulation. Skywave implements its own bounded, read-only header analysis, with explicit uncertainty about direct reception and physical hop counts. APRS-IS gateway/q rules are also linked in the inspector. Chapters 13/14 also define telemetry metadata, quadratic scaling, bit sense and bulletin/announcement addresses used by the dedicated receive-only data views. This is a protocol reference, not a bundled decoder library.",
                      "https://www.aprs.org/doc/APRS101.PDF"),
                .init("rtl-sdr / librtlsdr", "Shared radio identities and connections · Receiver Desk · iPhone receiver selection, independent audio, spectrum and waterfall · HF Aviation · Digital Modes Activity Map · WSPR Propagation Map · Local APRS Map and inbox · RTL-SDR features · Diagnostics & Support · Local APRS Tools · Reception Inspector · Station Watchlist Alerts · Telemetry and Bulletins",
                      "Opens, tunes, adjusts tuner gain, and streams I/Q from RTL-SDR devices. Skywave’s bundled rtl-sdr 2.0.3 includes a local cancellation fix that waits for every submitted USB transfer’s completion before freeing its buffers when stopping or disconnecting a receiver. iPhone listening can keep an RTL-SDR stream while Receiver Desk uses a different physical SDR; both interfaces share a stream when selecting the same receiver. Other uses include HF Aviation USB voice/VOLMET, Digital Modes, WSPR, Aviation WX AM voice reception and the native APRS map/message decoder. HF Aviation and Local APRS Map keep separate live tuner-gain settings. GNSS Lab pipes native I/Q to Pocket SDR and reports sample-driven receiver status. Aviation data decoders also use Skywave-owned I/Q pipes, letting Receiver Desk share the existing stream’s spectrum and gain telemetry. The rtl_sdr and rtl_fm tools also feed aviation and balloon decoders. Diagnostics & Support inspects existing connection/stream observations and runtime-file availability without opening another radio; exported reports omit device identifiers and payloads. Local APRS Tools records native decoded packets in a separate persistent SDR archive and receive-only inbox, sharing export, station filters/favorites, trails/weather, requested distance/bearing and opt-in message notifications. Health reads the existing receiver stream without opening another USB connection or adding an RF transmit path. Reception Inspector reads the recorded packet header through shared native code; it adds no radio command, transmit path or runtime. Station Watchlist Alerts observes already-decoded live packets in shared native code, with exact source callsigns, quiet intervals and opt-in local notifications; it opens no additional radio connection and sends no RF. Dedicated telemetry and bulletin sheets interpret retained packets with native code, without new queries, RF or a decoder runtime.",
                      "https://github.com/osmocom/rtl-sdr"),
                .init("libusb", "RTL-SDR USB access · iPhone Remote’s Mac receiver",
                      "Provides the USB transfers used by librtlsdr on the Mac, including reception controlled from iPhone Remote. The phone receives demodulated audio and the existing native RF spectrum for its spectrum/waterfall, without another USB stream or driver.", "https://libusb.info/"),
                .init("SDRplay Hardware API", "Shared radio identities and connections · RSP2pro reception · iPhone receiver selection, independent audio, spectrum and waterfall · HF Aviation · Digital Modes Activity Map · WSPR Propagation Map · Local APRS Map and inbox · GNSS Lab · Aviation WX · Live Aircraft Map · Backyard Sensors · GMRS Radio · NOAA Weather Radio · Diagnostics & Support · Local APRS Tools · Reception Inspector · Station Watchlist Alerts · Telemetry and Bulletins",
                      "SDRplay’s separately installed API supplies I/Q samples and controls tuning, gain, and antenna inputs. The iPhone receiver picker can select an available RSP independently of the Mac desk, while existing receiver ownership checks protect active decoder sessions. HF Aviation USB voice/VOLMET, Digital Modes, WSPR, Local APRS Map and GNSS Lab use its LNA and IF gain controls. Digital Modes can retry transient SDRplay stream/service failures three times on the same reserved receiver, restoring its frequency, antenna and gain without restarting the API service or another radio. HF Aviation also supports the High-Z HF antenna input. GNSS Lab reads the active stream’s hardware overload flag. GNSS and aviation I/Q streams share their live spectrum and receiver settings with Receiver Desk without another USB connection. It also feeds Aviation WX AM voice reception and the native APRS map/message decoder. Live Aircraft Map uses its ADS-B sampling and filtering settings. Diagnostics & Support inspects existing connection/stream observations and runtime-file availability without opening another radio; exported reports omit device identifiers and payloads. Local APRS Tools records native decoded packets in a separate persistent SDR archive and receive-only inbox, sharing export, station filters/favorites, trails/weather, requested distance/bearing and opt-in message notifications. Health reads the existing receiver stream without opening another USB connection or adding an RF transmit path. Reception Inspector reads the recorded packet header through shared native code; it adds no radio command, transmit path or runtime. Station Watchlist Alerts observes already-decoded live packets in shared native code, with exact source callsigns, quiet intervals and opt-in local notifications; it opens no additional radio connection and sends no RF. Dedicated telemetry and bulletin sheets interpret retained packets with native code, without new queries, RF or a decoder runtime.",
                      "https://sdrplay.com/hardware-api/"),
                .init("SoapySDR and SoapyRTLSDR", "GNSS Lab · SDR reception",
                      "Provide the SoapySDR adapters included with the Pocket SDR runtime. Skywave’s current live RTL-SDR and SDRplay streams use native receiver adapters and are piped into the decoder.",
                      "https://github.com/pothosware/SoapySDR"),
                .init("TH-D74 PC command reference", "Shared radio identities and connections · Receiver Setup Kenwood detection and configuration · Receiver Desk Kenwood USB · HF Aviation Kenwood USB audio · Aviation WX Kenwood AM audio · Live Ship Map Kenwood AIS Detect · Digital Modes and WSPR Kenwood audio · NOAA Weather Radio Kenwood audio · Local APRS Map · iPhone Kenwood Band B USB voice and receiver selection · iPhone Kenwood APRS start/stop and reviewed KISS beacons · Mac/iPhone Bluetooth Packet Setup/presets and verified tuning · Kenwood Setup · Beacon Radio GPS · GNSS Lab Kenwood source · Local APRS Tools",
                      "Documents commands used by Skywave’s native TH-D74 receiver, setup and GPS adapters. Receiver Setup reuses verified settings reads and manual configuration; device detection uses native macOS metadata without opening the radio. Receiver Desk controls Band B VFO tuning, mode, AF output and squelch, then restores temporary settings. HF Aviation, Digital Modes and WSPR use the same adapter for verified upper-sideband dial tuning and native Core Audio AF capture. NOAA Weather Radio uses the same native USB AF path in narrow FM for playback, recordings, SAME alerts and transcription. Live Ship Map uses Band B FM Detect output for one AIS channel, native 48 kHz USB capture and Skywave’s AIS decoder, then restores the original output and tuning. GPS readers likewise restore output/sentences. iPhone APRS can start/stop the shared native Kenwood KISS USB service without a Mac APRS window, and uses it for station/packet views and explicitly reviewed position beacons; it adds no radio runtime. The iPhone Radio tab also reuses the native Band B control/USB AF adapter for tuning and listening, restores temporary settings on Stop, and refuses to interrupt APRS or another Kenwood owner. Direct Mac Bluetooth and iPhone Packet Setup also use these commands, through native RFCOMM on Mac and B.B. Link on iPhone, for verified identity, band/frequency/speed reads and reviewed FM VFO presets, saving recovery before changes and restoring KISS afterward. The same VM, MR and read-only FO commands support reviewed Call/memory-to-VFO transitions and recovery of the underlying VFO and original selection. Broader configuration snapshots stay on Mac USB. USB audio uses native macOS Core Audio; no external control runtime is bundled. Local APRS Tools uses the shared station/history UI for persistent reception archives, CSV/TNC2 exports, favorites, filters, trails, weather, requested observer distance/bearing and received-message notifications. SDR inputs remain receive-only; USB KISS transmission continues through the existing explicitly enabled owner.",
                      "https://github.com/LA3QMA/TH-D74-Kenwood")
            ]),
            Self(name: "Broadcast and amateur digital", entries: [
                .init("nrsc5", "HD Radio / IBOC · HD Weather · iPhone Remote HD listening",
                      "Decodes digital FM programs, station and song metadata, and HD Radio data packets. iPhone Remote can tune the main HD program and receive its demodulated audio from this existing Mac decoder.",
                      "https://github.com/theori-io/nrsc5"),
                .init("FAAD2", "HD Radio audio · iPhone Remote HD listening",
                      "A patched build of FAAD2 decodes HD Radio’s HDC audio inside the nrsc5 helper.",
                      "https://github.com/knik0/faad2"),
                .init("FFTW", "HD Radio · iPhone Remote HD listening · decoder runtimes",
                      "Supplies fast Fourier transforms used in digital signal processing, including Skywave’s HD Radio decoder.",
                      "https://www.fftw.org/"),
                .init("WSJT-X", "Digital Modes Activity Map · WSPR Propagation Map · iPhone Digital Modes",
                      "Supplies jt9 for FT8, FT4, JT4, JT9, JT65, Q65, FST4, FST4W, and MSK144, and wsprd for WSPR. The shared Mac service also decodes FT8, FT4 and WSPR for the iPhone Digital tab. Decodes recordings from SDR demodulation or the Kenwood’s native USB AF audio input.",
                      "https://wsjt.sourceforge.io/"),
                .init("Qt", "WSJT-X helper runtime · iPhone Digital Modes",
                      "Provides runtime libraries used by the packaged WSJT-X decoder.",
                      "https://www.qt.io/"),
                .init("Boost", "WSJT-X and satellite decoder runtimes · iPhone Digital Modes",
                      "Supplies C++ support libraries used by the packaged jt9 and SatDump tools.",
                      "https://www.boost.org/")
            ]),
            Self(name: "Emergency communications references", entries: [
                .init("CISA AUXFOG", "Emcom → AUXFOG Field Guide (Mac)",
                      "Provides the original Auxiliary Communications Field Operations Guide PDF for explicit download and offline reading, search, contents and page bookmarks. The built-in source is the June 2016 edition; user-imported PDFs are labeled separately. The guide is reference material, not a live frequency feed. PDF display uses Apple’s PDFKit, already used by Skywave’s spectrum charts.",
                      "https://www.cisa.gov/safecom/eauxfog-mobile-app")
            ]),
            Self(name: "Weather, aviation, and navigation", entries: [
                .init("Apple WeatherKit", "Satellite pass-time weather on Mac and iPhone · Large iPhone saved-pass widget",
                      "Apple’s native WeatherKit supplies hourly temperature, precipitation probability, cloud cover and wind for the saved observing location and pass time. Forecasts use a short-lived performance cache, require internet access to refresh, and include Apple’s official attribution and data-source link. They are kept separate from the offline pass library and Emcom’s NWS briefing; no weather service key or new radio runtime is bundled.",
                      "https://developer.apple.com/weatherkit/"),
                .init("National Weather Service API", "Emcom → NWS Location Weather (Mac)",
                      "The official weather.gov API supplies nearby station observations, hourly forecasts and active alerts for supported U.S. locations. Skywave preserves official alert wording and source links, shows fetched/observed times and unavailable components, and lets the operator choose a saved site independently of satellite planning. This on-demand window does not monitor alerts or send weather notifications while closed. Uses native URLSession; no new decoder or radio package.",
                      "https://www.weather.gov/documentation/services-web-api"),
                .init("SatelliteKit", "Satellite Pass Planner · Ranked passes and tonight planning · iPhone Work This Pass and saved-pass widget · Mac live tracking",
                      "Supplies the shared SGP4/SDP4 orbit propagation engine and approximate solar direction. Skywave calculates observer-relative pass times, antenna bearings, downlink Doppler, Earth-shadow illumination and geometric visual-viewing opportunities on both Mac and iPhone, including offline recalculation from downloaded orbital elements. The same predictions support receive-opportunity rankings, site-local evening planning, live antenna/tuning dashboards, rehearsal and iPhone foreground spoken/haptic cues. Saved predicted times also feed native one-hour pass reminders on Mac and iPhone and the iPhone Home Screen saved-pass widget. The widget reads a local display snapshot rather than propagating or downloading orbits. MIT-licensed sources are pinned locally; no radio is controlled by the planner.",
                      "https://github.com/gavineadie/SatelliteKit"),
                .init("SatNOGS DB and AMSAT status", "Satellite Pass Planner · iPhone offline satellite catalog",
                      "SatNOGS supplies orbital elements and transmitter frequencies/modes; AMSAT supplies amateur satellite identities, searchable alternate names and timestamped community operating reports. NORAD-based catalog matching includes established amateur satellites even when their SatNOGS transmitter service is Unknown. Downloaded records retain source and freshness information and do not establish reception at the observer's location.",
                      "https://db.satnogs.org/"),
                .init("Natural Earth", "Satellite Pass Planner · iPhone offline ground-track maps and large Home Screen widget",
                      "Public-domain 1:110m land outlines provide offline map backgrounds in the planner and the large iPhone saved-pass widget, without downloaded Apple map tiles.",
                      "https://www.naturalearthdata.com/"),
                .init("SatDump", "GOES Satellite Weather",
                      "Processes the GOES HRIT/EMWIN broadcast into weather imagery and other satellite products.",
                      "https://www.satdump.org/"),
                .init("rtl_433", "Backyard Sensors",
                      "Identifies supported wireless sensors and decodes their temperature, humidity, wind, and other measurements.",
                      "https://github.com/merbanan/rtl_433"),
                .init("radiosonde_auto_rx", "Weather Balloon Tracker",
                      "Supplies the fsk_demod and rs41mod tools used to recover Vaisala RS41 position and telemetry.",
                      "https://github.com/projecthorus/radiosonde_auto_rx"),
                .init("RS radiosonde decoders", "Weather Balloon Tracker",
                      "The upstream RS41 decoder behind the rs41mod tool shipped through radiosonde_auto_rx.",
                      "https://github.com/rs1729/RS"),
                .init("Codec 2 FSK tools", "Weather Balloon Tracker",
                      "The fsk_demod code carried by radiosonde_auto_rx turns balloon FSK signals into symbols for rs41mod.",
                      "https://github.com/drowe67/codec2"),
                .init("dump978", "Cockpit Weather",
                      "Decodes 978 MHz UAT ground uplinks for airport text reports and FIS-B weather radar.",
                      "https://github.com/mutability/dump978"),
                .init("vdlm2dec", "Aircraft Data Inbox",
                      "Decodes VDL Mode 2 traffic. Skywave builds an I/Q-input variant for both RTL-SDR and SDRplay, so the native receiver stream can share spectrum and gain telemetry with Receiver Desk.",
                      "https://github.com/f00b4r0/vdlm2dec"),
                .init("libacars", "Aircraft Data Inbox",
                      "Interprets supported aviation message payloads from the VDL Mode 2 decoder.",
                      "https://github.com/szpajder/libacars"),
                .init("acarsdec", "ACARS Inbox",
                      "Receives multiple VHF ACARS channels and sends decoded aircraft messages to Skywave.",
                      "https://github.com/f00b4r0/acarsdec"),
                .init("cJSON", "ACARS Inbox",
                      "Supplies the JSON output routines used by the packaged acarsdec helper.",
                      "https://github.com/DaveGamble/cJSON"),
                .init("Pocket SDR", "GNSS Lab · SDR reception and I/Q recordings",
                      "Runs pocket_trk to acquire and track GPS, Galileo, BeiDou, and GLONASS satellite signals.",
                      "https://github.com/tomojitakasu/PocketSDR")
            ])
        ]
        #if !SKYWAVE_WITHOUT_ATSC
        groups.append(Self(name: "Broadcast TV", entries: [
            .init("GNU Radio", "Broadcast TV · ATSC 1.0",
                  "Its digital TV blocks turn the captured I/Q signal into an MPEG transport stream.",
                  "https://www.gnuradio.org/"),
            .init("Python", "Broadcast TV decoder runtime",
                  "Runs Skywave’s ATSC flowgraph and decoder script.", "https://www.python.org/"),
            .init("NumPy", "Broadcast TV decoder runtime",
                  "Handles sample arrays and numeric processing in Skywave’s ATSC script.", "https://numpy.org/"),
            .init("FFmpeg and FFprobe", "Broadcast TV playback and channel scan",
                  "Discover programs in the transport stream and convert the selected program for playback. Live TV uses a continuously timestamped HLS playlist with bounded segment retention for continuous native-player playback.",
                  "https://ffmpeg.org/")
        ]))
        #endif
        groups.append(Self(name: "External equipment and data", entries: [
            .init("Official HF aviation directories", "HF Aviation · Worldwide air-ground voice and VOLMET",
                  "Bundles regional frequency allocations from FCC 47 CFR 87.263, with station/network and weather schedules from the FAA AIP, ICAO NAT Doc 003, AirNav Ireland, Hong Kong CAD, CAA New Zealand and Airports Authority of India. Each listing links its own source and edition. Region markers are approximate browsing locations, not operational boundaries or propagation predictions.",
                  "https://www.faa.gov/Air_traffic/Publications/atpubs/aip_html/part1_gen_section_3.4.html"),
            .init("FAA NASR airport and frequency data", "Aviation WX · Nearby airports",
                  "Supplies airport locations, identifiers and ATIS/AWOS/ASOS channels for offline area searches. A bundled snapshot is included; Refresh downloads the current 28-day FAA APT and FRQ tables. Location searches run locally.",
                  "https://www.faa.gov/air_traffic/flight_info/aeronav/Aero_Data/NASR_Subscription/"),
            .init("Pi-Star / MMDVMHost", "Digital Voice Hotspot",
                  "Runs on the hotspot. Skywave reads its dashboard and activity status over the local network.",
                  "https://www.pistar.uk/"),
        ]))
        groups.append(Self(name: "Supporting libraries", entries: [
            .init("VOLK", "GOES Satellite Weather",
                  "Provides optimized numeric operations in the SatDump decoder runtime.", "https://www.libvolk.org/"),
            .init("miniz", "FCC Radio Listings · Nearby · Aviation WX",
                  "Extracts FCC license tables for local indexing and bounded FAA airport/frequency CSV members for the Aviation WX directory.",
                  "https://github.com/richgel999/miniz"),
            .init("SQLite", "Radio directories and saved stations",
                  "The macOS SQLite library powers offline FCC, FAA, and repeater lookups and stores pinned stations by profile.",
                  "https://sqlite.org/"),
            .init("Apple Speech", "NOAA Weather Radio · Live and saved transcripts",
                  "Uses macOS SpeechAnalyzer to caption live broadcasts and transcribe saved radio audio on the Mac.",
                  "https://developer.apple.com/documentation/speech/speechanalyzer")
        ]))
        return groups
    }()
}
