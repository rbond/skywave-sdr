import SwiftUI

struct RadioSoftwareCreditsView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var query = ""

    init(query: String = "") { _query = State(initialValue: query) }

    var body: some View {
        let groups = visibleGroups
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: studio ? 12 : 7) {
                if studio {
                    StudioToolHeading(title: "Behind the Signal", symbol: "waveform.path",
                                      subtitle: "The radio tools, decoders and libraries Skywave uses.")
                } else {
                    Label("Behind the Signal", systemImage: "waveform.path")
                        .font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text("The radio tools, decoders, and libraries Skywave uses.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    if studio { Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true) }
                    TextField("Find a tool or Skywave feature", text: $query, prompt: Text("Find a tool or Skywave feature"))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: studio ? 420 : 300)
                    if studio {
                        if !query.isEmpty {
                            Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                                .labelStyle(.iconOnly).buttonStyle(.plain)
                        }
                        Spacer(minLength: 4)
                        let count = groups.reduce(0) { $0 + $1.entries.count }
                        Text(count == 1 ? "1 project" : "\(count) projects")
                            .font(.callout.monospacedDigit()).foregroundStyle(StudioDeskColors.secondary)
                    }
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if !studio { RoundedRectangle(cornerRadius: 10).fill(.tint.opacity(0.09)) } }
            .studioToolPanel(studio, padding: 0)

            if groups.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(group.name).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                                    .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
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
        .padding(studio ? 14 : 20)
        .frame(minWidth: 540, minHeight: 470)
        .studioToolWindow()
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
            if entry.name == "Apple Core ML" || entry.name == "Apple Create ML" {
                SkywaveHelpButton(.classifier, label: "How the classifier works")
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .studioInsetBackground(studio, opacity: 0.24, radius: 8)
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
            Self(name: "Signal ID", entries: [
                .init("Signal Identification Wiki", "Signal ID, Signal Discovery and Spectrum Explorer · Library, live suggestions, offline downloads and Guided review waterfall comparisons",
                      "Community reference data, waterfall images and audio examples. Skywave combines the Signal and UNID categories and links each entry to its wiki page. Open individual media or download the collection for offline use on this Mac.",
                      "https://www.sigidwiki.com/wiki/Signal_Identification_Guide"),
                .init("HFCC", "Shortwave Guide · Signal ID · Shortwave Hunting Mode · Spectrum Explorer · Shortwave Intelligence · Morning reports · Guided review",
                      "The cached seasonal schedule provides broadcasters, transmitter sites, power, languages and airtimes. Skywave uses it for rankings, nearby carriers, upcoming broadcasts, arrivals, the gray-line map, DX suggestions and rechecking logged detections against past airtimes.",
                      "https://new.hfcc.org/data/index.phtml"),
                .init("Apple Core ML", "Signal Discovery · Training samples · Guided review, Model check and Train & compare",
                      "Runs the bundled signal family classifier on normalized waterfall measurements. Train & compare also runs a locally trained model on the same test examples. Confirmed noise and interference samples test whether the classifiers decline identification.",
                      "https://developer.apple.com/documentation/coreml"),
                .init("Apple Create ML", "Signal Discovery · Training samples · Train & compare",
                      "The developer tool trains the bundled classifier on simulated radio signals. When you choose Train & compare, the Mac app trains a separate boosted tree classifier using simulated examples and eligible waterfalls you confirmed. Training history compares runs on matching test data. Models and results stay on this Mac.",
                      "https://developer.apple.com/documentation/createml"),
                .init("Apple Accelerate", "Signal ID, Signal Discovery, Background Monitoring and Spectrum Explorer · Waterfall detection, shortwave hunting, fine spectrum, Guided review, synthetic training signals and live analysis",
                      "vDSP smooths waterfall bins for live signal detection, measures receiver and AVFoundation audio spectra, produces fine spectra and synthetic training waterfalls, compares tone sequences and scores similarities in waterfall traces extracted with Image I/O.",
                      "https://developer.apple.com/documentation/accelerate")
            ]),
            Self(name: "APRS maps and symbols", entries: [
                .init("OpenFreeMap / OpenMapTiles / OpenStreetMap", "Mac and iPhone APRS maps · Mac HD Weather/Traffic · Downloadable offline basemaps",
                      "OpenFreeMap supplies OpenMapTiles vector data derived from OpenStreetMap for explicit user-started area downloads. Each download is bounded to 3,000 tiles, 50 MB and three concurrent requests with an identifying Skywave User-Agent. Skywave stores completed areas locally and draws roads, water, land cover and place/road labels with native Swift, CoreGraphics and CoreText. Mac HD Weather/Traffic shares these downloaded areas with APRS and supports location-profile associations, supplying offline geography beneath the original received weather/traffic images. Cached map rendering does not request more tiles or change APRS inputs, histories or transmit routes. Visible attribution links OpenFreeMap, OpenMapTiles and OpenStreetMap contributors; OpenStreetMap data is under ODbL. No MapLibre runtime, external font/sprite service, API key or new radio package is bundled.",
                      "https://openfreemap.org/"),
                .init("Apple MapKit / system zlib", "Mac and iPhone APRS maps · Mac HD Weather/Traffic · Local tile display and vector-tile decompression · Radio and APRS-IS sent-beacon trail display",
                      "Native MKMapView/MKTileOverlay display locally rendered basemap tiles and existing APRS symbols/trails. Mac HD Weather/Traffic uses MapKit overlays to position broadcast weather PNGs and retained traffic tile mosaics using their received geographic bounds, with a choice of Apple's online basemap or the existing downloaded offline maps. CoreGraphics/CoreText provide Skywave's basic street-map rendering, while the operating system's zlib supports bounded gzip decompression when a saved vector tile requires it. These system facilities do not provide a radio decoder or background connection. No separate compression or map-renderer runtime is installed.",
                      "https://developer.apple.com/documentation/mapkit/mktileoverlay"),
                .init("aprs.fi APRS symbol artwork", "Mac and iPhone APRS maps and Activity lists · Full primary/alternate symbols and overlays · Symbol Reference · Radio beacon previews · APRS-IS beacon symbol selection and review · Submitted Internet beacon map markers · Automatic session reviews · Radio and APRS-IS sent-beacon history and trails",
                      "Provides the locally bundled APRS symbol sprites drawn by Heikki Hannikainen OH7LZB and contributors. Skywave displays the symbol reported with each position, independently of its RF or Internet reception badge, with an honest unavailable fallback for older reports. Activity packet rows use only their own reported symbol, while station rows use the retained position symbol. Existing fixed-station, vehicle and person radio beacon choices show the same artwork without changing RF packet encoding or radio transmit permission. APRS-IS Beacon Now reuses the artwork in its offline full-table symbol selector and explicit position review; selecting a symbol does not send a packet. The same artwork marks locally submitted Internet beacons as Submitted here, separately from actual received stations. Automatic Internet session reviews and radio/Internet sent-beacon history and trails reuse the same symbols without creating reception evidence. Radio log symbols describe packets handed to their own TNC; they do not confirm RF transmission or delivery. Primary and alternate tables, plus letter/digit overlays, work offline. Artwork is pinned to upstream revision f2286a9cd43eb6ba4501250b4c39fff111e3796c. Per-symbol licensing is mixed, including Creative Commons, public-domain, legacy artwork of unknown provenance and manufacturer logos; it is not a single MIT-licensed collection. The original copyright information and attribution are bundled and available in Symbol Reference. No decoder, radio driver or network service is added.",
                      "https://github.com/hessu/aprs-symbols"),
                .init("aprs.fi APRS symbol index", "Mac and iPhone APRS maps · Searchable Symbol Reference · Reported symbol descriptions · APRS-IS beacon symbol selection · Automatic session reviews and radio/Internet sent history",
                      "Supplies the primary/alternate symbol names used by the offline reference, accessible map labels and APRS-IS beacon symbol selector. The index is pinned to revision 68a273408fa12ea01a9fc50b8bc3e32c31f0f508 and converted from tab-separated data to a bundled JSON resource without changing symbol meanings. Reserved slots keep their original codes rather than receiving invented descriptions. The converted description data is distributed under CC BY-SA 4.0 with its source and licence links; Skywave uses native SwiftUI to display it.",
                      "https://github.com/hessu/aprs-symbol-index")
            ]),
            Self(name: "Receiver access", entries: [
                .init("Ferrite Link and KISS protocols", "Radtel Receiver Setup feature list · Radtel RT-950 Pro · Receiver Setup · Receiver Desk · Mac USB / direct Bluetooth, iPhone direct Bluetooth and paired iPhone Through Mac KISS APRS, reviewed beacons, contacts/quick messages and two-way messaging · GPS-source selection and reviewed movement beaconing · GNSS Lab USB/Bluetooth native GPS · Mac USB cable audio, WAV recording and audio spectrum/waterfall · Reviewed APRS RF setup and Link/KISS handoff · Reviewed VFO tuning and selected-VFO squelch · Direct iPhone radio state and tuning · Diagnostics & Support · Read-only packet setup summary · iPhone Radio Setup Bluetooth guide",
                      "Skywave implements Ferrite Link v1 natively in shared Swift code. Mac USB cable audio uses the standard 12 kHz mono G.711 mu-law AUDIO/AUDIO_DATA stream over the existing programming cable. A session-owned BAUD negotiation proves 230400 before enabling audio and returns to 115200 on verified Stop; uncertain negotiation closes Link. Native playback, audio FFT/waterfall and bounded WAV recording reuse Skywave infrastructure. Source metadata identifies the heard A/B/C slot or HF/broadcast source, independently of the selected tuning controls. Recordings preserve decoded samples before playback volume/mute and split at source, last-read tuning, sequence/timing gaps and quiet periods, with a manifest; frequencies are historical state, not per-sample RF proof. No audio relay, Bluetooth audio, I/Q, raw bench stream or digital-decoder path is enabled in this audio milestone. Radio menu routing remains manual. It reads firmware, verified hardware identity and A/B/C slot state through Mac USB or native Mac/iPhone Bluetooth LE. Reviewed VFO tuning is followed by independent readback. Reviewed VFO squelch uses the standard UI/MORE readback and only Menu, Back and a bounded knob delta on the verified Quick/Squelch row; temporary active-slot-only selection is read back and restored. It does not write saved-channel squelch or expose arbitrary keys/PTT. These controls work through Mac USB or Mac/iPhone Bluetooth Link, independently of optional line-command support. Paired iPhone Through Mac reuses the Mac’s selected Radtel USB/Bluetooth KISS session for maps, packets, received/sent messages, health and setup readbacks, plus single-use reviewed beacons/messages using existing Mac transmit permissions and pacing. Radio, connection, station or permission changes invalidate reviews; leaving the relay cancels further phone message retries. Paired phones can also explicitly Start/Stop a verified Mac KISS endpoint after confirming handheld routing, with receive-only defaults and separate reviewed beacon/message permissions. Start sends no RF or radio-setup commands. It never opens a second radio connection or changes KISS setup. Mac USB (115200 baud) or native Mac/iPhone Bluetooth LE KISS APRS owns its selected endpoint, receive-only by default, with the shared AX.25/APRS decoder, map, per-radio history, station tools, reception inspector, watchlist, telemetry and bulletins. Reviewed APRS setup reads the dedicated APRS record even on standard user firmware without line commands. Those builds provide read-only APRS fields here; current routing stays unknown and Link/KISS switching remains on the handheld. Only builds explicitly advertising line commands can use constrained routing replies and reviewed setup. On supported v0.9.8 records with that command capability it can apply reviewed frequency/power changes with KISS off, preserving all other record bytes except an explicitly selected native-beacon disable. On command-capable builds a separate retained Link endpoint can switch the other port between Link and KISS, followed by identity, record and routing readback. It never switches away its control Link or sends KISS Return. A lone iPhone Bluetooth KISS connection still requires the handheld to return to Link. Packet sessions stop before changes, reviews expire and uncertain results never retry or roll back. Reception and transmit permissions must be started again explicitly. KISS cannot verify current hardware identity or radio settings. The read-only packet setup summary distinguishes outgoing app station/path from radio RF settings and reuses only already-read settings from a separately verified Link for the same physical radio; unavailable modem/routing/frequency values remain unverified. A single Mac Radtel APRS Map transmit opt-in opens a writable connection for reviewed one-shot beacons and individual two-way messages; iPhone retains separate beacon/message permissions. Messages reuse contacts, quick messages, exact peer ACK matching, bounded retries and delivery status; automatic ACKs for numbered personal messages require another explicit opt-in. All KISS data frames share one writer, bounded pacing and the physical-radio control reservation. Transport submission alone is not proof of RF delivery. Failed or uncertain writes stop retries and require acknowledged radio recovery. Movement-aware position beaconing uses a separately reviewed timed or indefinite session arm and the existing KISS writer/recovery path. Native device location or, on Mac, native radio GPS from a separate already-verified Link (binary RADIO record) supplies fresh positions. Mac GNSS Lab shares an existing verified USB or Bluetooth Link to poll that same native GPS reader, showing fix status, age and the radio-reported satellite count. It does not invent NMEA, altitude, accuracy, receiver UTC or per-satellite sky/signal data. GPS observation stops independently of the shared Link and a separate KISS endpoint. Fixed/phone-injected radio positions are not promoted to native GPS; no menu or connection handoff is automatic. GPS freshness/accuracy are visible and stale fixes pause RF. Manual/saved coordinates are not live GPS. Speed, turns and displacement adjust a bounded schedule; source, station, connection or permission changes, view closure and sleep end it. iPhone sends only in the foreground and never restores an arm on reconnect/relaunch. Link and KISS are exclusive on each endpoint; the other transport can independently read state. One APRS session per physical radio shares its history and tools across USB/Bluetooth on each device. iPhone reuses the same packet session, archive, contact/message/ACK engine and single-use beacon review. Native Bluetooth notifications update and persist reception while backgrounded; transmit access/retries/ACKs reset on leaving the foreground. Live Activities display actual packet counts without fabricating tuning or a fresh hardware identity. No background restoration after process termination is enabled. Bluetooth uses the native transparent FFE0/FFE1 service without Link probes, module changes or an external adapter. Disconnect cancels queued traffic, retains ownership until OS closure is confirmed and never reconnects or falls back automatically. No saved-channel edits, arbitrary terminal access or PTT commands are sent. Link setup uses only fixed get/set commands for APRS mode, KISS port and cable Link routing; native APRS path/comment/TX delay/FX.25 are distinguished from host KISS packet fields. USB and BLE associate only after a matching valid MCU identity; KISS does not change associations. Firmware runs on the owner’s radio; no Ferrite or Console runtime is bundled. Diagnostics excludes identifiers, locations, PINs and payloads from support reports.",
                      "https://github.com/FerriteFW/ferrite"),
                .init("B.B. Link", "Shared radio identities and connections · Direct iPhone APRS, saved history/trails, messages and notifications, listening recovery, Packet Setup/presets, APRS Live Activity, GPS-source selection, reviewed beacons and reviewed movement-aware sessions · Diagnostics & Support · Reception Inspector · Station Watchlist Alerts · Telemetry and Bulletins · Read-only packet setup summary · iPhone Radio Setup Bluetooth guide",
                      "Explicitly armed movement beacons reuse the existing packet writer with foreground device-location fixes, visible age/accuracy, conservative pacing and no automatic RF-session restoration. B.B. Link KISS does not provide a native GPS stream. Island Magic's adapter firmware bridges the Kenwood Bluetooth Classic serial TNC to the BLE KISS service used by Skywave's native CoreBluetooth packet connection. The iPhone reuses Skywave’s APRS decoder, persistent station/trail history and message/acknowledgement engine, continues receiving through native Bluetooth background events, and adds single-use foreground beacon reviews. Its native ActivityKit display shows received packet/station counts without adding a radio runtime. Adapter telemetry confirms its paired radio connection. Packet Setup temporarily exits KISS and passes native TH-D74 PC commands through the bridge for identity/settings reads, reviewed VFO packet presets, read-back and recovery. Phone reviews can explicitly switch the selected band from Call or memory to VFO, retaining saved channels and backing up its underlying VFO and memory selection before changing source. This adapter is used by the iPhone only; the Mac connects directly to the Kenwood with native Bluetooth Classic. Verified tuning feeds the iPhone APRS card as a historical read. This feature provides no audio, I/Q or USB configuration snapshot support. The firmware runs on the owner's adapter; Skywave bundles no third-party Bluetooth runtime. Diagnostics & Support inspects existing connection/stream observations and runtime-file availability without opening another radio; exported reports omit device identifiers and payloads. Reception Inspector reads the recorded packet header through shared native code; it adds no radio command, transmit path or runtime. Station Watchlist Alerts observes already-decoded live packets in shared native code, with exact source callsigns, quiet intervals and opt-in local notifications; it opens no additional radio connection and sends no RF. Dedicated telemetry and bulletin sheets interpret retained packets with native code, without new queries, RF or a decoder runtime.",
                      "https://github.com/islandmagic/bb-link"),
                .init("Apple Core Bluetooth", "Mac Bluetooth · Nearby Bluetooth LE devices · GATT services and live heart rate",
                      "Skywave uses the Mac’s built-in Bluetooth framework to show signal strength, manufacturer data and service data from nearby advertisements. When you connect to a device, Skywave can read GATT characteristics and subscribe to notifications such as live heart rate. The Bluetooth window keeps these readings in memory on this Mac without logging them or sending them to Skywave Remote.",
                      "https://developer.apple.com/documentation/corebluetooth"),
                .init("Apple IOBluetooth", "Receiver Desk, Receiver Setup, Local APRS Map and GNSS Lab GPS · direct Kenwood Bluetooth · Diagnostics & Support · Reception Inspector · Station Watchlist Alerts · Telemetry and Bulletins · Read-only packet setup summary",
                      "Uses macOS Bluetooth Classic SPP/RFCOMM to connect directly to an already-paired TH-D74 without B.B. Link, a generated serial port or an external driver. The paired radio's cached SPP service supplies the serial channel, with native SDP discovery when missing; asynchronous RFCOMM carries KISS packets, reviewed beacons and the shared Packet Setup/recovery commands. The Mac does not send B.B. Link hardware telemetry. Desk and Map share one app-owned connection; Receiver Setup lists paired radios and displays that connection without opening another. Shared APRS tools add persistent history, favorites/trails, reviewed messaging, local notifications, health and opt-in receive-only recovery. Paired phones can view the Mac Bluetooth session through the existing authenticated remote link without taking over the radio. USB ownership, bounded submission and sleep/quit cleanup preserve existing receiver workflows. GNSS Lab also uses the same native driver for receive-only GPS/NMEA positions and satellite reports, with exclusive radio ownership and no control or RF writes. This system framework ships with macOS; Skywave bundles no third-party Bluetooth runtime. B.B. Link remains the iPhone transport. Diagnostics & Support inspects existing connection/stream observations and runtime-file availability without opening another radio; exported reports omit device identifiers and payloads. Reception Inspector reads the recorded packet header through shared native code; it adds no radio command, transmit path or runtime. Station Watchlist Alerts observes already-decoded live packets in shared native code, with exact source callsigns, quiet intervals and opt-in local notifications; it opens no additional radio connection and sends no RF. Dedicated telemetry and bulletin sheets interpret retained packets with native code, without new queries, RF or a decoder runtime.",
                      "https://developer.apple.com/documentation/iobluetooth"),
                .init("APRS-IS and APRS2", "APRS-IS receive-only Internet feed · Mac and direct iPhone maps, history, received messages and saved feed presets · Kenwood/Radtel Mac and B.B. Link/Radtel iPhone map overlays · iPhone Through Mac viewing",
                      "The volunteer APRS Internet Service distributes station, object, weather, telemetry and message traffic. Skywave uses native Swift and Apple Network TCP connections with the fixed receive-only login, area and exact-source subscriptions, and bounded connection recovery. The default is the North American APRS2 pool at noam.aprs2.net:14580; Advanced settings can select a compatible custom host and port. Internet reception has a separate archive and records its actual input. The iPhone can independently connect without a Mac or radio, with its own saved settings, Internet history, received-message inbox and distinct suggested -IP login. Its direct feed runs in the foreground; backgrounding ends it and cancels reconnect work, and returning requires explicit Connect. The phone can instead view the Mac-owned feed through negotiated optional protocol support. Optional Kenwood/Radtel Mac overlays and direct B.B. Link/Radtel iPhone overlays combine display copies of their device's existing radio/Internet positions, retain their actual input and age, and keep radio receive counters, archives, alerts and transmit routes independent. Each radio map has its own switch; toggles do not connect or disconnect listeners or radios. Mac overlays are not included in phone radio snapshots; direct phone overlays use the phone-owned listener without a Mac. These features add no RF sender, automatic acknowledgements, position beacon, gateway or third-party runtime.",
                      "https://www.aprs-is.net/Connecting.aspx"),
                .init("APRS protocol reference", "Telemetry and Bulletins · Reception Inspector · Mac USB/Bluetooth/SDR/APRS-IS and iPhone B.B. Link/Radtel/direct APRS-IS/Through Mac",
                      "The APRS protocol reference documents TNC2 path markings and third-party encapsulation. Skywave implements its own bounded, read-only header analysis, with explicit uncertainty about direct reception and physical hop counts. APRS-IS gateway/q rules are also linked in the inspector. Chapters 13/14 also define telemetry metadata, quadratic scaling, bit sense and bulletin/announcement addresses used by the dedicated receive-only data views. This is a protocol reference, not a bundled decoder library.",
                      "https://www.aprs.org/doc/APRS101.PDF"),
                .init("rtl-sdr / librtlsdr", "Skywave Live · Studio Wide Capture · Receiver Desk Explore and modulation suggestions · Signal Discovery · Background Monitoring · Channels, Band Discovery, Overnight, Band Patrol, Listen Along and opt-in training captures · Receiver Setup SDR feature list · Shared radio identities and connections · Receiver Desk · iPhone and Skywave TV receiver selection, independent audio, spectrum and waterfall · HF Aviation · Digital Modes Activity Map · WSPR Propagation Map · Local APRS Map and inbox · Live Aircraft Map and Skywave TV Aircraft · RTL-SDR features · Diagnostics & Support · Local APRS Tools · Reception Inspector · Station Watchlist Alerts · Telemetry and Bulletins · iPhone Radio Setup capabilities guide · Mac and Skywave Remote Song Identification",
                      "Skywave Live shares the existing receiver’s spectrum and optional tuned audio without opening another USB stream. Background Monitoring tunes channels, surveys bands, plays the monitored dial in Receiver Desk and supplies optional waterfall, audio and training I/Q captures from a free RTL-SDR. Studio Wide Capture streams 2.56 MS/s for the Mac spectrum and waterfall. Skywave filters and resamples the selected channel for the listening decoder. Opens, tunes, adjusts tuner gain, and streams I/Q from RTL-SDR devices. The Mac decodes 1090 MHz ADS-B for Live Aircraft Map and sends aircraft reports to Skywave TV. The iPhone Signal Controls pane shares the Mac’s persisted Automatic/manual tuner gain, using only steps reported by the selected tuner and showing gain errors/clipping. Signal Controls also uses its tuner-type query and hardware bandwidth API for supported E4000/R820T/R828D tuners, with stream-drained updates and mode/offset constraints; iPhone controls the same physical receiver settings. Skywave’s bundled rtl-sdr 2.0.3 includes a local cancellation fix that waits for every submitted USB transfer’s completion before freeing its buffers when stopping or disconnecting a receiver. iPhone listening can keep an RTL-SDR stream while Receiver Desk uses a different physical SDR; both interfaces share a stream when selecting the same receiver. Other uses include HF Aviation USB voice/VOLMET, Digital Modes, WSPR, Aviation WX AM voice reception and the native APRS map/message decoder. HF Aviation and Local APRS Map keep separate live tuner-gain settings. GNSS Lab pipes native I/Q to Pocket SDR and reports sample-driven receiver status. Aviation data decoders also use Skywave-owned I/Q pipes, letting Receiver Desk share the existing stream’s spectrum and gain telemetry. The rtl_sdr and rtl_fm tools also feed aviation and balloon decoders. Diagnostics & Support inspects existing connection/stream observations and runtime-file availability without opening another radio; exported reports omit device identifiers and payloads. Local APRS Tools records native decoded packets in a separate persistent SDR archive and receive-only inbox, sharing export, station filters/favorites, trails/weather, requested distance/bearing and opt-in message notifications. Health reads the existing receiver stream without opening another USB connection or adding an RF transmit path. Reception Inspector reads the recorded packet header through shared native code; it adds no radio command, transmit path or runtime. Station Watchlist Alerts observes already-decoded live packets in shared native code, with exact source callsigns, quiet intervals and opt-in local notifications; it opens no additional radio connection and sends no RF. Dedicated telemetry and bulletin sheets interpret retained packets with native code, without new queries, RF or a decoder runtime.",
                      "https://github.com/osmocom/rtl-sdr"),
                .init("libusb", "Skywave Live · RTL-SDR USB access · Background Monitoring · Scheduled plans and Listen Along · iPhone Remote’s Mac receiver · Skywave TV Aircraft",
                      "Skywave Live reuses the existing RTL-SDR connection. Provides the USB transfers used by librtlsdr on the Mac, including reception controlled from iPhone Remote and ADS-B tracking requested by Skywave TV. The phone receives demodulated audio and the existing native RF spectrum for its spectrum/waterfall, without another USB stream or driver.", "https://libusb.info/"),
                .init("SDRplay Hardware API", "Skywave Live · Studio Wide Capture · Receiver Desk Explore and modulation suggestions · Signal Discovery · Background Monitoring · Channels, Band Discovery, Overnight, Band Patrol, Listen Along and opt-in training captures · Receiver Setup SDR feature list · Shared radio identities and connections · RSP2pro reception · iPhone and Skywave TV receiver selection, independent audio, spectrum and waterfall · HF Aviation · Digital Modes Activity Map · WSPR Propagation Map · Local APRS Map and inbox · GNSS Lab · Aviation WX · Live Aircraft Map and Skywave TV Aircraft · Backyard Sensors · GMRS Radio · NOAA Weather Radio · Diagnostics & Support · Local APRS Tools · Reception Inspector · Station Watchlist Alerts · Telemetry and Bulletins · iPhone Radio Setup capabilities guide · Mac and Skywave Remote Song Identification",
                      "Skywave Live shares the existing receiver’s spectrum and optional tuned audio without opening another USB stream. Background Monitoring tunes channels, surveys bands, plays the monitored dial in Receiver Desk and supplies optional waterfall, audio and training I/Q captures from a free SDRplay receiver. Studio Wide Capture uses the RSP2’s signed 16-bit I/Q stream at 10 MS/s with the 8 MHz IF filter. Skywave draws both Mac plots from that stream and resamples the selected channel for listening. SDRplay’s separately installed API supplies I/Q samples and controls tuning, gain, and antenna inputs. The iPhone Signal Controls pane shares the Mac’s persisted LNA, automatic IF and 20–59 dB manual IF gain-reduction settings, with frequency/input-aware LNA limits and overload/error status. Receiver Desk and iPhone Signal Controls also expose the RSP2/RSP2pro combined MW/FM hardware notch on A/B, hardware IF bandwidth and vendor-software DC/IQ corrections. RF preselection stays automatic; the notch is bypassed on Hi-Z and within the protected broadcast ranges. Fixed decoder capture profiles are preserved. The iPhone receiver picker can select an available RSP independently of the Mac desk, while existing receiver ownership checks protect active decoder sessions. HF Aviation USB voice/VOLMET, Digital Modes, WSPR, Local APRS Map and GNSS Lab use its LNA and IF gain controls. Digital Modes can retry transient SDRplay stream/service failures three times on the same reserved receiver, restoring its frequency, antenna and gain without restarting the API service or another radio. HF Aviation also supports the High-Z HF antenna input. GNSS Lab reads the active stream’s hardware overload flag. GNSS and aviation I/Q streams share their live spectrum and receiver settings with Receiver Desk without another USB connection. It also feeds Aviation WX AM voice reception and the native APRS map/message decoder. Live Aircraft Map uses its ADS-B sampling and filtering settings. Skywave TV can start 1090 MHz reception on a free SDR and display the aircraft decoded on the Mac. Diagnostics & Support inspects existing connection/stream observations and runtime-file availability without opening another radio; exported reports omit device identifiers and payloads. Local APRS Tools records native decoded packets in a separate persistent SDR archive and receive-only inbox, sharing export, station filters/favorites, trails/weather, requested distance/bearing and opt-in message notifications. Health reads the existing receiver stream without opening another USB connection or adding an RF transmit path. Reception Inspector reads the recorded packet header through shared native code; it adds no radio command, transmit path or runtime. Station Watchlist Alerts observes already-decoded live packets in shared native code, with exact source callsigns, quiet intervals and opt-in local notifications; it opens no additional radio connection and sends no RF. Dedicated telemetry and bulletin sheets interpret retained packets with native code, without new queries, RF or a decoder runtime.",
                      "https://sdrplay.com/hardware-api/"),
                .init("SoapySDR and SoapyRTLSDR", "GNSS Lab · SDR reception",
                      "Provide the SoapySDR adapters included with the Pocket SDR runtime. Skywave’s current live RTL-SDR and SDRplay streams use native receiver adapters and are piped into the decoder.",
                      "https://github.com/pothosware/SoapySDR"),
                .init("TH-D74 PC command reference", "Shared radio identities and connections · Receiver Setup Kenwood detection and configuration · Receiver Desk Kenwood USB · HF Aviation Kenwood USB audio · Aviation WX Kenwood AM audio · Live Ship Map Kenwood AIS Detect · Digital Modes and WSPR Kenwood audio · NOAA Weather Radio Kenwood audio · Kenwood APRS Map · iPhone Kenwood Band B USB voice and receiver selection · iPhone Kenwood APRS start/stop and reviewed KISS beacons · Mac/iPhone Bluetooth Packet Setup/presets and verified tuning · Kenwood Setup · Beacon Radio GPS · GPS-source selection and reviewed movement beaconing · GNSS Lab Kenwood source · Local APRS Tools · Read-only packet setup summary · iPhone Radio Setup Bluetooth guide",
                      "Documents commands used by Skywave’s native TH-D74 receiver, setup and GPS adapters. Receiver Setup reuses verified settings reads and manual configuration; device detection uses native macOS metadata without opening the radio. Receiver Desk controls Band B VFO tuning, mode, AF output and squelch, then restores temporary settings. HF Aviation, Digital Modes and WSPR use the same adapter for verified upper-sideband dial tuning and native Core Audio AF capture. NOAA Weather Radio uses the same native USB AF path in narrow FM for playback, recordings, SAME alerts and transcription. Live Ship Map uses Band B FM Detect output for one AIS channel, native 48 kHz USB capture and Skywave’s AIS decoder, then restores the original output and tuning. GPS readers likewise restore output/sentences. Beacon radio GPS remains a clearly labeled one-time import that pauses KISS; continuous movement beaconing uses native device location without taking over the NMEA session. Mac USB and direct Bluetooth, plus iPhone B.B. Link, share source/freshness and reviewed movement policy while retaining their proven writers. Through-Mac phone beacons keep per-packet review; a Mac-owned movement session is shown as a blocker rather than silently accepting another transmitter. iPhone APRS can start/stop the shared native Kenwood KISS USB service without a Mac APRS window, and uses it for station/packet views, explicitly reviewed position beacons and reviewed two-way messages with conversation/ACK status; it adds no radio runtime. The iPhone Radio tab also reuses the native Band B control/USB AF adapter for tuning and listening, restores temporary settings on Stop, and refuses to interrupt APRS or another Kenwood owner. Direct Mac Bluetooth and iPhone Packet Setup also use these commands, through native RFCOMM on Mac and B.B. Link on iPhone, for verified identity, band/frequency/speed reads and reviewed FM VFO presets, saving recovery before changes and restoring KISS afterward. The same VM, MR and read-only FO commands support reviewed Call/memory-to-VFO transitions and recovery of the underlying VFO and original selection. Through Mac conversations, Reply and reviewed messages reuse the existing USB or native Bluetooth message engine, verified sender and bounded attempts; the phone does not grant Bluetooth transmit permission or enable automatic ACKs. Broader configuration snapshots stay on Mac USB. USB audio uses native macOS Core Audio; no external control runtime is bundled. Local APRS Tools uses the shared station/history UI for persistent reception archives, CSV/TNC2 exports, favorites, filters, trails, weather, requested observer distance/bearing and received-message notifications. SDR inputs remain receive-only; USB KISS transmission continues through the existing explicitly enabled owner.",
                      "https://github.com/LA3QMA/TH-D74-Kenwood")
            ]),
            Self(name: "Song Identification", entries: [
                .init("Apple ShazamKit", "Mac and Skywave Remote Song Identification · live SDR broadcast FM, AM and HD Radio",
                      "Matches a bounded stream of already-decoded receiver audio against Shazam’s music catalog using the native Apple framework. A separate audio observer preserves playback, listening filters, decoder capture and iPhone audio streaming. Recognition uses PCM before listening volume/mute; it does not upload I/Q, use the microphone, save recordings, open another receiver or identify Replay. ShazamKit generates signatures locally; the service receives signatures rather than the original audio. Receiver, tuning, HD program and stream changes invalidate pending work. Results include available Shazam/Apple Music links. Supplied by macOS; no additional decoder or helper is bundled. Skywave Remote requests recognition on its selected Mac SDR through capability-gated typed commands. Bounded fan-out allows simultaneous Mac/phone queries without replacing another request’s audio observer; phone dismissal, background and disconnect release only that phone’s work. Shared receiver-scoped results include optional text and links, never the API key.",
                      "https://developer.apple.com/shazamkit/"),
                .init("OpenAI API", "Mac and Skywave Remote Song Identification · optional About This Song",
                      "Provides on-demand text context for a Shazam-matched song through native URLSession requests. Only the matched title and artist are sent when the user requests details; receiver audio and I/Q are not sent to OpenAI. The optional user-provided key is stored in a separate Mac Keychain item, never in preferences, logs or the remote protocol. Recognition works without it. No OpenAI SDK, model or runtime is bundled. Skywave Remote requests optional text through the paired Mac, which retains the key. API usage applies to details and explicit connection tests.",
                      "https://developers.openai.com/api/docs/guides/text")
            ]),
            Self(name: "Signal Controls", entries: [
                .init("SpeexDSP 1.2.1", "Receiver Desk Signal Controls · voice noise reduction · iPhone live audio and remote filter controls · Skywave Live dial audio",
                      "The Xiph.Org denoiser suppresses steady background noise in AM, SSB and narrow FM listening. Skywave integrates fixed 10 ms frames, bounded Low/Medium/High suppression and per-receiver settings. Noise reduction runs on the Mac before playback, iPhone streaming and optional Skywave Live streaming, with AGC, VAD gating and dereverberation disabled. It is bypassed for decoder audio taps, scans and RF measurements. The unmodified upstream preprocessor and supporting C sources are bundled under the BSD-style license, with full notices included in the app. No network service or speech model is used.",
                      "https://github.com/xiph/speexdsp"),
                .init("Apple Accelerate / vDSP", "Signal Controls · automatic and manual audio notches · audio high-pass and low-pass · Mac processing shared with iPhone and Skywave Live",
                      "Apple vDSP executes FFT analysis and standard biquad filters. Skywave supplies native persistent-tone detection/tracking, filter coefficients, depth/cutoff controls and listening-stream integration. The impulse noise blanker and existing channel FIR filters are native Skywave DSP. RF spectrum and digital-decoder paths retain original samples. Accelerate is supplied by the operating system; no additional third-party runtime is bundled.",
                      "https://developer.apple.com/documentation/accelerate/vdsp")
            ]),
            Self(name: "Broadcast and amateur digital", entries: [
                .init("Opus / Xiph.Org libopus", "Skywave Live · Broadcast FM and HD Radio stereo",
                      "The Mac uses Apple’s built-in audio converter to encode 48 kHz stereo Opus for compatible Skywave Live relays. The web player decodes the packets with libopus. Voice and shortwave use mono G.711 μ-law.",
                      "https://opus-codec.org/"),
                .init("opus-decoder", "Skywave Live · Browser playback",
                      "This MIT-licensed WebAssembly package lets the browser decode stereo Opus packets in the Skywave Live player.",
                      "https://github.com/eshaz/wasm-audio-decoders/tree/main/src/opus-decoder"),
                .init("nrsc5", "HD Radio / IBOC · Mac HD Weather/Traffic · iPhone Remote HD listening · Skywave Live HD audio · Mac and Skywave Remote Song Identification",
                      "Decodes digital FM programs, station and song metadata, and HD Radio data packets. Skywave Live can share the current program’s audio. The HD metadata and data packets stay local to the native apps. HERE image events provide original weather/traffic PNG bytes, timestamps and geographic bounds. Mac HD Weather/Traffic validates these images, retains up to 12 weather frames and the latest image for up to 64 traffic tile bounds, and displays weather overlays or traffic mosaics on a map or as received images. Transparent-image coverage describes visible pixels without inferring weather conditions. iPhone Remote can tune the main HD program and receive its demodulated audio from this existing Mac decoder; the weather/traffic viewer remains Mac-only. Mac Song Identification observes the selected HD program’s existing decoded PCM independently of playback and phone streaming.",
                      "https://github.com/theori-io/nrsc5"),
                .init("FAAD2", "HD Radio audio · iPhone Remote HD listening · Skywave Live HD audio · Mac and Skywave Remote Song Identification",
                      "A patched build of FAAD2 decodes HD Radio’s HDC audio inside the nrsc5 helper.",
                      "https://github.com/knik0/faad2"),
                .init("FFTW", "HD Radio · iPhone Remote HD listening · Skywave Live HD audio · decoder runtimes",
                      "Supplies fast Fourier transforms used in digital signal processing, including Skywave’s HD Radio decoder.",
                      "https://www.fftw.org/"),
                .init("WSJT-X", "Digital Modes Activity Map · WSPR Propagation Map · Classifier training · Background Monitoring · iPhone Digital Modes · Skywave TV Radio Globe · Skywave Live Digital Modes",
                      "Supplies jt9 for FT8, FT4, JT4, JT9, JT65, Q65, FST4, FST4W, and MSK144, and wsprd for WSPR. With training enabled, Skywave uses successful live decodes to validate matching FT8, FT4, JT9 and WSPR waterfalls. The shared Mac service also decodes FT8, FT4 and WSPR for the iPhone Digital tab and the Skywave TV Radio Globe. The owner can share those live decodes with the Skywave Live Radio Globe. Decodes recordings from SDR demodulation or the Kenwood’s native USB AF audio input.",
                      "https://wsjt.sourceforge.io/"),
                .init("Qt", "WSJT-X helper runtime · iPhone Digital Modes · Skywave TV Radio Globe · Skywave Live Digital Modes",
                      "Provides runtime libraries used by the packaged WSJT-X decoder.",
                      "https://www.qt.io/"),
                .init("Boost", "WSJT-X and satellite decoder runtimes · iPhone Digital Modes · Skywave TV Radio Globe · Skywave Live Digital Modes",
                      "Supplies C++ support libraries used by the packaged jt9 and SatDump tools.",
                      "https://www.boost.org/")
            ]),
            Self(name: "Receiver support references", entries: [
                .init("Kenwood TH-D74A/E manuals", "Receiver Setup Support · iPhone Radio Setup Support",
                      "Provides the official User Manual and Operating Tips / In-Depth Manual PDFs for offline reading. Skywave displays the original documents with Apple PDFKit and links to their Kenwood sources.",
                      "https://manuals.jvckenwood.com/download/files/B5A-1253-00_04.pdf"),
                .init("Ferrite documentation and Console", "Radtel Receiver Setup Support · iPhone Radio Setup Support",
                      "Provides the external Ferrite project website, user guide and browser Console link. Console is a separate radio client; the operator releases Skywave’s connection and chooses the cable and serial port in a supported desktop browser. No Console runtime is bundled and opening Support does not connect to the radio.",
                      "https://ferritefw.dev/")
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
                .init("SatelliteKit", "Satellite Pass Planner · Ranked passes and tonight planning · iPhone Live sky plot, Work This Pass and saved-pass widget · Mac live tracking · Skywave TV Satellite Tracker",
                      "Supplies the shared SGP4/SDP4 orbit propagation engine and approximate solar direction, including on Apple TV for ground tracks and pass forecasts. Skywave calculates observer-relative pass times, antenna bearings, downlink Doppler, Earth-shadow illumination and geometric visual-viewing opportunities on both Mac and iPhone, including offline recalculation from downloaded orbital elements. The same predictions support receive-opportunity rankings, site-local evening planning, live antenna/tuning dashboards, rehearsal and iPhone foreground spoken/haptic cues. Saved predicted times also feed native one-hour pass reminders on Mac and iPhone and the iPhone Home Screen saved-pass widget. The widget reads a local display snapshot rather than propagating or downloading orbits. MIT-licensed sources are pinned locally; no radio is controlled by the planner.",
                      "https://github.com/gavineadie/SatelliteKit"),
                .init("SatNOGS DB and AMSAT status", "Satellite Pass Planner · iPhone offline satellite catalog · Skywave TV Satellite Tracker via Mac",
                      "SatNOGS supplies orbital elements and transmitter frequencies/modes; AMSAT supplies amateur satellite identities, searchable alternate names and timestamped community operating reports. NORAD-based catalog matching includes established amateur satellites even when their SatNOGS transmitter service is Unknown. Downloaded records retain source and freshness information and do not establish reception at the observer's location.",
                      "https://db.satnogs.org/"),
                .init("Natural Earth", "Shortwave Intelligence · Satellite Pass Planner · iPhone Live Digital globe, offline ground-track maps and large Home Screen widget · Skywave TV Radio Globe and Satellite Tracker · Skywave Live offline maps and Radio Globe",
                      "Public-domain 1:110m land outlines provide offline map backgrounds in the Mac shortwave gray-line map, the planner, the iPhone Live layout’s Digital globe and the large iPhone saved-pass widget. Skywave Live uses these outlines in Aircraft, Local APRS and the Radio Globe.",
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
            .init("Airline designators", "Live Aircraft Map · Skywave TV Aircraft · Flight alerts",
                  "Skywave matches ADS-B callsigns against a local list of operating airlines and their ICAO and IATA codes. The FAA carrier table and IATA member directory are references. The lookup works offline and cannot identify every marketing codeshare.",
                  "https://www.iata.org/en/about/members/airline-list/"),
            .init("Official HF aviation directories", "HF Aviation · Spectrum Explorer · Worldwide air-ground voice and VOLMET",
                  "Bundles regional frequency allocations from FCC 47 CFR 87.263, with station/network and weather schedules from the FAA AIP, ICAO NAT Doc 003, AirNav Ireland, Hong Kong CAD, CAA New Zealand and Airports Authority of India. Each listing links its own source and edition. Region markers are approximate browsing locations, not operational boundaries or propagation predictions.",
                  "https://www.faa.gov/Air_traffic/Publications/atpubs/aip_html/part1_gen_section_3.4.html"),
            .init("HearHam", "Nearby Repeaters · Spectrum Explorer",
                  "The local repeater cache supplies nearby FM callsigns and frequencies for comparisons with detected signals.",
                  "https://hearham.com/repeaters"),
            .init("FAA NASR airport and frequency data", "Aviation WX · Nearby airports · Spectrum Explorer · Skywave Live map landmarks",
                  "Supplies airport locations, identifiers and ATIS/AWOS/ASOS channels for offline area searches. Skywave Live uses bundled airport coordinates as map landmarks. A bundled snapshot is included; Refresh downloads the current 28-day FAA APT and FRQ tables. Location searches run locally.",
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
            .init("SQLite", "Radio directories, Spectrum Explorer and saved stations",
                  "The macOS SQLite library powers offline FCC, FAA, and repeater lookups and stores pinned stations by profile.",
                  "https://sqlite.org/"),
            .init("Apple Speech", "NOAA Weather Radio · Live and saved transcripts",
                  "Uses macOS SpeechAnalyzer to caption live broadcasts and transcribe saved radio audio on the Mac.",
                  "https://developer.apple.com/documentation/speech/speechanalyzer")
        ]))
        return groups
    }()
}
