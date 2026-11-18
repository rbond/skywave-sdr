# Skywave SDR

Native macOS receiver preview for Apple silicon. Open `SkywaveSDR.xcodeproj` in Xcode, choose the SkywaveSDR scheme and My Mac, then Run.

## Current preview

- RTL-SDR discovery and direct USB reception using the libraries in the app bundle.
- Frequency entry in MHz, automatic gain, 2.048 MS/s acquisition.
- Windowed 1024-point complex FFT, relative dBFS spectrum and scrolling waterfall.
- The receiver adapters share the same audio and spectrum processing. Stereo broadcast FM audio is implemented with 48 kHz two-channel playback, pilot lock, automatic mono fallback, Force Mono, 75 µs de-emphasis, volume and mute. NOAA narrowband FM, aviation AM, amateur FM, and amateur upper sideband are available.

Close other SDR applications before pressing Start. The development build bundles the USB and HD libraries. It targets the current Apple silicon test Mac. See the dependency notes before distributing it.

Spectrum bins show relative digital levels. The listening receiver determines the tuning range. USB reception uses continuously queued asynchronous reads. Retuning cancels and drains transfers before restarting.

## Getting started

**Receiver Setup** lists USB receivers, suggests FM candidates from a quick sweep on the selected receiver, and offers an offline demo with synthetic audio. **Local Listening Guide** brings together scan hits, nearby FCC license candidates, and radio presets. **Scan My Pins** can optionally record activity to **Transmission Inbox**, where clips can be played or exported as WAV files.

### SDRplay RSP2pro preview

Install the [SDRplay Hardware API 3.15 for macOS](https://sdrplay.com/download/hardware-api-macos/) before building and running. Xcode uses the installed SDK headers when available. Skywave loads the separately installed SDRplay runtime when the radio is detected. In **Receiver Setup**, choose the RSP2pro and select Antenna A, Antenna B, or High-Z for frequencies up to 30 MHz. Use A or B for VHF and UHF reception, including **Find FM Stations** and **HD Radio / IBOC**.

With both receivers connected, use the **Receiver** picker in scan, radio channel, and live decoder windows. **Auto** prefers a compatible spare receiver. The window shows which radio it is using and asks before taking over a receiver that is playing in Receiver Desk. **Scan My Pins** can record on the spare receiver, and a channel opened on the spare receiver has its own mute and volume controls.

Independent reception windows can run together on separate receivers, including Digital Modes on SDRplay with Live Aircraft Map on RTL-SDR. Starting or stopping one leaves the other running. Receiver selection checks the radio's tuning range and whether it is already assigned to another service.

**Signal Controls** in Receiver Desk shows the selected radio's gain controls. **Digital Modes Activity Map** and **WSPR Propagation Map** also expose receiver-specific controls: RTL-SDR automatic/manual tuner gain, or SDRplay LNA state and automatic/manual IF gain. Each map saves gain settings per receiver, separately from Receiver Desk and from the other map. SDRplay LNA state 0 gives maximum gain; higher states reduce gain. Live indicators report I/Q clipping or RF overload.

**Channel Lists → Broadcast TV** offers ATSC 1.0 preview and continuous playback with a wideband USB receiver such as the RSP2pro. Choose a physical RF channel and antenna input, then select **Watch Live** or use **Capture & Play** to discover program numbers. **Decoder Folder** accepts an environment containing Python with GNU Radio, FFmpeg, and FFprobe. The development build detects the project-local runtime under `.build/broadcast-tv/bootstrap/runtime` when present.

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
- **Positioning → Live Ship Map** decodes both AIS channels, 161.975 and 162.025 MHz, from one capture with either USB receiver. Click a vessel to see its trail and broadcast details. Names, callsigns, and destinations appear when the vessel transmits them. [U.S. Coast Guard AIS FAQ](https://navcen.uscg.gov/ais-frequently-asked-questions)
- **Weather → Marine Warning Inbox** receives 518 kHz NAVTEX warnings and forecasts, stores completed messages locally, and offers station and category filters. Use a receive loop that covers 518 kHz or a suitable wire antenna. Wait for the local broadcast window, or try the sample and text import. [U.S. Coast Guard NAVTEX broadcast schedule](https://www.navcen.uscg.gov/navtex-maritime-safety-broadcasts)

AIS and NAVTEX are decoded in Skywave. Either mode temporarily takes the tuner and restores the previous station when stopped.

## More signals to explore

- **Weather → Weather Balloon Tracker** plots a received Vaisala RS41 sounding and graphs altitude, temperature, and humidity. Enter the local sonde frequency from 400.15 to 406 MHz. The descent projection extends recent motion to the elevation you enter. [NWS radiosondes](https://www.weather.gov/upperair/factsheet)
- **Weather → Cockpit Weather** reads 978 MHz FAA ground uplinks, displays METAR, SPECI, and TAF reports, and renders supported regional and national NEXRAD blocks. The window includes sample weather and a dump978 log importer. Ground reception depends on line of sight to a FIS-B transmitter. [FAA FIS-B](https://www.faa.gov/air_traffic/publications/atpubs/aim_html/chap4_section_5.html)
- **Weather → Shortwave Weather Fax** decodes IOC 576, 120-line-per-minute NOAA charts, shows them as they arrive, and saves completed charts as PNGs. Select a station and carrier. Scheduled capture requires an open window, an awake Mac, and a free tuner. [NOAA schedules](https://ocean.weather.gov/fax_schedules.php)
- **Positioning → Local APRS Map** decodes 1200-baud AX.25 packets on 144.390 MHz. It plots supported position reports and objects and shows weather readings and relay paths. [APRS protocol reference](https://www.aprs.org/doc/APRS101.PDF)
- **Positioning → Aircraft Data Inbox** stores VDL Mode 2 messages from four U.S. channels near 137 MHz. Select a message to see any matching FAA registry entry and recently heard ADS-B callsign.
- **Positioning → GNSS Lab** tracks GPS, Galileo, and BeiDou with either the RTL-SDR or RSP2pro. Live GLONASS reception uses the RSP2pro. The lab displays a sky plot, signal strengths, and a computed fix. Use an antenna rated for the selected band with a clear sky view. For a compatible active antenna, enable **Power active antenna** with an RTL-SDR Blog V4 or an RSP2pro on Antenna B. The window can also decode signed I/Q recordings or open NMEA logs.

APRS and weather fax decode inside Skywave. The development build also finds project-local helpers under `.build/tools/balloon`, `.build/tools/aviation-data`, and `.build/tools/gps-lab/runtime`. These helpers stay separate from the app bundle. With the RSP2pro, Skywave feeds GOES, RS41, UAT and VDL Mode 2 samples to their decoders through local pipes. Aircraft Data Inbox uses `vdlm2dec-iq` for that input. Build it with `sh Tools/AviationData/build-vdl-iq.sh VDLM2DEC_SOURCE LIBACARS_PREFIX OUTPUT_DIRECTORY` using vdlm2dec 2.3 source and a libacars installation. Put the helper in the decoder folder or `.build/tools/aviation-data/bin` for the development build.

**Positioning → ACARS Inbox** receives VHF ACARS downlinks with the RTL-SDR or RSP2pro. It monitors seven channels together by default and can tune individual channels from the picker. To prepare the helper for Xcode and both installer editions, check out [acarsdec at `4f0e554`](https://github.com/f00b4r0/acarsdec/tree/4f0e5541240f930bc3b5d206e8a4033391120a5d) and [cJSON v1.7.19](https://github.com/DaveGamble/cJSON/tree/v1.7.19), then run `sh Tools/AviationData/build-acars.sh ACARSDEC_SOURCE CJSON_SOURCE .build/tools/acars`. The installer bundles the executable, source archives, and license notices.

## Radio news and software credits

At the bottom of Receiver Desk, **FCC and Radio News** opens two independent news windows. **FCC Daily Digest** shows the FCC’s EDOCS Recent Releases RSS feed and links to the dated Daily Digest archive. **ARRL News** uses ARRL’s own news RSS feed. Both windows refresh when opened and keep the last successful headlines available for offline reading.

**Software Credits → Behind the Signal** shows the radio packages used by Skywave and the features that rely on them. Maintain the inventory in [RadioSoftwareCreditsView.swift](SkywaveSDR/RadioSoftwareCreditsView.swift) when adding, replacing, or removing a package or a feature that uses one.

## Build

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveSDR -configuration Debug -derivedDataPath .build/Xcode build CODE_SIGNING_ALLOWED=NO
```

Build output stays in `.build/Xcode`. The existing Package.swift builds the earlier command-line hardware probe only.

Build both Apple Silicon installer editions with `Tools/package_skywave.sh --both 0.5.3 13`. This uses the staged decoder runtimes described in the script and writes the with-ATSC and without-ATSC DMGs to `.build/releases`. The packaged app and installation notes record the source commit, version, and build number. Packages target macOS 27.2 and use a local ad-hoc signature.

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

While listening, turn on **Live Transcript** to read the broadcast as it plays. The newest words may change as Apple Speech gets more context. Transcription runs on the Mac on macOS 26 or later and may download the English speech model on first use.

Open **Alerts** to see decoded SAME warnings and tests while listening, including when the audio is muted. Enter six-digit SAME area codes to filter the history, or leave the field blank for all areas. **Mac Notifications** and **Record Alerts** act on matching active warnings. Automatic recordings appear under **Recordings** and Skywave transcribes them on macOS 26 or later. Monitoring runs while the NOAA window is open and listening.

Choose **Record**, then **Stop & Save** to save a mono WAV under `~/Library/Application Support/Skywave SDR/Weather Radio`. If live captions were enabled during the recording, Skywave automatically transcribes the saved clip from start to finish and saves the text alongside the WAV. If the speech engine is busy with live captions, the recording transcript can finish after you turn captions off. Select a saved recording to play it, reveal it in Finder, or transcribe it manually. NOAA mode uses a 16 kHz RF channel filter, 32 kHz narrowband FM discriminator, and a 3.2 kHz voice filter.

## HD Radio / IBOC (FM)

Choose **HD Radio / IBOC** in Mode, tune a local HD-equipped FM station, and start reception. The HD panel shows digital acquisition/lock, available HD programs, station name, artist/title where transmitted, signal-quality measurements and decoded audio counters. The Program picker selects HD1 or discovered supplemental services. Acquisition can take several seconds. This mode is digital-only; automatic analog/digital blending, artwork and AM IBOC are not implemented.

Skywave feeds the nrsc5 decoder 1,488,375 IQ samples/s. The RTL-SDR captures at that rate. The RSP2pro captures at twice that rate and decimates by two through the SDRplay API. Digital PCM plays at 44.1 kHz through a stereo queue with a 500 ms prebuffer and 3-second capacity to absorb decoder bursts. Returning to analog restores 2.048 MS/s reception and 48 kHz audio. Spectrum span updates with the active receiver rate. Program changes flush old audio; retuning/mode changes drain USB, replace the decoder and rebuild playback at the appropriate rate.

See [local dependency/build details](Vendor/HD-DEPENDENCIES.md). The sample-broadcast test decoded KUT, HD1/HD2 and metadata. A live RSP2pro test on 94.9 MHz with Antenna B decoded BULL HD1 and HD2.

## Aviation WX preset

**Aviation WX — 128.125 MHz** is in the Weather section of the sidebar. It selects AM and starts reception if stopped. The AM decoder uses a narrow RF filter, envelope detection with carrier-level normalization/DC removal, voice filtering, and 48 kHz dual-mono playback. The label/frequency are the user's preset; no claim is made that it is receivable at the current location. Live aviation reception remains unverified.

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
