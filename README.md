# Skywave SDR

Native macOS receiver preview for Apple silicon. Open `SkywaveSDR.xcodeproj` in Xcode, choose the SkywaveSDR scheme and My Mac, then Run.

Project checkpoints and bookmarked future features are in [PROGRESS.md](PROGRESS.md).

## Current preview

Receiver displays keep high-rate graph and signal updates separate from navigation, maps and inboxes. Digital Modes retains its display timer across receiver-status updates, and Receiver Desk's RF waterfall caches colored history rows instead of rebuilding thousands of drawing commands for each frame. Busy receiver status, frequency, gain and overload readouts continue updating through the owning stream. A three-radio standalone burn-in passed 45 minutes; an earlier Xcode-launched MapKit render-queue hang remains under investigation, so this is not a claim that every intermittent hang is resolved.

**Channel Lists → HF Aviation** opens a worldwide HF voice and VOLMET directory: 15 regions, 279 listings, a clickable region-marker map, service/network/search filters and per-channel **Tune** buttons. Browsing never tunes. Each listing distinguishes regional allocations from named station listings, links its official source/edition, and shows published hours or UTC broadcast slots where verified. The bundled frequency snapshot and original schematic world overview work offline. The overview stays fixed while browsing; markers are approximate locations, not operational boundaries or reception predictions. The initial sources were checked on November 20, 2026; older source editions are shown explicitly and the directory does not claim live frequency availability.

Choose an SDR or **Kenwood USB audio**. Tune selects upper sideband automatically. SDR gain is saved per radio under this feature, separate from APRS, Digital Modes, WSPR and Receiver Desk; SDRplay includes LNA, IF gain and High-Z input support below 30 MHz. The Kenwood uses Band B USB AF and restores temporary radio settings on Stop. An HF-capable receiver and antenna are required; the RTL-SDR Blog V4 supports this frequency range. Busy radios stay with their owning windows, and an explicit confirmation protects ordinary desk playback when it must be interrupted. Stop/window close releases only this feature's session. Receiver Desk mirrors HF frequency, receive state, signal plots and an **Open HF Aviation** button. The HF window shows RF I/Q plots for an SDR and a correctly labeled 0–24 kHz audio plot for Kenwood AF. No new decoder package or Windows runtime is added.

Kenwood live audio sessions retry missing or invalid read-only output/frequency/mode/VFO monitor replies up to three checks. A single missed reply no longer ends a healthy audio session. Persistent control loss still stops and restores the radio, and a valid changed frequency, modulation, VFO or output mode is acted on immediately. Diagnostics name the owning feature and failed command without recording raw replies or packets; support-file records include the process ID. Simulated checks can set an absolute `SKYWAVE_TEST_LOG_DIRECTORY` to keep their events separate from the installed app's log.

- RTL-SDR discovery and direct USB reception using the libraries in the app bundle.
- Frequency entry in MHz, automatic gain, 2.048 MS/s acquisition.
- Windowed 1024-point complex FFT, relative dBFS spectrum and scrolling waterfall.
- The receiver adapters share the same audio and spectrum processing. Stereo broadcast FM audio is implemented with 48 kHz two-channel playback, pilot lock, automatic mono fallback, Force Mono, 75 µs de-emphasis, volume and mute. NOAA narrowband FM, aviation AM, amateur FM, and amateur upper sideband are available.

Close other SDR applications before pressing Start. The development build bundles the USB and HD libraries. It targets the current Apple silicon test Mac. See the dependency notes before distributing it.

Spectrum bins show relative digital levels. The listening receiver determines the tuning range. USB reception uses continuously queued asynchronous reads. Retuning cancels and drains transfers before restarting.

## Getting started

**Receiver Setup** lists USB receivers, suggests FM candidates from a quick sweep on the selected receiver, and offers an offline demo with synthetic audio. **Local Listening Guide** brings together scan hits, nearby FCC license candidates, and radio presets. **Scan My Pins** can optionally record activity to **Transmission Inbox**, where clips can be played or exported as WAV files.

The **USB receiver** picker in Receiver Setup can inspect either SDR or the Kenwood while other windows are receiving. Selecting a receiver shows its own status without changing any active tuner assignment. Sweep and Listen actions select the inspected SDR only when the active SDR sessions permit it.

Receiver Desk's **Listening receiver** pickers can also view either SDR or the Kenwood during concurrent reception. The selected radio's activity, status and frequency appear in the desk and both status bars. Busy receiver assignments remain intact; the owning window manages tuning. An idle SDR can be selected for normal desk tuning once the SDR sessions are free.

Receiver discovery retains radios owned by active Skywave sessions, including SDRplay while GNSS Lab captures raw I/Q. Refreshing a feature's receiver list cannot move that assignment to the other SDR or prevent APRS from using the free RTL-SDR.

### SDRplay RSP2pro preview

Install the [SDRplay Hardware API 3.15 for macOS](https://sdrplay.com/download/hardware-api-macos/) before building and running. Xcode uses the installed SDK headers when available. Skywave loads the separately installed SDRplay runtime when the radio is detected. In **Receiver Setup**, choose the RSP2pro and select Antenna A, Antenna B, or High-Z for frequencies up to 30 MHz. Use A or B for VHF and UHF reception, including **Find FM Stations** and **HD Radio / IBOC**.

With both receivers connected, use the **Receiver** picker in scan, radio channel, and live decoder windows. **Auto** prefers a compatible spare receiver. The window shows which radio it is using and asks before taking over a receiver that is playing in Receiver Desk. **Scan My Pins** can record on the spare receiver, and a channel opened on the spare receiver has its own mute and volume controls.

Independent reception windows can run together on separate receivers, including Digital Modes on SDRplay with Live Aircraft Map on RTL-SDR. Starting or stopping one leaves the other running. Receiver selection checks the radio's tuning range and whether it is already assigned to another service.

**Digital Modes SDRplay recovery:** transient USB/sample-stream, hardware or API-service failures trigger up to three reconnect attempts, with 2-, 5- and 10-second waits. The retry budget applies to the entire Start Listening session, including repeated interruptions after a successful reconnect. Recovery holds the same receiver reservation, waits for its old connection to close, and restores the selected frequency, antenna and this feature’s latest gain settings. It never switches to another radio or restarts the shared SDRplay service. Stop or closing Digital Modes cancels recovery. Permanent setup/version errors stop immediately; exhausted retries show **Stopped · Error** with the failure and manual restart instructions.

Digital Modes shows **Starting**, **Receiving**, **Reconnecting** or **Stopped · Error**. While it owns the radio, Receiver Desk mirrors its phase; after terminal failure the reservation is released and Digital Modes retains the error. The live spectrum/waterfall clear during an interruption; previous decodes remain as history. Recovery discards partial audio/UTC slots, queued spectrum frames and old in-flight decode results, then waits for a new complete UTC slot. Five seconds without fresh signal frames also triggers recovery. Other receivers and their owning windows keep running independently. Support logs retain numeric SDRplay failure codes rather than collapsing all driver failures into an unspecified error. An unresponsive driver service or persistent USB problem can still require manual attention after retries finish.

**Receiver Setup includes the Kenwood:** choose the TH-D74 in the USB receiver picker. Serial and audio detection are shown separately, together with cached battery and the current Skywave owner (Receiver Desk, APRS/KISS, GNSS, digital audio, GPS read or settings). Discovery reads metadata only and never opens serial/audio, changes routing or requests microphone access. **Read Settings** verifies the model/firmware and caches battery; **Configure Radio…** reuses the existing manual read/preview/apply flow. Stop any active Kenwood owner before reading or applying from Setup. Feature buttons open the appropriate window without changing its source or stopping its sessions. SDR FM setup remains available when an SDR is selected.

**Kenwood USB audio in Digital Modes and WSPR:** select **Kenwood USB audio** as the source, then choose the TH-D74 serial port and its **ADC stream IN** audio input. Set Menu 980 to **COM + AF/IF Output** and allow Skywave audio-input access in macOS if prompted. Start temporarily selects Band B, VFO, USB modulation, AF output, single-band reception and open squelch; read-back must verify the requested dial before capture begins. Stop restores the tuning, VFO/memory selection, modulation, squelch, output, band and TNC settings changed by that session. Stop another Kenwood APRS, GNSS or Receiver Desk session first; a busy USB port is reported without taking over that session. Both SDRs remain available to other windows.

The Kenwood supplies 48 kHz mono AF audio, which Skywave filters before feeding the existing 12 kHz UTC-slot captures and WSJT-X decoders. Mac playback volume, mute and replay do not affect decoder input. Capture skips the initial partial slot. Loss of audio or an unexpected radio retune stops this input instead of labeling decodes with an unverified dial. This input uses AF audio, not IF-to-I/Q conversion. Receiver Desk shows its owning window, Starting/Receiving/Stopping state, verified dial and battery, with a button to open the window; its own Kenwood tuning and playback controls remain unavailable until cleanup finishes. The desk keeps its usual spectrum, waterfall and Signal Controls layout, displaying the active digital session’s USB AF spectrum without opening another capture or control connection. Only active banners are included, grouped at the top with the selected receiver first. Automated checks use simulated radio/audio inputs, including audio-loss and busy-port cleanup, plus WSJT-X sample recordings passed through the new filter/capture and real FT8/WSPR helpers. Live Kenwood digital-mode decoding still needs an on-air reception check.

**Signal Controls** in Receiver Desk shows the selected radio's gain controls. **Digital Modes Activity Map** and **WSPR Propagation Map** also expose receiver-specific controls: RTL-SDR automatic/manual tuner gain, or SDRplay LNA state and automatic/manual IF gain. Each map saves gain settings per receiver, separately from Receiver Desk and from the other map. SDRplay LNA state 0 gives maximum gain; higher states reduce gain. Live indicators report I/Q clipping or RF overload.

**Channel Lists → Broadcast TV** offers ATSC 1.0 preview and continuous playback with a wideband USB receiver such as the RSP2pro. Choose a physical RF channel and antenna input, then select **Watch Live** or use **Capture & Play** to discover program numbers. **Decoder Folder** accepts an environment containing Python with GNU Radio, FFmpeg, and FFprobe. The development build detects the project-local runtime under `.build/broadcast-tv/bootstrap/runtime` when present.

**Watch Live** plays a single [HLS](https://ffmpeg.org/ffmpeg-formats.html#hls-2) stream through the native player. FFmpeg preserves one continuous audio/video timeline; AVPlayer follows the rolling playlist instead of opening a new MP4 player item every two seconds. Playback begins after a small buffer fills. **Go Live** returns near the current broadcast after pausing or seeking. The playlist keeps a bounded window of media, and retired files are cleaned up by the encoder. Streaming uses an ephemeral, loopback-only native transport serving only the current session’s media. Stop and window close detach the player, close that transport, stop the decoder and restore the selected receiver. Other SDR sessions retain their assignments.

Offline continuous-playback checks use a generated MPEG transport recording and the packaged FFmpeg, with muted audio and no radio connection:

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc -O -parse-as-library -swift-version 6 -module-cache-path .build/module-cache SkywaveSDR/BroadcastTVLiveStream.swift SkywaveSDR/BroadcastTVStreamServer.swift SkywaveSDR/BroadcastTVLivePlayback.swift SkywaveSDR/BroadcastTVPlayerView.swift SkywaveSDR/SkywaveLog.swift Tests/BroadcastTVLiveCheck/main.swift -o .build/tv-live-check
.build/tv-live-check /path/to/ffmpeg /path/to/recording.ts
```

The checks cover media serving, byte ranges, file and URL isolation, one live player item across segment boundaries, decoded frames, pause/Go Live and cleanup. Omit both arguments to run transport-only checks. `--retention /path/to/ffmpeg /path/to/recording.ts` runs the muxer faster than real time to check the rolling playlist and bounded file retention.

TV video uses a native macOS `AVPlayerView` hosted inside SwiftUI. This directly links the AVKit player framework and avoids the SwiftUI `VideoPlayer` superclass-metadata abort observed on macOS 27.2.1 when the first playable segment arrives. Receiver locking and transport decoding can succeed before this UI is created. The player check creates the view, swaps players, removes/recreates it, and can play two saved MP4 segments with audio muted, without opening a receiver:

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc -O -parse-as-library -module-cache-path .build/module-cache SkywaveSDR/BroadcastTVPlayerView.swift Tests/BroadcastTVPlayerCheck/main.swift -o .build/tv-player-check
.build/tv-player-check /path/to/first.mp4 /path/to/second.mp4
```

**Channel Lists → Amateur Radio** offers U.S. FM simplex calling presets at 146.520 and 446.000 MHz, plus the 14.300 MHz Maritime Mobile Service Net in upper sideband. Each preset has its own antenna guide. The maritime preset supports 25 Hz fine tuning.

**Positioning → Live Aircraft Map** tracks local 1090 MHz ADS-B broadcasts on its selected receiver. Using a spare receiver leaves Receiver Desk and other reception on a separate radio running. If tracking takes over Receiver Desk's radio, stopping restores its previous tuning. Select an aircraft on the map or in the list for received position, altitude, and motion details when available. The bundled FAA index adds tail number, make, model, and year for matching U.S. aircraft. Open Flight Tracker opens FlightAware in your browser when a callsign or tail number is available.

**Activity Calendar** builds from the time **Scan My Pins** actually spends observing each channel. Quiet and unmonitored hours are distinct. Select an hour to inspect the readings and open any matching Transmission Inbox clips.

## Satellite weather, WSPR, and backyard sensors

- **Weather → GOES Satellite Weather** receives the 1694.100 MHz HRIT/EMWIN signal through SatDump. Use an aimed L-band dish and a filtered low-noise amplifier. The window groups decoded imagery into series with a time-lapse player and can open a folder of previously decoded images.
- **Space Weather → WSPR Propagation Map** listens in upper sideband on the selected amateur band. It decodes complete two-minute UTC slots with WSJT-X's `wsprd`, maps reported grid squares, and saves spots locally. An optional receiver grid enables path distances. Use an HF antenna for the selected band. The window also imports WSJT-X spot logs and 12 kHz WAV recordings. Its map initially frames saved stations, then keeps its position and size as new decodes arrive. Use **Fit Map** to reframe mapped stations and your receiver grid, or select a station to focus it. The results list scrolls independently of the map's display area.
- **Weather → Backyard Sensors** listens on either 433.92 or 915 MHz with the RTL-SDR or RSP2pro and displays supported sensors by model and radio ID. Select the frequency on the sensor label or in its manual. With the RSP2pro, choose the connected antenna input. Skywave sends its samples to `rtl_433` through a local pipe. A demo and JSON Lines import are available without a receiver.

Each live mode reserves its receiver until you stop it or close its window. Backyard Sensors and GOES can use either spare receiver while Receiver Desk plays through the other. The three decoder helpers run as separate programs. This Mac's development build can use the project-local copies in `.build`. The windows also let you choose a compatible helper from an existing installation. [SatDump releases](https://github.com/SatDump/SatDump/releases) · [WSJT-X releases](https://github.com/WSJTX/wsjtx/releases) · [rtl_433 releases](https://github.com/merbanan/rtl_433/releases)

Backyard Sensors marks live readings **Stale** after ten minutes without a new packet while listening on that frequency. Stopping reception marks those readings **Stopped**; imported and sample readings keep their own labels. Temperature charts retain a visible range even for a single reading.

## Marine reception

All three marine windows include antenna guidance.

- **Channel Lists → Marine VHF** offers U.S. voice presets, including Channel 16 for distress, safety, and calling, and 22A (1022) for Coast Guard liaison. The activity monitor alternates between the ship/simplex and duplex coast groups. Each group has a waterfall. Click a channel to stop the monitor and listen. [U.S. Coast Guard channel plan](https://navcen.uscg.gov/us-vhf-channel-information)
- **Positioning → Live Ship Map** decodes both AIS channels, 161.975 and 162.025 MHz, from one capture with either SDR. **Kenwood TH-D74 · USB Detect** is an experimental single-channel alternative: select AIS A or B. Skywave temporarily uses Band B FM with Menu 102 Detect output, captures raw 48 kHz mono without the voice filter, and shares its native CRC-checked AIS vessel parser. Stop restores the original output, tuning, mode, squelch, band and TNC settings. The handheld speaker may emit data noise. Synthetic decoder and control tests do not replace an on-air compatibility check. The Kenwood uses no SDR allocation and introduces no third-party decoder or Windows runtime. Click a vessel to see its trail and broadcast details. Names, callsigns, and destinations appear when the vessel transmits them. [U.S. Coast Guard AIS FAQ](https://navcen.uscg.gov/ais-frequently-asked-questions)
- **Weather → Marine Warning Inbox** receives 518 kHz NAVTEX warnings and forecasts, stores completed messages locally, and offers station and category filters. Use a receive loop that covers 518 kHz or a suitable wire antenna. Wait for the local broadcast window, or try the sample and text import. [U.S. Coast Guard NAVTEX broadcast schedule](https://www.navcen.uscg.gov/navtex-maritime-safety-broadcasts)

AIS and NAVTEX are decoded in Skywave. Either mode temporarily takes the tuner and restores the previous station when stopped.

## More signals to explore

- **Weather → Weather Balloon Tracker** plots a received Vaisala RS41 sounding and graphs altitude, temperature, and humidity. Enter the local sonde frequency from 400.15 to 406 MHz. The descent projection extends recent motion to the elevation you enter. [NWS radiosondes](https://www.weather.gov/upperair/factsheet)
- **Weather → Cockpit Weather** reads 978 MHz FAA ground uplinks, displays METAR, SPECI, and TAF reports, and renders supported regional and national NEXRAD blocks. The window includes sample weather and a dump978 log importer. Ground reception depends on line of sight to a FIS-B transmitter. [FAA FIS-B](https://www.faa.gov/air_traffic/publications/atpubs/aim_html/chap4_section_5.html)
- **Weather → Shortwave Weather Fax** decodes IOC 576, 120-line-per-minute NOAA charts, shows them as they arrive, and saves completed charts as PNGs. Select a station and carrier. Scheduled capture requires an open window, an awake Mac, and a free tuner. [NOAA schedules](https://ocean.weather.gov/fax_schedules.php)
- **Positioning → Local APRS Map** decodes 1200-baud AX.25 packets on 144.390 MHz with an SDR, or reads decoded packets from a Kenwood handheld or USB KISS TNC. It plots supported position reports and objects and shows weather readings and relay paths. USB packet reception does not reserve either SDR. [APRS protocol reference](https://www.aprs.org/doc/APRS101.PDF)
- **Positioning → Aircraft Data Inbox** stores VDL Mode 2 messages from four U.S. channels near 137 MHz. Select a message to see any matching FAA registry entry and recently heard ADS-B callsign.
- **Positioning → GNSS Lab** tracks GPS, Galileo, and BeiDou with either the RTL-SDR or RSP2pro. Live GLONASS reception uses the RSP2pro. The lab displays a sky plot, signal strengths, and a computed fix. Use an antenna rated for the selected band with a clear sky view. For a compatible active antenna, enable **Power active antenna** with an RTL-SDR Blog V4 or an RSP2pro on Antenna B. The window can also decode signed I/Q recordings or open NMEA logs. **Kenwood USB GPS** is an additional live source for the TH-D74’s already-decoded fixes and NMEA satellite reports; it requires no SDR or Pocket SDR decoder.

GNSS Lab shows **SDRplay Gain** controls above the receiver setup section: LNA state, automatic IF gain and manual IF gain reduction (20–59 dB). Controls work while listening and save per receiver separately from Receiver Desk, Digital Modes, WSPR and APRS. Higher LNA states and greater IF gain reduction reduce gain. The hardware RF overload reading comes from the GNSS connection, not a previous desk session. Receiver Desk’s GNSS activity banner and selected-receiver status bars show **Starting** until samples flow, then green **Receiving**, even before satellites or a fix are decoded. The banner retains its frequency and **Open GNSS Lab** button. Stopping removes the activity after cleanup. Imported logs, recordings and examples never claim a live SDR reservation.

For SDR reception in **Local APRS Map**, tuner controls appear below the source picker. RTL-SDR uses its supported tuner-gain steps; SDRplay uses LNA and IF gain controls. Settings save per physical receiver under an APRS-specific preference and apply only to its assigned tuner, including during reception. **I/Q clipping** for RTL-SDR estimates unsigned 8-bit sample saturation (at least 1% of sampled values at the format limits); it is distinct from SDRplay’s hardware RF overload flag. Overload can coexist with a working stream and successful packets. The indicator identifies input quality, not whether a USB device is connected. These changes do not automatically lower gain or change the clipping threshold. KISS/Kenwood packet sources do not show or change SDR gain controls.

APRS and weather fax decode inside Skywave. The development build also finds project-local helpers under `.build/tools/balloon`, `.build/tools/aviation-data`, and `.build/tools/gps-lab/runtime`. These helpers stay separate from the app bundle. With the RSP2pro, Skywave feeds GOES, RS41, UAT and VDL Mode 2 samples to their decoders through local pipes. Aircraft Data Inbox uses `vdlm2dec-iq` for that input. Build it with `sh Tools/AviationData/build-vdl-iq.sh VDLM2DEC_SOURCE LIBACARS_PREFIX OUTPUT_DIRECTORY` using vdlm2dec 2.3 source and a libacars installation. Put the helper in the decoder folder or `.build/tools/aviation-data/bin` for the development build.

**Positioning → ACARS Inbox** receives VHF ACARS downlinks with the RTL-SDR or RSP2pro. It monitors seven channels together by default and can tune individual channels from the picker. To prepare the helper for Xcode and both installer editions, check out [acarsdec at `4f0e554`](https://github.com/f00b4r0/acarsdec/tree/4f0e5541240f930bc3b5d206e8a4033391120a5d) and [cJSON v1.7.19](https://github.com/DaveGamble/cJSON/tree/v1.7.19), then run `sh Tools/AviationData/build-acars.sh ACARSDEC_SOURCE CJSON_SOURCE .build/tools/acars`. The installer bundles the executable, source archives, and license notices.

## Radio news and software credits

**Emcom → Emergency Frequencies**, directly above FCC and Radio News, provides searchable offline tables for emergency and service frequencies, ham and listening frequencies, and HF bands. Use **Add Entry** in any tab to create a frequency, or **Edit** beside an entry to update its frequency and usage or delete it. Changes are saved locally in `~/Library/Application Support/Skywave SDR/Emcom/frequencies.json` and persist across restarts. The reference includes historical and location-specific entries and is not a verified current emergency channel plan.

At the bottom of Receiver Desk, **FCC and Radio News** opens two independent news windows. **FCC Daily Digest** shows the FCC’s EDOCS Recent Releases RSS feed and links to the dated Daily Digest archive. **ARRL News** uses ARRL’s own news RSS feed. Both windows refresh when opened and keep the last successful headlines available for offline reading.

**Software Credits → Behind the Signal** shows the radio packages used by Skywave and the features that rely on them. Maintain the inventory in [RadioSoftwareCreditsView.swift](SkywaveSDR/RadioSoftwareCreditsView.swift) when adding, replacing, or removing a package or a feature that uses one.

## Build

The existing Xcode project now has two shared schemes: **SkywaveSDR** for the Mac and **SkywaveRemote** for iPhone/iPad (iOS 17 or later). The iOS target shares the remote protocol and native audio buffer/player with the Mac; receiver drivers and decoder runtimes stay in the Mac target.

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveSDR -configuration Debug -derivedDataPath .build/Xcode build CODE_SIGNING_ALLOWED=NO
```

Build output stays in `.build/Xcode`. The existing Package.swift builds the earlier command-line hardware probe only.

Build both Apple Silicon installer editions with `Tools/package_skywave.sh --both 0.6.0 53`. This uses the staged decoder runtimes described in the script and writes the with-ATSC and without-ATSC DMGs to `.build/releases`. The packaged app and installation notes record the source commit, version, and build number. Packages target macOS 27.2 and use a local ad-hoc signature. Both editions include the iPhone remote service and bundled FT8/FT4/WSPR helpers; package checks verify the digital helper paths and run the bundled `jt9` without development library-path overrides. Installation notes include the receiving Mac's pairing, network and Kenwood setup.

## iPhone companion

1. Build and run the **SkywaveSDR** scheme on the Mac. In Receiver Desk’s **Workspace** sidebar, open **iPhone Remote** and enable **Enable iPhone Remote**. Remote access starts off each time Skywave launches.
2. Select **SkywaveRemote** in the same Xcode project. In **Signing & Capabilities**, choose your Apple development team. Select your connected iPhone as the run destination and run the app. Device signing is intentionally left for your own Apple account.
3. Keep both devices on the same local network. Allow Local Network access on each device and incoming connections on the Mac if prompted. Use the iPhone’s **top-right connection button** to select the Mac (older builds use the Connect tab). On the Mac choose **Show pairing key**, then enter or paste that key on the phone. The phone remembers it in Keychain; leave the key field blank on subsequent connections.
4. Use **Radio → Receiver** to choose an available RTL-SDR, SDRplay or Kenwood USB receiver, tune frequency/mode, and start reception. See [IPHONE_RECEIVERS.md](IPHONE_RECEIVERS.md) for independent phone/Mac listening and phone-name status labels. Enable **Live Audio** to listen through the iPhone speaker or AirPods. The iPhone’s volume is independent of Mac volume/mute. **Stop Selected Receiver** stops that receiver; turning off Live Audio or disconnecting the phone leaves Mac reception running.

Receiver selection uses the Mac’s tuning validation and receiver ownership checks. The phone and Receiver Desk can listen to different SDRs simultaneously, or share one physical stream and its tuning. The picker also supports the native Kenwood Band B USB AF path when that radio is free; APRS and other Kenwood owners remain protected. It cannot take over a listening SDR owned by a scan or another decoder. Select the SDR and antenna on the Mac; a separate spare receiver’s activity continues. HD tuning selects the main program. Live audio is mono PCM at 48 kHz, or 44.1 kHz for HD Radio. Keep Skywave running and the Mac awake. Live Audio continues while the iPhone is locked or another app is open. If audio is off, the phone disconnects in the background and uses its saved key when reopened. Audio interruptions may require enabling Live Audio again.

Bonjour discovery and TLS-PSK over TCP use Apple’s Network and Security frameworks ([PSK API](https://developer.apple.com/documentation/security/sec_protocol_options_add_pre_shared_key(_:_:_:))). Each Mac has a random 128-bit pairing key saved in Keychain. Sharing it authorizes a phone; **Reset Pairing Key** disconnects all phones and invalidates their saved keys. Keys never travel in discovery or application messages. Frames, queued audio, connection counts and handshake times are bounded. No account or cloud service is involved. Bluetooth transport is not included. Background Radio audio is supported from iPhone build 8. The APRS tab shares the Mac’s existing Kenwood USB APRS/KISS session and supports reviewed single beacons; Kenwood setup stays on the Mac; the Radio tab can tune and listen to native Band B USB audio when the Kenwood is free.

Build the iOS simulator app without signing:

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveRemote -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/iPhone build CODE_SIGNING_ALLOWED=NO
```

Run local transport checks without an SDR, playing audio, or storing pairing keys:

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc -parse-as-library -module-cache-path .build/module-cache Shared/*.swift SkywaveSDR/AudioBuffer.swift Tests/RemoteCheck/main.swift -o .build/remote-check
.build/remote-check
```

The checks cover actual encrypted loopback connections, correct/wrong pairing keys, tuning/stop/audio messages, fragmented TCP frames, invalid/oversized frames, PCM conversion and disconnect cleanup. ScanCheck’s `--iphone-audio` uses a simulated SDR to verify independent remote/decoder taps, remote playback while the Mac is muted, suppression during scans, detaching the remote without stopping decoder capture, and receiver cleanup. Pairing and live listening have also been confirmed on a physical iPhone; AirPods route changes still require a device check.

The **Spectrum** tab shows the phone’s selected SDR’s RF spectrum and a 32-second waterfall. Tap either display to tune in the current mode. Frequency axes include the receiver’s tuner offset; levels are relative dBFS, not calibrated power. The Mac reuses its existing FFT and sends at most 512 quantized bins, up to five times per second, only while this tab is visible. Decoder ownership, stop, retuning and a stale connection clear the display. Older Mac/phone versions can still pair and listen; the spectrum feature is negotiated at connection time, and an older Mac is identified in the phone’s Spectrum tab.

Remote audio encoding and encrypted transport now run on dedicated worker queues. A bounded FIFO preserves blocks across brief UI stalls instead of discarding a block while the UI is busy. Phone playback receives audio independently of SwiftUI and uses a 350 ms startup/jitter buffer with a two-second capacity; this adds about 200 ms of buffering compared with the original 48 kHz player. The Radio tab shows buffer depth, gap and overrun counters while listening. Tests include a deliberate 350 ms main-thread stall over real TLS and 60 seconds of repeated 200 ms delivery jitter at both 48 and 44.1 kHz. After updating both apps to the build 3 changes, the owner confirmed smooth playback on the physical iPhone.

### iPhone Kenwood APRS and beacons

See [IPHONE_APRS.md](IPHONE_APRS.md) for setup and the beacon workflow. The APRS tab shows a station map, last-heard positions/weather, the latest 60 packets and a received-message filter. It shares Local APRS Map’s existing TH-D74 USB connection, including normal Kenwood APRS output or KISS reception, without opening a second serial port or assigning an SDR. The session owns the USB connection, inbox and beacon controller, so the Mac APRS window can be closed while USB reception continues. Each USB connection starts a fresh phone history; stopped reception is labeled and the last history stays visible. Mac sample packets, SDR APRS and generic KISS TNC sessions are excluded.

After one-time Mac KISS/port setup, the phone can **Start Kenwood APRS** and **Stop Kenwood APRS**. Startup defaults to receive-only; **Enable reviewed beacons** explicitly opts that connection into TX without sending a packet or enabling automatic acknowledgements. Repeated Start does not reopen the port or upgrade transmit access. Port ownership, setup/GPS and shutdown are checked. Stop ends the shared APRS USB session, pending messages and schedules without touching SDRs. Beacons require a transmit-enabled KISS connection and valid Mac callsign/path. The phone accepts a manually entered position or one foreground iPhone location fix. Review the exact packet returned by the Mac, then choose **Transmit Beacon Once** within 60 seconds. The reviewed packet and USB sender are fixed; settings/source/connection changes, setup, sleep, disconnect, replay and cross-phone confirmations invalidate the approval. The Mac enforces a 10-second interval between phone attempts and never retries a beacon automatically. A successful result means the frame reached the TNC, not that another station heard RF. Automatic beaconing and outgoing messages remain on the Mac. Phone GPS describes the phone’s position; review whether it is appropriate for the transmitting station.

Separate APRS view and service-control capabilities preserve pairing/audio and APRS views with older app versions. Bounded snapshots are sent at most twice a second while the APRS tab is visible, with a three-second refresh to recover from transport backpressure. The existing Mac decoder/history and audio worker queues are reused. Tests cover snapshot framing, bounded data, coordinates, approval expiry/replacement/peer ownership/replay, plus the actual Mac relay with a fake USB connection (receive-only gate, exact KISS preview, messages/retained positions, traffic during review, one write, changed settings and stopped USB rejection). No physical RF transmission is performed by the checks.

### iPhone Digital Modes

See [IPHONE_DIGITAL.md](IPHONE_DIGITAL.md) for build 7's FT8, FT4 and WSPR reception. Connection settings move to the top-right button on every tab, freeing the bottom tab for **Digital**. Choose a free compatible SDR, mode and band, then browse its audio spectrum, waterfall, heard stations and grid map on one scrolling screen. Decoding runs in the shared Mac service and continues across tab/window changes. Phone-owned reception stops on disconnect; without live Radio audio, entering the background disconnects the phone; occupied Radio/Mac/decoder receivers are protected. Existing Radio audio and Kenwood APRS keep their independent allocations. An active Digital session can be observed by other phones and the Mac window.

Live Radio audio continues when the iPhone locks or switches apps in build **0.1.0 (8)**. The existing TLS connection and selected receiver stay active while audio plays; hidden spectrum, waterfall and APRS updates pause until foreground return. With audio off, the app disconnects in the background and reconnects to the saved Mac when reopened. Kenwood APRS continues on the Mac independently. Network loss, Mac sleep, audio interruptions or force-quitting can still stop playback. This iPhone-only update works with Mac **0.6.0 (53)** and needs no replacement Mac installer. See [IPHONE_RECEIVERS.md](IPHONE_RECEIVERS.md#locked-iphone-and-background-listening).

Build **0.1.0 (10)** adds a custom **Radio Live Activity** for Dynamic Island and the Lock Screen. It shows the receiver, frequency, mode and Mac while Live Audio plays, with a phone-audio Pause button and a tap back to Radio. Connection settings include an opt-out. Unchanged status refreshes are throttled; expired data is marked outdated. This uses Apple ActivityKit/WidgetKit in an embedded iOS-only extension and needs no Mac update. See [IPHONE_LIVE_ACTIVITY.md](IPHONE_LIVE_ACTIVITY.md) for behavior and device-validation limits.

iPhone build **0.1.0 (11)** adds MHz/GHz units to the compact island frequency. Units sit beside the number when space allows and below longer readouts on narrow islands.

### TestFlight internal distribution

See [TESTFLIGHT_SETUP.md](TESTFLIGHT_SETUP.md) for the brief walkthrough from the initial companion app to working private TestFlight distribution.

The iPhone companion can also be installed through Apple’s TestFlight app using the paid Developer Program team. This installation does not require Developer Mode. The App Store Connect record is **Skywave Remote**, bundle ID `com.skywave.sdr.remote`, [Apple ID 6838005560](https://appstoreconnect.apple.com/apps/6838005560). The **Personal Testing** internal group is for the owner’s account. It automatically receives new eligible builds. Each TestFlight build is available for 90 days; upload a newer build before the current one expires.

Use the **SkywaveRemote** scheme and **Product → Archive** in Xcode. In Organizer choose **Distribute App → TestFlight Internal Only**. This distribution restriction prevents that uploaded build from being used for external testing or App Store release. Creating the App Store Connect record also creates an unused App Store version page; it does not submit the app for review.

For command-line uploads, increment the iOS target’s `CURRENT_PROJECT_VERSION` for each upload. The first TestFlight package is version 0.1.0, build 2. Archive with the paid team selected and then upload with the checked-in internal-only options:

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveRemote -configuration Release -destination 'generic/platform=iOS' -archivePath .build/TestFlight/SkywaveRemote.xcarchive archive
python3 Tests/LiveActivityCheck/verify-archive.py .build/TestFlight/SkywaveRemote.xcarchive
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -exportArchive -archivePath .build/TestFlight/SkywaveRemote.xcarchive -exportPath .build/TestFlight/Upload -exportOptionsPlist Tools/TestFlight/ExportOptions.plist -allowProvisioningUpdates
```

`Tools/TestFlight/ExportOptions.plist` pins `testFlightInternalTestingOnly` to true. It uses automatic distribution signing, includes symbols, and keeps the project’s explicit build number. The iOS icon uses the original opaque square Skywave master, which is required for Apple distribution. The iOS encryption declaration covers only the system-provided TLS and Keychain APIs; no cryptographic runtime is bundled.

## Kenwood receiver in Receiver Desk

Receiver Desk identifies RTL-SDR and SDRplay power with a neutral plug icon and **USB power** label beside the selected SDR and in its activity banners, including external decoder banners such as ACARS. This describes the SDR's power source separately from its colored receive status. The Kenwood retains its own battery indicator; its USB data/audio connection is not labeled as USB power.

The Kenwood battery indicator appears beside its Receiver Desk picker, in its APRS/KISS activity banner, beside the USB radio selection in Local APRS Map and GNSS Lab, and in Kenwood Setup. A battery outline with **?** means no valid reading is available. Native read-only **BL** queries report coarse low/green/full/charging states; no numeric percentage is inferred. Settings reads, verified applies and GPS reads share device-specific in-memory readings. Receiver Desk refreshes about every 30 seconds through its existing control connection. Other locations and stopped sessions show **Last read**, with the state and read time in a tooltip. Unsupported or invalid replies show unknown without preventing reception. Selecting a radio or displaying a cached indicator sends no queries and never interrupts KISS. Battery telemetry is excluded from settings-preview equality so a changing battery cannot block an otherwise valid Apply.

Choose **Kenwood TH-D74** in the main window’s normal **Listening receiver** picker, alongside the SDRs. The same choices are available beside the volume control in both the SDR and Kenwood layouts. Receiver Desk keeps its navigation sidebar, profiles, pins, tuning area, status bars and Signal Controls pane. In **Signal Controls**, select its USB serial port and **ADC stream IN** (JVC KENWOOD) audio input, then **Start**. Menu 980 must be COM + AF/IF Output. On first connection, grant macOS audio-input permission to Skywave; it captures only the specifically selected Kenwood USB input, never the default microphone. The normal Mac audio output is used for listening without changing system audio-device defaults.

Receiver Desk uses Band B in single-band AF mode. It reads the current frequency and mode before listening and does not retune until **Tune**, a supported preset or a pin is selected. Use **Use VFO** if the radio is on a memory/call channel. Saved memories are not programmed. Supported tuning modes are FM, NFM, AM, USB, LSB, CW, reverse CW and wide FM, within the radio’s accepted 0.1–524 MHz range. Controls include step tuning, native squelch levels, Mac playback volume/mute and up to 60 seconds of audio replay. The spectrum/waterfall is **USB audio, 0–24 kHz**, not an RF spectrum; the handheld performs demodulation. Signal Controls adapts to the selected receiver: SDR gain/LNA/filter controls for the SDRs, and USB audio, native squelch, VFO and tuning-step controls for the Kenwood. The full navigation sidebar remains available with every receiver.

Supported pins can start stopped Kenwood reception using the configured USB inputs. Stop restores the original settings. For nearby airport weather broadcasts, use the separate **Weather → Aviation WX** window described below.

The Kenwood **Mode** picker is available before Start. Editing the displayed frequency or mode makes Start tune that selection; without edits, Start keeps the radio’s existing tuning. During live reception, selecting AM, FM or another supported mode applies it immediately at the radio’s current frequency. If the radio is on a memory/call channel, the mode change first switches to VFO at that same frequency, leaving saved memories intact; Stop restores the original frequency source. Frequency edits still use **Tune** and require VFO. When NOAA, Digital Modes or WSPR owns the Kenwood, Receiver Desk displays that session’s mode read-only; stop reception in the owning window to change it here.

Stop APRS or GNSS Lab listening on this Kenwood first. Receiver Desk exclusively owns its serial connection and temporarily turns its TNC off. **Stop** restores the tuning/VFO source, mode, squelch, AF/IF selection, band/display selection and TNC settings changed by the session before releasing USB. A failed read-back or audio start also attempts restoration. Other SDR features keep their existing receiver assignments. Selecting an SDR in the same receiver picker waits for Kenwood cleanup; selecting the Kenwood closes only free SDR desk playback through the existing lifecycle, so service-owned SDRs keep running. Source selection does not replace the Receiver Desk view or reset its profiles, pins or pane preference.

This is USB AF receive audio and radio control. IF processing, an RF panadapter and using the Kenwood as a Digital Modes/WSPR input are separate features. No TX/PTT or RF packet command is used by this receiver adapter. Audio recording to files is not added by this source.

Run receiver/control/audio lifecycle tests with:

```
swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache SkywaveSDR/APRSDecoder.swift SkywaveSDR/AISDecoder.swift SkywaveSDR/APRSMessaging.swift SkywaveSDR/SerialPacketPort.swift SkywaveSDR/KenwoodControl.swift SkywaveSDR/KenwoodGPS.swift SkywaveSDR/KenwoodUSBAudio.swift SkywaveSDR/KenwoodDeskModel.swift SkywaveSDR/AudioBuffer.swift SkywaveSDR/RadioAudio.swift SkywaveSDR/SkywaveLog.swift Tests/Support/KenwoodRadio.swift Tests/Support/KenwoodDeskAudio.swift Tests/KenwoodDeskCheck/main.swift -o .build/kenwood-desk-check
.build/kenwood-desk-check
```

The tests use simulated serial/audio inputs and do not play sound. The ScanCheck target also includes `Tests/ScanCheck/KenwoodDigitalChecks.swift` and `Tests/ScanCheck/SDRplayRecoveryChecks.swift`. `--sdrplay-recovery` checks bounded retry/restart/cancellation, preserved device settings and peer ownership, stale audio/result rejection and actual acquisition error propagation; `--independent-receivers` runs the receiver combination matrix. For Kenwood, `--kenwood-digital` checks the AF bridge, UTC captures, NOAA SAME/WAV processing, receiver statuses, audio-loss cleanup and simultaneous SDR use. `--review-regressions` checks independent external decoder reservations and sample-driven receive status. `--kenwood-audio-fixtures <FT8.wav> <WSPR.wav> <jt9> <wsprd>` runs sample recordings through the USB AF path and actual decoder helpers. `--live-read` additionally checks a connected radio and restores its original settings without retuning. The separately bundled `--live-audio` probe requires audio permission, counts samples only from the selected Kenwood device and restores radio controls; it does not play or save audio.

Selecting Kenwood in Receiver Desk also reflects its active APRS output or KISS connection: the top and bottom status bars and right panel show Connected/Connecting, packet counts and the owning feature. **Open APRS Map** returns to that connection. Packet reception does not provide USB audio or an audio spectrum; tuning and audio controls stay unavailable until the owning session stops. A cached radio frequency is explicitly marked **Last read**, and an unknown frequency stays unknown. Kenwood GNSS/settings activity is also shown without opening another USB session.

Normal app Quit waits for active Kenwood serial sessions to finish restoring their temporary settings before exiting. If restoration has not finished after 20 seconds, Quit is cancelled and the app stays open. This does not protect against Force Quit, a disconnected cable, or power loss.

External decoder windows reserve receivers separately, so compatible helpers such as ACARS and Backyard Sensors can run on different SDRs at the same time. Each window updates and releases only its own reservation. Receiver Desk reports **Starting** until actual samples arrive, then **Receiving**.

## Kenwood GPS in GNSS Lab

In **Positioning → GNSS Lab**, choose **Source → Kenwood USB GPS**, select the TH-D74 USB port, and select **Start Listening**. Enable the radio’s GPS (Menu 400), use COM + AF/IF Output (980), and route GPS to USB (981). This uses the handheld’s internal GPS receiver rather than either SDR and does not require Pocket SDR. GPS fixes, UTC and GGA metadata appear as reported; GSV/GSA reports supply the sky plot, satellite strength and used markers when available. Missing reports stay empty. RF spectrum, Doppler, closing speed and raw navigation subframes remain SDR-only features. Fixes expire if the live input stops updating or reports loss of fix.

Stop Local APRS Map listening on this Kenwood before starting GNSS Lab: both features share its exclusive USB serial connection. GNSS Lab briefly exits KISS and holds the command/GPS interface while streaming, so KISS reception is paused until **Stop** restores the original TNC mode. GPS PC-output and sentence changes are temporary and restored on Stop, window close or a handled error/cancellation before the port is released. An APRS-mode radio is not unnecessarily reset. No tuning, packet or PTT writes are sent. Both SDRs remain available for other work. After stopping, reconnect APRS listening separately if desired.

The Beacon page’s **Use Radio GPS** remains a separate one-time position import. GNSS Lab does not change beacon coordinates or Skywave’s global location. With Skywave’s Kenwood sessions stopped, the GPS test checker’s `--live-gnss` option runs a ten-second stream check and restores settings without logging coordinates.

## Kenwood / USB APRS input

SDR activity banners use the same status-dot presentation for both RTL-SDR and SDRplay: **Starting** until receive data is available, **Receiving** during continuous reception, or **Scanning** during sweeps. These indicators describe sample reception, independently of decoded packets or messages. USB APRS retains **Connected** for its open serial connection.

ACARS uses the external-decoder activity banner. For either SDR family it shows **Receiving** once the first sample block reaches the decoder, even with zero decoded messages. Its frequency readout shows the selected ACARS channel or the main-channel range/count, with the full channel list in a tooltip, rather than the offset capture-center frequency. **Open ACARS Inbox** returns to its window. Aviation startup and stop/cleanup update the banner without changing receiver assignments; piped VDL/Cockpit Weather inputs use the same sample notification, while direct helper-owned inputs show **Listening** until decoder output establishes reception.

SDR activity banners show their tuned frequency for both the main and secondary receivers. USB APRS shows the TH-D74 data-band frequency only after a successful existing settings/GPS read or verified apply, labeled **Last read** with its band and read time in the tooltip. It is historical, not monitored live; packets and reconnects do not refresh the timestamp. Without a read-back it shows **Frequency not read**, never an assumed 144.390 MHz. Read-backs are kept only in memory and tied to the selected USB device identity. No extra radio queries or KISS interruptions are introduced for the banner.

Receiver Desk shows an independent APRS activity banner for a running Kenwood APRS or USB KISS session, alongside any active SDR features. It identifies the USB receiver and input mode and shows connection/reconnect status and packet count, including during quiet reception. **Open APRS Map** returns to that session. Stopping, closing the map or exhausting reconnect attempts removes the banner without changing either SDR assignment. SDR activity summaries explicitly name the receiver assigned to that feature.

In **Positioning → Local APRS Map**, select **Kenwood APRS output** or **KISS TNC (USB)** under **Source**, choose the USB serial port, and select **Start Listening**. **Refresh Ports** discovers newly connected devices and prefers a connected Kenwood. The source, port identity and baud rate are remembered. Kenwood APRS output is receive-only. KISS also defaults to receive-only and can explicitly enable packet transmission before connecting. Starting packet reception sends no tuning or mode-change commands; the separate **Kenwood Setup** panel changes radio settings when requested. Skywave uses macOS serial/IOKit APIs directly and needs no additional radio package. SDR selection and allocation are unchanged, so Digital Modes, aircraft and other SDR features can continue on their assigned receivers.

The map's right pane follows the selected source. **SDR receiver** and **Kenwood APRS output** show **Packets** and a receive-only **Messages** inbox, with an optional callsign filter. They hide the composer, Reply, digipeater/transmit settings and Beacon tab. **KISS TNC** adds the message composer and **Beacon** tab, with connection requirements and any blocking validation errors shown beside the controls. Switching from Beacon to a receive-only source immediately selects Packets.

| Feature | Kenwood APRS output | KISS TNC | SDR receiver |
| --- | --- | --- | --- |
| Packet list and supported positions/weather | Yes | Yes | Yes |
| Message inbox and bulletin/ACK display | Yes | Yes | Yes |
| Send messages, retries and recipient acknowledgement tracking | No | Yes, with transmit enabled | No |
| Automatic acknowledgements to your station callsign | Radio-managed | Skywave-managed, when enabled | No |
| Manual position beacon from Skywave | No | Yes, with transmit enabled | No |
| Automatic position beacons at a chosen interval | No | Yes, with transmit enabled and Start Auto Beacon | No |

**Messages:** the shared inbox keeps up to 500 received/sent records under `~/Library/Application Support/Skywave SDR/APRS/messages.json`. It deduplicates repeated receptions, shows bulletins and acknowledgements, and can filter to the configured callsign plus ALL/CQ/QST groups. Reply fills the recipient field; it does not transmit. The parser recognizes third-party messages and reply-ACK identifiers. Source and destination must match an outbox entry before an ACK/rejection changes its state; late acknowledgements can update a previously cancelled/timed-out entry.

To send, choose **KISS TNC**, enter **My station callsign / SSID** and a digipeater path in **Messages** or **Beacon** (blank means direct), select **Enable KISS transmit**, and start listening with the radio already in KISS mode. Station identity/path are locked while a transmit-enabled connection runs. **Send Message** accepts up to 67 printable ASCII characters and uses up to four attempts with 30/60/120-second waits; **Cancel retries** stops future attempts. **Auto-ack messages to my callsign** only acknowledges numbered personal messages, never bulletins, groups, queries or telemetry. Duplicate ACK transmissions are spaced at least 30 seconds apart. A packet handed to the TNC is not proof of over-the-air delivery; the inbox distinguishes that handoff from a recipient acknowledgement. Closing/disconnecting cancels outstanding transmissions, and pending messages are never resumed on relaunch.

Digipeater paths use concrete AX.25 addresses such as `WIDE2-1`, separated by commas. `New-N` is a routing-scheme name, not an address to enter. Invalid entries are identified as digipeater-path errors before connecting, and the beacon button shows whether it is waiting for corrected fields or an open KISS connection.

**Beacon:** enter decimal-degree latitude/longitude, symbol and an optional 43-character comment. Review the packet preview and select **Send Beacon Once** for one report. For repeated reports, choose **Every … min** (1–1440 whole minutes; initially 10) and select **Start Auto Beacon**. This sends the reviewed position immediately, then repeats after each interval, with the next handoff time and count shown. Fields are locked until **Stop Auto Beacon**; GPS is not refreshed automatically. Coordinates can be entered manually or copied from the connected TH-D74 with **Use Radio GPS** before starting. KISS uses port 0 for outgoing packets, and the radio still controls clear-channel access.

Automatic beaconing requires **KISS TNC with transmit enabled** and its own explicit Start; enabling KISS transmit alone never starts a schedule. It continues across Packets/Messages/Beacon tab changes and shows a Stop control above those tabs’ content. Stopping reception, closing the APRS window, changing source/port/station/path, disabling transmit, opening radio setup or reading GPS, a USB disconnect or send failure, or Mac sleep stops the schedule. Reconnection, wake and relaunch never rearm it. Only the preferred interval is remembered. Reports use the reviewed position snapshot until stopped, never overlap, and skip intervals more than 30 seconds overdue instead of sending a catch-up burst. Both SDRs remain available independently. Packets already handed to the TNC remain under the radio’s control.

**Use Radio GPS (Beacon page):** with a TH-D74 USB port selected, this reads one current position and fills the beacon latitude/longitude. It never sends a beacon; the fields remain editable and **Send Beacon Once** remains a separate action. The reader accepts checksummed RMC/GGA receiver fixes with recent UTC timestamps and ignores invalid/stale positions and APRS waypoints. If no fix arrives, existing coordinates remain unchanged. Enable the radio’s internal GPS (Menu **400**) and select **981 → USB**. A clear view of the sky may be needed. Skywave temporarily enables GPS PC output and an RMC sentence if necessary, then restores those settings and the original TNC mode on success, no-fix or failure. Unsupported settings produce instructions instead of guessed commands.

GPS reading briefly pauses only the Kenwood packet connection because GPS output is suspended in KISS. Pending Skywave transmissions are cancelled; an existing packet session reconnects in its original mode with the user's existing transmit opt-in, without replaying queued packets. GPS reading does not change tuning, packet speed, beacon control or either SDR session. This is a snapshot for the Beacon page, not continuous tracking or a change to Skywave’s global location.

Packets still waiting in Skywave's serial queue expire after 30 seconds. Message retries also have an elapsed-time deadline, so a Mac sleep or long stall cannot cause old messages or beacons to be transmitted much later. Packets already handed to the TNC remain under the radio's control.

TH-D74 settings (see the [Kenwood manual](https://www.kenwood.com/usa/Support/pdf/TH-D74A_D74E.pdf), chapters 12, 14, 15 and 17):

- For either input, Menu **980 → COM + AF/IF Output**. Select the APRS data band and tune it to **144.390 MHz** for local North American APRS.
- For **Kenwood APRS output**, enable APRS mode, set **982 → USB** and **580 → Raw Packets**.
- For **KISS TNC (USB)**, set **983 → USB**, set data speed to **1200 bps**, and press **F + LIST** until **KISS 12** appears. Normal GPS/APRS PC output is suspended while KISS is active. Other USB KISS devices must already be in KISS mode.
- Leave the serial baud selection at **9600** for the TH-D74 USB interface. Other TNCs should use their configured serial baud rate; this is distinct from the over-the-air packet speed.

**Guided Kenwood configuration:** selecting **Kenwood APRS output** or **KISS TNC** with a TH-D74 USB port opens the matching configuration panel and reads the radio automatically. Selecting a TH-D74 port after choosing a USB source does the same. **Configure radio for APRS/KISS…** reopens this flow later. The preview proposes the selected TNC mode, the existing data band, 1200 bps, 144.390 MHz and FM for North American APRS. Selecting a source or opening the preview never applies the proposed settings; review **Changes to apply** and select **Apply to Radio**. If the data band is on a different memory-channel frequency, select VFO on the handheld and read again. Guided apply is blocked if the firmware did not report the required fields. Other USB TNCs are not configured automatically.

**Manual Kenwood Setup:** **Kenwood Setup…** and the guided panel’s **Adjust Manually** button retain full access to TNC Off/APRS/KISS, data band A/B, packet speed, data-band squelch and VFO frequency where the firmware reports support. Squelch ranges from **0 — Open** to **5** and is read separately for each band; switching data bands loads that band’s current value. Raise it just enough to silence background noise if KISS stays in STA waiting to transmit. Higher settings can exclude weak packets. Squelch changes require **Apply to Radio**, are read back before restoring KISS, and work with an existing memory channel without editing its frequency. An unavailable/invalid squelch reading disables that control. Guided APRS/KISS configuration preserves the radio’s current squelch. After guided setup, manual changes are preserved until you explicitly choose another guided configuration. Manual setup requires **Read Current Settings** before editing. A fresh snapshot must match the last read before any changes are made. Settings are checked by read-back; failures attempt to restore the original settings and leave reception stopped with an explanation. Frequency edits require the selected band already to be in VFO mode; memory channels are not programmed. Enabling packet mode selects FM where supported, and entering APRS sets the radio’s beacon control to Manual before enabling APRS. Setup sends no packet, PTT or beacon command. USB routing menus 580/980/982/983 remain manual prerequisites.

Setup pauses only the Kenwood serial connection, waits for its port to close, and cancels pending Skywave transmissions. If it was listening, reception resumes in the selected mode with **Enable KISS transmit** off. TNC Off leaves reception stopped. Other SDR sessions continue. The adapter implements the [TH-D74 PC command reference](https://github.com/LA3QMA/TH-D74-Kenwood) natively; it briefly exits and restores KISS to access PC commands, and checks that KISS is routed back to USB.

Reopening setup while already in KISS waits for the radio’s command parser to settle, drains old packet bytes and retries identification if the first query is lost during the transition. Busy replies have a bounded retry and are not mistaken for KISS silence. A radio that does not respond is reported separately from a radio that identifies as an unsupported model.

Run simulated control, read-back, rollback, cancellation and setup-model checks with:

```
swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache SkywaveSDR/APRSDecoder.swift SkywaveSDR/AISDecoder.swift SkywaveSDR/APRSMessaging.swift SkywaveSDR/SerialPacketPort.swift SkywaveSDR/KenwoodControl.swift SkywaveSDR/KenwoodGPS.swift SkywaveSDR/KenwoodSetupModel.swift SkywaveSDR/SkywaveLog.swift Tests/Support/KenwoodRadio.swift Tests/KenwoodControlCheck/main.swift -o .build/kenwood-control-check
.build/kenwood-control-check
```

Run the Beacon GPS parser, temporary-output restoration and cancellation checks with:

```
swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache SkywaveSDR/APRSDecoder.swift SkywaveSDR/AISDecoder.swift SkywaveSDR/APRSMessaging.swift SkywaveSDR/SerialPacketPort.swift SkywaveSDR/KenwoodControl.swift SkywaveSDR/KenwoodGPS.swift SkywaveSDR/SkywaveLog.swift Tests/Support/KenwoodRadio.swift Tests/KenwoodGPSCheck/main.swift -o .build/kenwood-gps-check
.build/kenwood-gps-check
```

Its optional `--live-gps` requires a connected TH-D74 with Skywave packet reception stopped. It temporarily configures GPS output and restores the original settings; it does not send a packet or log coordinates.

The control checker’s optional `--live-read` only queries a connected TH-D74 with packet reception stopped and TNC Off; it does not exit KISS or write settings. With the handheld already in KISS and Skywave packet reception stopped, `--live-kiss-read` performs three reads, briefly leaving and restoring KISS each time, and checks that the reported settings are unchanged. It sends no tuning, packet-speed, beacon-control, packet or PTT writes. Simulated apply checks do not establish compatibility with every radio firmware.

Quiet RF does not cause a reconnect. An actual serial error closes the connection and retries the same device identity up to five times, two seconds apart. Devices with a USB serial number can be found again even if their port path changes; devices without one must return to the same USB location. The map retains received stations across reconnects, and the window shows connection state, packet count and last packet time. The support log records starts, stops and numeric connection errors without packet bodies, callsigns or USB serial numbers. Closing the APRS window releases its own input.

Run the packet input checks (including native pseudo-terminal transport and reconnect tests) with:

```
swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache SkywaveSDR/APRSDecoder.swift SkywaveSDR/AISDecoder.swift SkywaveSDR/APRSPacketInput.swift SkywaveSDR/APRSMessaging.swift SkywaveSDR/APRSMessageInbox.swift SkywaveSDR/APRSBeaconTransmitter.swift SkywaveSDR/SerialPacketPort.swift SkywaveSDR/APRSSerialInput.swift SkywaveSDR/SkywaveLog.swift Tests/APRSInputCheck/main.swift -o .build/aprs-input-check
.build/aprs-input-check
```

Add `--live` only when testing a connected Kenwood. It opens that radio read-only for 30 seconds and reports byte/packet counts without sending commands or opening either SDR. `--live-seconds=90` selects a longer test (up to 180 seconds); `--capture` saves at most 64 KiB of incoming data to `.build/kenwood-live-capture.bin` for local format diagnosis. Packet data is not written to the support log.

## Work constraints

Keep project files and generated outputs in this folder. Discuss system-wide installations before performing them. Do not run Homebrew cleanup. The user permits access to python_projects; avoid unrelated changes.

## RDS / RBDS

The station panel decodes the 57 kHz subcarrier from the 256 kHz FM multiplex before audio de-emphasis. It displays the 8-character Program Service name (groups 0A/0B), RadioText (2A/2B), and hexadecimal PI. Station-name segments must repeat before display. Every displayed group passes all four block checks; no error correction is attempted. RadioText waits for all segments through its terminator (or full message). Fields clear on retuning, PI changes reset assembly, and RadioText A/B changes clear the prior message. Searching status returns after 10 seconds without valid groups.

This first decoder uses multiple symbol timing hypotheses with complex differential detection. Weak signals may decode slowly or fail; non-Latin RDS characters currently display as spaces. It does not infer a callsign from PI or fetch Internet metadata. On-air decoding still needs validation on local stations.

Regression checks (from the project folder):

```
swiftc -O -module-cache-path .build/module-cache SkywaveSDR/FMDemodulator.swift SkywaveSDR/FMStereoDecoder.swift SkywaveSDR/RDSDecoder.swift SkywaveSDR/NFMDemodulator.swift SkywaveSDR/WeatherChannels.swift Tests/RDSCheck/main.swift -o .build/rds-check
.build/rds-check
```

## NOAA Weather Radio

In the sidebar, choose **Weather → NOAA Weather Radio**, then select **WX1–WX7** inside the weather window. It includes a receiver picker and a **Listen** button. **Auto** prefers a spare receiver when it can tune the channel, so Receiver Desk can keep playing. Skywave listens to one NOAA channel at a time. The conventional numbering is WX1 162.550, WX2 162.400, WX3 162.475, WX4 162.425, WX5 162.450, WX6 162.500, and WX7 162.525 MHz. [NWS channel information](https://www.weather.gov/mqt/nwrpg_basic_info)

Choose **Source → Kenwood USB audio** to receive through the handheld instead. Select its USB serial port and **ADC stream IN** audio input, with Menu 980 set to COM + AF/IF Output. Skywave temporarily selects Band B AF reception in NFM on the chosen WX frequency, plays the USB audio, and feeds the same recording, SAME alert and transcription features. Both SDRs remain available. The Kenwood must be free of other Skywave APRS, KISS, GNSS or receiver sessions; Stop restores the settings changed by the session before releasing USB. Changing WX channels waits for restoration before starting the new channel. This uses the existing native Kenwood audio/control adapter and adds no Windows compatibility runtime. On-air NOAA compatibility still requires a live reception check.

While listening, turn on **Live Transcript** to read the broadcast as it plays. The newest words may change as Apple Speech gets more context. Transcription runs on the Mac on macOS 26 or later and may download the English speech model on first use.

Open **Alerts** to see decoded SAME warnings and tests while listening, including when the audio is muted. Enter six-digit SAME area codes to filter the history, or leave the field blank for all areas. **Mac Notifications** and **Record Alerts** act on matching active warnings. Automatic recordings appear under **Recordings** and Skywave transcribes them on macOS 26 or later. Monitoring runs while the NOAA window is open and listening.

Choose **Record**, then **Stop & Save** to save a mono WAV under `~/Library/Application Support/Skywave SDR/Weather Radio`. If live captions were enabled during the recording, Skywave automatically transcribes the saved clip from start to finish and saves the text alongside the WAV. If the speech engine is busy with live captions, the recording transcript can finish after you turn captions off. Select a saved recording to play it, reveal it in Finder, or transcribe it manually. SDR NOAA mode uses a 16 kHz RF channel filter, 32 kHz narrowband FM discriminator, and a 3.2 kHz voice filter. Kenwood NOAA uses the handheld’s demodulator and a 3.2 kHz filter on its 48 kHz USB AF audio.

## HD Radio / IBOC (FM)

Choose **HD Radio / IBOC** in Mode, tune a local HD-equipped FM station, and start reception. The HD panel shows digital acquisition/lock, available HD programs, station name, artist/title where transmitted, signal-quality measurements and decoded audio counters. The Program picker selects HD1 or discovered supplemental services. Acquisition can take several seconds. This mode is digital-only; automatic analog/digital blending, artwork and AM IBOC are not implemented.

Skywave feeds the nrsc5 decoder 1,488,375 IQ samples/s. The RTL-SDR captures at that rate. The RSP2pro captures at twice that rate and decimates by two through the SDRplay API. Digital PCM plays at 44.1 kHz through a stereo queue with a 500 ms prebuffer and 3-second capacity to absorb decoder bursts. Returning to analog restores 2.048 MS/s reception and 48 kHz audio. Spectrum span updates with the active receiver rate. Program changes flush old audio; retuning/mode changes drain USB, replace the decoder and rebuild playback at the appropriate rate.

See [local dependency/build details](Vendor/HD-DEPENDENCIES.md). The sample-broadcast test decoded KUT, HD1/HD2 and metadata. A live RSP2pro test on 94.9 MHz with Antenna B decoded BULL HD1 and HD2.

## Aviation WX

Choose **Weather → Aviation WX** for a dedicated nearby-airport window. **Use My Location** asks macOS for an approximate location; **Find Place** resolves a city/state or ZIP through Apple. The last search center and radius are remembered. Choose a 10–200 mile radius to see a distance-sorted table and map of all listed open airports in the area, including public, private and military airports without weather broadcasts. **Weather broadcasts only** is optional and starts off. **Include other landing sites** adds heliports, seaplane bases and other FAA facility types. Name/code/city filtering never retunes a radio. **Fit Area** returns to the chosen search radius; selecting an airport does not rescale the map.

Select an airport and one of its FAA-listed ATIS, D-ATIS, AWOS or ASOS radio broadcasts, then **Listen**. The directory lists VHF/UHF AM voice channels, including separate arrival/departure roles where provided; airports without a supported listed channel remain visible and cannot start reception. D-ATIS entries here use their AM voice broadcast, not a data-link decoder. This replaces the hard-coded 128.125 MHz sidebar preset and Local Listening Guide weather entry.

Choose **SDR receiver** with Auto, RTL-SDR or SDRplay (Antenna A/B), or **Kenwood USB audio** with the handheld's serial/audio inputs and Menu 980 set to COM + AF/IF Output. Kenwood reception temporarily tunes Band B in AM and restores changed settings on Stop. Stop any other session using that same Kenwood first; other radios stay available. Auto prefers a compatible free spare SDR and asks before interrupting desk playback. **Tune Selected** explicitly stops/restores this window's old session before tuning another airport/channel. Browsing does not tune. Stop/window close only releases Aviation WX reception. Receiver Desk shows receiving/starting status, actual frequency and **Open Aviation WX** for either source.

Airport data comes from the FAA's 28-day NASR **APT_BASE.csv** and **FRQ.csv** tables. The bundled October 29, 2026 snapshot contains 19,146 open landing facilities and is about 3.7 MB. Airport radius searches work offline; Apple map tiles and place-name lookup need their normal network services. **Refresh Airports** downloads the current FAA cycle, validates both tables, and atomically saves `~/Library/Application Support/Skywave SDR/Aviation Weather/Airports.json`. The bundled snapshot and refresh cache are JSON, loaded into memory for local searches, not SQLite. Failed refreshes retain the existing directory. The effective date is shown in the window. U.S./FAA coverage only; distance does not establish reception coverage.

`Tools/AviationWeather/main.swift` rebuilds the bundled snapshot from the FAA APT/FRQ ZIPs using the same native parser as runtime refresh. `Tests/AviationAirportCheck/main.swift` checks CSV quoting/layout, mixed dates, invalid/closed facilities, all-airport searches, missing weather, dateline distances, duplicate broadcast roles, cycle rollover and bundled data. Its optional `--archives` also compares a fresh native ZIP import against the bundled snapshot. ScanCheck includes Aviation WX in independent SDR pairs and Kenwood AM + both SDR combinations. Live reception in this new window still needs an on-air check. No new decoder package or Windows compatibility runtime is introduced.

## Broadcast FM scan window

Choose **Scan → Broadcast FM** in the sidebar. The separate window scans the US FM channel plan (88.1–107.9 MHz in 200 kHz steps), screens each tuned channel after a short settling period, and waits 3/6/12 seconds for RDS on candidates. Results include frequency, relative signal prominence, stereo pilot, RDS station name, PI and RadioText. Select a row and choose **Listen to Selected** to tune it in the main receiver.

The RTL-SDR has one tuner. Scan and listening windows share it; listening is muted while scanning and the main receiver controls are disabled. Completion, cancellation and closing the scan window restore previous tuning/mode/HD selection and whether reception was running. A receiver error ends the scan. The signal threshold is a heuristic relative to the spectrum floor, not a calibrated SNR; strong interference can appear as a candidate, and some valid stations do not broadcast RDS. Longer dwell improves metadata collection. Results are retained in memory until the next scan or app exit. The scan does not yet cover non-US channel plans or save results to disk.

Radio session coordination is tested with a simulated receiver for cancellation, restoration, RDS results and failure cleanup. Live full-band scanning remains to be verified on the antenna.

## Broadcast AM scan window

**Scan → Broadcast AM** in the sidebar opens a separate window that scans the 117 US broadcast AM channels from 540 to 1700 kHz in 10 kHz steps. The table lists frequency in kHz and estimated carrier prominence. Select a row and choose **Listen to Selected** to select Broadcast AM mode and tune it. This is analog AM: no RDS names or RadioText are inferred. A carrier can also be interference, so results remain candidates.

AM and FM scan results/progress are separate. Only one scan can run at a time; closing the inactive scan window does not stop the active scan. Both scans share restoration, scan mute, fresh-sample epochs and cancellation behavior.

Broadcast AM tunes the hardware 128 kHz above the selected station, mixes the signal back to baseband, and uses the AM envelope/voice decoder. The offset keeps the selected carrier away from the receiver's center/DC spur. Carrier screening uses an 8192-point FFT (250 Hz bins) around the selected station and compares it against nearby off-channel noise. The spectrum caption identifies the station's offset from center. This does not change aviation AM, weather or FM reception. The RTL-SDR V4's driver handles HF tuning with its built-in upconverter; direct sampling is not enabled.

The US band plan is documented in FCC 73.14 (117 channels, 540–1700 kHz): https://docs.fcc.gov/public/attachments/FCC-02-27A1.pdf . V4 HF handling: https://www.rtl-sdr.com/v4/ . Live AM scanning remains unverified on the current antenna.

## CB Radio window

Choose **Channel Lists → CB Radio** in the sidebar to open the dedicated receiver. Choose CH1–CH40 or use Listen for the selected channel (default CH19). Channel selection immediately tunes the shared receiver in CB AM mode and updates the main window. The frequency table follows 47 CFR 95.963, including the skipped frequencies and the CH23/24/25 ordering: https://www.ecfr.gov/current/title-47/section-95.963 . Mode is AM for this version; FM/USB/LSB are not offered.

Volume and mute are shared between the main and CB windows. The squelch slider is specific to CB AM. Zero disables it; higher values require stronger carrier prominence. A 3 dB hysteresis, 250 ms hang time and sample-by-sample gain ramp reduce chatter/clicks. It estimates carrier prominence rather than a calibrated RF level, so interference may open the gate. Leave squelch Off initially when checking reception. CB AM reuses the AM envelope decoder and 128 kHz offset tuning; no new hardware driver is required.

The CB window shows spectrum/waterfall, selected frequency and receive/squelch status. Opening it alone does not retune. Closing it leaves the shared receiver on its current station. During a scan, CB tuning is disabled; the scanner restores CB tuning if that was the previous mode. CB transmissions may be intermittent, so lack of voice does not establish a receiver fault. Live reception is still to be checked on the antenna.

## GMRS, FRS and MURS receiver windows

The sidebar’s **Channel Lists** section includes **GMRS**, **FRS**, and **MURS**. Each opens a dedicated channel window with channel/frequency buttons, Listen/Stop, shared volume/mute, squelch, spectrum and waterfall. Opening a window alone does not retune; choosing a channel selects the service's FM receiver mode and updates the main receiver. Scan ownership disables tuning, and scans restore the prior service/frequency afterward.

- FRS: CH1–CH22, 12.5 kHz receiver profile / 2.5 kHz deviation normalization.
- GMRS: shared CH1–CH22; narrow profile on CH8–CH14 and wider 20 kHz profile / 5 kHz deviation normalization on the others. A separate Repeater inputs section monitors the eight 467 MHz main frequencies. CH15–CH22 monitor the corresponding 462 MHz repeater outputs/simplex frequencies. Input buttons are labelled R15 IN–R22 IN rather than inventing extra official channel numbers.
- MURS: 151.820, 151.880, 151.940, 154.570 and 154.600 MHz. CH1–CH3 use the narrow receiver profile; CH4–CH5 use the wider voice profile.

All three use 48 kHz dual-mono FM playback and offset tuning. Their shared squelch setting is separate from CB's; zero is Off. There is no CTCSS/DCS filtering, so the receiver hears all traffic on the selected frequency. Live reception still needs testing with local signals.

Channel sources: https://www.ecfr.gov/current/title-47/section-95.563 ; https://www.ecfr.gov/current/title-47/section-95.1763 ; https://www.ecfr.gov/current/title-47/section-95.2763 .

## Nearby Public Safety Radio

Choose **Nearby → FCC Radio Listings**, then **Download FCC Database**. Once it’s installed, use **Use My Location** to request macOS approximate location, or enter a city/state/ZIP and choose **Find Place**. Apple geocoding resolves the place name. Choose a radius and **Search Nearby**. Frequency lookups run locally in SQLite. Skywave holds your search location in memory and downloads the same nationwide FCC archive for every location.

Choose **Nearby → Amateur Repeaters** to download or refresh the [HearHam repeater directory](https://hearham.com/repeaters). Skywave imports it into a local SQLite database in Application Support and searches it offline by location and radius. Results show listed operational repeaters up to 2 GHz, including digital modes. Select an analog FM repeater to listen on its output frequency or pin it to your current location profile.

Skywave indexes active, unexpired public-safety licenses from the FCC ULS `l_LMpriv.zip` archive. Indexed service codes are PW, GE, GF, GP, SG, SL, SY, YE, YF, YP, YW, QM and SP. The index covers geolocated fixed transmitter, base, and control records within the receiver's range. Callsigns, licensees, licensed emissions, station classes, and license dates are retained.

Results show distance to the licensed site, not predicted reception range. A license does not establish current dispatch purpose, encryption status, talkgroups or the exact live mode. Analog-only voice authorizations expose **Try Analog FM** with narrow/wider profiles chosen from emission widths. Digital/mixed, trunked and unknown entries remain listed but cannot be started from that action; use **View FCC License** for the source. The result table shows the nearest 500 matches and reports the full match count. No trunking/P25/DMR decoding is implemented by this feature.

Click **Refresh FCC Database** to download the official weekly private land-mobile archive, about 400 MiB. Skywave streams the five relevant FCC tables into a new index, checks it, and puts it into service once the build succeeds. Downloads and indexing run in the background. You can keep searching or cancel the refresh. The window shows the snapshot publication date. [FCC archive](https://data.fcc.gov/download/pub/uls/complete/l_LMpriv.zip) · [FCC file documentation](https://wireless.fcc.gov/uls/documentation/pa_intro24.pdf)

The first download is optional. The generated index lives in Skywave’s Application Support folder and is shared with the Local Listening Guide for offline searches. A failed or canceled update keeps the previous index available. Skywave reads the archive with [miniz 3.1.2](https://github.com/richgel999/miniz/releases/tag/3.1.2).

RadioReference integration was researched but not used: it requires Premium and an approved application key, and the user selected the free FCC route. macOS permission/real location and live analog candidates still need user verification. Database tests use public test coordinates and a locally generated FCC index.

## App icon

The supplied tower/contour artwork was edited to read **SKYWAVE** and added as the application icon. The original Desktop image was left unchanged. The project master is `Assets/SkywaveIcon.png`; macOS sizes are in `SkywaveSDR/Assets.xcassets/AppIcon.appiconset`. The compiled application contains `AppIcon.icns` and sets CFBundleIconFile accordingly.

## Railroad Radio

**Channel Lists → Railroad** opens a dedicated analog railroad receiver. The scrollable grid contains standard US AAR channels 007–097, 160.215–161.565 MHz at 15 kHz spacing. Each button displays both AAR number and frequency; selecting it starts narrowband FM listening through the shared receiver and synchronizes the main window. Volume/mute, voice squelch, spectrum/waterfall and scan ownership behave like the GMRS/FRS/MURS windows.

This first version covers the standard analog US channel set. Canadian low channels, newer interstitial channel plans and NXDN/digital decoding are not included. Actual railroad channel assignments vary locally. Channel-range reference: NTIA's primary railroad land-mobile spectrum study, https://its.ntia.gov/publications/details?pub=2376 .

HD Weather opens a window for over-the-air HERE weather images carried by some FM HD stations. Images show broadcast time, geographic bounds and a stale indicator; up to 12 frames are kept for the current station. Find Weather Station searches 88.1–107.9 MHz in 200 kHz steps, allowing 8 seconds for digital lock and 2 minutes for weather on each locked station. A complete search can take 15 minutes or longer. Only an actual validated weather image confirms a station. The first confirmed station is saved locally and remains tuned; Stop Search or closing the window restores previous tuning. A timeout does not establish that a station lacks weather data. Saved Weather returns to the confirmed frequency on later launches. No Internet weather source is substituted.

Receiver Desk's active-radio status view includes a read-only RF capture/dial frequency, spectrum and waterfall, plus the owning stream's reported gain, antenna, sample rate and overload information. GNSS Lab and aviation data windows share native I/Q previews with the desk; aviation uses Skywave-owned sample pipes on both receiver families. Plots never open a second USB connection, and missing telemetry is labeled unavailable. Gain displays use the owning session's confirmed settings rather than another desk receiver's preferences. Kenwood APRS/KISS remains a packet view because its serial stream has no spectrum samples; AF/Detect sessions share their existing audio FFT instead.

Normal tuning controls remain available for the free SDR assigned to Receiver Desk and for an unowned Kenwood. Phone listening can now keep its SDR stream while Receiver Desk switches to a free SDR. Existing decoder/scan engine assignments still require their ownership guards; inspecting a decoder-owned receiver does not reassign it. Viewing a receiver never moves or interrupts an active session.

The Kenwood ownership monitor rejects a second owner on the same USB port before control or capture starts, and keeps that port busy until restoration/close finishes. Ship tracking, Receiver Desk, Digital Modes, WSPR, NOAA, Aviation WX, APRS/KISS, GNSS, settings and GPS reads use the same ownership rules. Receiver pickers may still select a busy radio for read-only inspection.
