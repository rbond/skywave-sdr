# Skywave TV

Skywave TV is a native tvOS 18+ companion to Skywave SDR. It shares Skywave Remote’s internal TestFlight record. The TV interface uses a 1920 × 1080 point layout with a safe margin for HD sets. A 4K display is optional.

## Pair the TV

1. On your Apple TV open TestFlight and look for **Skywave Remote** or **Skywave TV**. Install the tvOS beta. If Apple sends a tvOS invitation, open **View in TestFlight** on your phone or computer and enter the code in **TestFlight → Redeem** on the TV.
2. On the Mac, run Skywave SDR and open **Workspace → iPhone Remote**. Turn on **Enable iPhone Remote** and select **Show pairing key**. Keep your Mac awake. This switch starts off after each Mac launch.
3. Open **Skywave TV** on the same local network. Allow Local Network access. Choose the Mac and enter its 32-character key. The Apple TV keyboard on iPhone can help. A successfully paired TV saves its key in Keychain.
4. Choose a tab with the Siri Remote and press Select. Press Back from the controls to return to the tabs. **Mac** opens connection settings. **Disconnect** ends the TV session. **Forget Mac** also removes its pairing key. Resetting the key on the Mac disconnects all companions, including iPhone.

If the Mac doesn't appear, confirm both devices are on the same LAN, check local network and firewall permissions, then choose **Search again**. Guest networks can isolate devices. Neither a cable to your Mac nor an SDR attached to the TV is needed.

## Keep the display on

**Mac → Keep screen awake** is on by default. Skywave TV asks Apple TV to suspend the automatic screen saver across all tabs while the app is active. Going Home or switching apps restores normal idle behavior. Turn the setting off to use the usual Apple TV timer inside Skywave too. The setting is saved on this Apple TV. Your television’s own sleep timer and screen protection still apply.

## Choosing a receiver

Build 2 uses blue buttons with a down chevron for choices. Select one to open a full-screen panel. The checkmark identifies the current choice. The bright row shows where the Siri Remote is focused. Use **Previous** and **Next** to see more choices. Press **Back** or **Done** to close the panel.

**Radio Globe** and **Aircraft** each have a separate receiver choice for decoding. **Live Spectrum → SDR / Receiver** chooses the TV listening receiver. **Audio SDR** on APRS Map, Aircraft and Satellites opens that same listening picker. After switching receivers, use **Play/Pause** to listen if it's already running, or set a frequency in Live Spectrum first. Changing the listening receiver leaves the map sources and satellite predictions alone.

## Watch and listen

- **Radio Globe** plots received FT8, FT4 and WSPR grids. Select **Set home grid** and enter a 4, 6 or 8 character Maidenhead locator for estimated paths and distances. Only reports with coordinates can be placed on the globe. The farthest station is based on the current set of recent decodes. Select it to center the globe. Use East, West, Pause and Rotate to explore. With Digital Modes already running on the Mac or iPhone, the TV can observe it. Otherwise pick a supported mode, choose **SDR** or leave it on **Auto**, and select a compatible band. **Start decoding** uses that receiver. An unavailable explicit choice stays selected until you change it. Stop TV-owned decoding before switching SDRs. A TV-owned decoder stays active across tabs and ends on Stop decoding or disconnection.
- **Live Spectrum** shows a listening SDR’s RF spectrum and waterfall, with newest rows at the top. Pick **SDR / Receiver**, then **Pins** or **Tune**. Tuning changes reception for anyone using that same receiver. A decoder may reserve the SDR. Kenwood USB supplies audio only. **Listen** or Siri Remote Play/Pause toggles TV audio independently from the Mac. You can keep listening while switching tabs. The TV doesn't send a global receiver stop command.
- **APRS Map** shows Kenwood, Radtel and APRS-IS feeds from your Mac. Start Kenwood and Radtel on the Mac. For Internet reception, see the steps below. Choose a station to follow its reported coordinates and inspect available trail, weather and position time. **Fit all** returns to the overview. **Packets** shows recent reports. Retained positions may be old. Apple Maps needs connectivity for map tiles. The TV cannot send messages or beacons or start a transmitter.
- **Aircraft** shows nearby aircraft received by your Mac’s 1090 MHz ADS-B antenna. Choose an aircraft to follow its reported position and see its recent trail, altitude, speed, true track and climb or descent rate when available. **Fit all** returns to the overview.
- **Satellites** syncs the Mac’s Satellite Pass Planner catalog and saved sites into memory. Refresh the catalog on the Mac first, then choose **Sync from Mac** on TV. Select a satellite by name or NORAD number. The ISS is the initial choice when available. Check the observing site before relying on local predictions. The first saved Mac location is the default, followed by the most recent saved pass site. You can select another or enter a grid. The map shows predicted positions, day and night, and a ground track. The dashboard looks ahead 24 hours for passes above 10°. Update aging orbital elements on the Mac. The planner rejects elements more than 30 days from a prediction. Predictions do not tune a receiver.

## Track aircraft

1. Pair with a Mac running a Skywave SDR build that supports TV aircraft tracking. Connect a compatible SDR and a 1090 MHz antenna to the Mac. Apple Maps needs connectivity for map tiles. All flight reports come from local reception.
2. Open **Aircraft** on TV. If **Live Aircraft Map** is already tracking on the Mac, the TV joins automatically in viewing mode. Keep the Mac map open for a session started there. Otherwise select a free receiver and press **Start Tracking** on TV. The picker shows the SDRplay antenna input. It follows the Mac’s selection and uses A if the Mac has High-Z selected. To choose a different input, start tracking from the Mac.
3. **Heard** includes aircraft without a position. **Mapped** counts only those with a current fix. Select a row even without a fix to inspect the available reports. The TV builds trails while the tab is open. A position expires after 45 seconds and an aircraft disappears after 90 seconds without a report. Use this display for hobby monitoring only.
4. Tracking started on this TV continues across tabs. End it with **Stop Tracking**, by disconnecting from the Mac or by leaving the app. You can also stop it on the Mac. Other paired devices can watch without taking control. For simultaneous audio, choose another receiver with **Audio SDR**.

Earlier Mac builds can still use the other tabs. The iPhone app does not subscribe to aircraft reports.

### Set a flight alert

1. Choose **Flight alert** on the Aircraft setup screen or on the live map. You can save a flight before tracking starts. Enter `AA123`, the operating callsign `AAL123` or just `123` for any airline. Check the preview and choose **Save alert**.
2. Keep **Aircraft** open with tracking active. Once the flight has a position, the TV shows a banner and a red airplane. **Follow** centers the aircraft. **Dismiss** hides the banner and keeps the red marker. A plane already on the map alerts immediately. The watch re-arms when the plane leaves the map.
3. Choose **Watching** to change or clear the saved flight. Each Apple TV and Mac remembers one watch independently.

Skywave identifies known airlines locally from the operating callsign. Select the aircraft to see its original ID. For a codeshare, regional flight or alphanumeric callsign, the ID on the air may differ from your ticket. Use the operating flight ID for the alert.

## Start APRS-IS from the TV

1. Run the Mac companion for TV build 2 or a newer build with the same command. Enable **Workspace → iPhone Remote**. Older Mac builds can still display a feed started on the Mac.
2. On the Mac, open **APRS-IS Map → Connection & feed**. Check your login callsign and the area or callsigns you want to follow. The TV shows a setup hint if a setting is missing.
3. On TV, open **APRS Map → APRS-IS → Start Receive**. The Mac starts the saved Internet feed with a receive-only login. The TV does not need an SDR, a transmit passcode or permission to send beacons, messages or acknowledgements. Saved transmit settings and any session already running on the Mac are left alone.
4. A feed started this way belongs to the Mac and can continue when you leave the TV screen. To stop it, choose **Disconnect** in the Mac's APRS-IS Map. A connection can take time to receive its first station. Existing position history can remain visible while offline.

The iPhone's Through Mac Internet view remains read-only. A paired TV requests the new command only if the Mac advertises it.

The foreground TV app uses the Mac's existing Bonjour and encrypted remote protocol. The iPhone keeps its own selected receiver, subscriptions and playback. Closing the TV app releases its connection. Mac and iPhone code built before the TV target can still use the same protocol. A recent Skywave Mac build with Digital Modes, APRS-IS relay and satellite catalog support is recommended.

## Build and check

Use the **SkywaveTV** scheme in **SkywaveSDR.xcodeproj**. The app uses the Skywave Remote bundle identifier on tvOS, separate platform versioning and the existing internal-only export options. No iOS widget, Mac driver or third-party decoder runs on the TV. The TV bundles SatelliteKit and its MIT license, and uses Natural Earth land data. Satellite catalog data comes from the paired Mac.

Run these checks from the repository root.

```sh
zsh Tests/TVClientCheck/run.sh
zsh Tests/TVDisplaysCheck/run.sh
zsh Tests/FlightWatchCheck/run.sh
# For the Mac service checks, use an arm64 Mac Debug build of the updated companion.
export SKYWAVE_DERIVED_DATA=.build/tv-aircraft/Mac
zsh Tests/TVAPRSStartCheck/run.sh
zsh Tests/TVAircraftCheck/run.sh
```

The checks use simulated radio traffic and macOS-hosted rendering. On a physical TV, check discovery, secure entry, saved pairing, Siri Remote focus, Home and resume, TV audio, simultaneous iPhone use, MapKit tiles, live aircraft and station updates and the HD screen margins. Leave the display idle past the configured screen saver interval with **Keep screen awake** on, then repeat with it off and after going Home.

For a team with no registered development Apple TV, archive for generic tvOS with `CODE_SIGNING_ALLOWED=NO`. Xcode signs during **App Store Connect** export with automatic signing. Before an authorized upload, check a local export using the internal-only options with destination set to `export`. Verify the signed package's profile, beta entitlement, target platform, version, icon, license and matching dSYM. Use the repository's unmodified [internal-only export options](Tools/TestFlight/ExportOptions.plist) for upload. Confirm both Apple processing and internal group availability separately.
