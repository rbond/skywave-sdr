# iPhone Digital Modes

Skywave Remote **0.1.0 (7)** replaces the Connect tab with a connection button at the top right of every tab. The bottom tabs are **Radio, Spectrum, Digital, APRS**. Connection settings retain Mac discovery, pairing, disconnect, and the phone name. First launch opens connection settings; reconnecting preserves the selected tab.

Released November 22, 2026 through **TestFlight Internal Only**. App Store Connect confirms build 7 is **Testing** in **Personal Testing**. The matching Mac build was launched through Xcode and iPhone Remote re-enabled. Physical iPhone validation follows installation from TestFlight.

## Start receiving

1. Connect to the updated Mac app, with iPhone Remote enabled.
2. Open **Digital**. Choose **Auto** or a free compatible SDR, then **FT8**, **FT4**, or **WSPR** and a band.
3. Tap **Start decoding**. Band presets supply the USB dial frequency. Start waits for a complete UTC-aligned capture: 15 seconds for FT8, 7.5 seconds for FT4, and 120-second WSPR cycles with 114 seconds of capture.
4. Scroll through the audio spectrum, 60-second waterfall, stations heard, and map. Tap a station to highlight its grid location. Eight stations appear initially; expand the list to browse up to 100 distinct stations.
5. Stop decoding before changing receiver, mode, or band. A session started on another phone or on the Mac can be viewed here, but must be stopped at its owner or on the Mac.

Busy SDRs show their owner and cannot be taken over. Ordinary Mac audio must be stopped before that SDR is available to Digital. The Radio tab keeps its independent selected receiver. An RTL-SDR Radio stream and Kenwood USB APRS can continue while a free SDRplay receives Digital Modes. Version 7's Digital receiver picker supports SDR inputs; the Mac's existing Kenwood Digital controls remain available on the Mac, and an active Kenwood Digital session blocks starting another Digital Modes session.

## Displays and session lifetime

The Digital spectrum and waterfall show **0–3.2 kHz audio offsets**, rather than the RF bandwidth shown in the separate Spectrum tab. Decode rows include callsign/message, time, received SNR, audio offset, and Maidenhead grid when available. Map markers use grid centers, not precise station locations. Decodes without a grid remain in the list.

Decoding and UTC capture run on the Mac through the existing WSJT-X helpers. The Mac Digital Modes window and iPhone observe the same SDR decoding service. Changing phone tabs or closing the Mac window does not stop that service. Disconnecting, backgrounding, or timing out the phone stops a session that phone started; a Mac-started session remains on the Mac. Receiver Desk's Digital Stop also releases the shared service. The first release supports one Digital Modes session at a time, with additional phones able to observe it.

The Mac retains up to 500 recent decodes; remote snapshots contain at most 200 and the phone displays up to 100 distinct stations. Spectrum rows are bounded at 321 bins and sent at up to five updates per second only while Digital is visible. UI redraws do not participate in audio capture or decoder work. Band changes, disconnects, capture resets and old in-flight decoder results cannot mix data between sessions. Frames and snapshots are capability-negotiated (`digital-v1`); older phones keep working with the updated Mac, and the updated phone explains when its Mac lacks Digital support.

## Validation

Both targets compile. The shared service was exercised using upstream WSJT-X example WAV files through its real UTC capture and decoder pipeline: FT8 decoded 14 messages, FT4 decoded 15, WSPR decoded 9. Focused checks cover independent RTL phone audio plus SDRplay Digital plus Kenwood APRS, occupied-Mac rejection, owner-specific disconnect, another phone's Stop restriction, old-band result rejection, decoded grid conversion, and Receiver Desk Stop cleanup. Existing encrypted TLS/audio-jitter checks, APRS/beacon checks and 728 independent receiver combinations pass.

The production iPhone Digital content was also compiled and rendered offscreen on macOS to inspect layout and map placement, with ordered-frame/reset checks. This is not an iOS simulator run. No iOS simulator runtime was installed during this change; physical iPhone validation uses the internal TestFlight build.

The **Behind the Signal** inventory maps the existing WSJT-X/Qt/Boost runtime to iPhone Digital Modes. No new third-party package is installed on the phone.
