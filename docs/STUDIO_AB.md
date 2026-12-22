# Classic and Studio on Mac and iPhone

## Wave 6 on iPhone

**Start in the gallery.** Open **Compare.html** to compare phone-width SwiftUI previews without installing an app or touching your radio. Choose **Studio Dark** or **Studio Light**, then select a screen. The previews use simulated data, a Mac test host and native Mac controls. The Digital map is offline. The screen height varies so you can see more of a form. Navigation bars, the keyboard, map gestures, sheets and system surfaces need a real iPhone check.

**On the phone**, open **Settings** with the gear on any tab, then choose **Appearance → Studio**. Choose **System**, **Light** or **Dark**. Changes take effect on that device. Classic is the initial layout and follows the system appearance. To return, choose **Settings → Appearance → Classic**. Your Mac stays in its own layout. The gear also opens **Connect to Mac**. Changing the layout does not request a connection.

The local development build uses the regular Skywave Remote app identifier. Installing it on a provisioned device may replace an existing copy. It is separate from TestFlight. Quit or finish any active phone sessions before installing. Once installed, use the in-app switch for comparisons. You do not need to reinstall or re-pair for each layout.

### First comparison

1. Start on **Satellites** while disconnected. Switch layouts and return to the same saved pass. Check **Ranked Passes**, **What Can I Work Tonight?**, the map and **Work This Pass**. Check prediction times, location, profile and weather.
2. In **Radio** choose an available receiver through the Mac. Note the selected receiver and live audio setting. Tune a known pin manually. Studio matches the reported frequency and mode to pins sent by the Mac, including compatible FM and HD Radio pins. Switch layouts without changing those controls. Listen for interruptions.
3. Open **Spectrum**. Check the dial, plot, waterfall and frequency scale before and after the switch. Compare the view with the phone rotated. A tap on a signal can retune the receiver. Use a receiver available for that test.
4. On **Digital**, check the active decoder, spectrum, waterfall, station list and heard map. Verify the same session continues through both switches. Check the unavailable or busy state on a second receiver if applicable.
5. In **APRS**, compare the current source, selected panel, station and connection state. Test an unsubmitted message in the composer and cancel the review. Keep transmit permissions unchanged. Do not send a message, beacon or acknowledgement for this comparison.

### Secondary screens to check on the phone

| Starting point | Details to inspect |
| --- | --- |
| **Gear → Connect to Mac** | Phone name, Live Activity preference, discovered Macs, connection status and pairing sheet. You can cancel without changing the saved pairing. |
| **Menu → Radio Setup** | Kenwood TH-D74, Radtel, RTL-SDR and SDRplay articles. Expand the support links and check the Kenwood manual viewer. |
| **Radio → Signal Controls** | Gain and channel filter, squelch, processing, hardware options and **About Signal Controls**. Real changes here affect other listeners on that receiver. |
| **Radio → music note** | Song Identification, listening and matched states, About This Song and the sheet at both heights. The Mac continues to own identification and any optional API key. |
| **Radio → Kenwood** | Listening band, both last-read snapshots, current tuning, compatible pins and the D-STAR audio view when available. |
| **Radio → Radtel · Direct Bluetooth** | Device selection, setup, read-only radio status, tuning review, APRS setup, diagnostics and support report preview. Cancel without applying changes. |
| **APRS → Through Mac** | Radio choice, Kenwood packet band, live and saved Radtel ports, start review, station and packet detail, message history and send review. The Internet relay remains receive-only. |
| **APRS → B.B. Link / Radtel** | Bluetooth status, recovery, packet setup, tools, map filters, overlay, offline areas, symbol reference, telemetry, bulletins, station watchlist and reception inspector. Review a draft without enabling transmit. |
| **APRS → APRS-IS** | Connection and presets, retained stations, watchlist, history, conversations, beacon settings and reviews. Avoid logging in or arming features just to compare layouts. |
| **APRS → Messages** | Contacts, Quick Messages, both editors, recipient, draft, review and Cancel. Verify saved items remain intact. Existing review expiration and background rules still apply. |
| **Satellites** | Saved and predicted passes, observing locations and editor, radio profiles and editor, pass notifications, rankings, visibility and the tracking screen. |
| **Menu → Home Screen Widget** | Widget instructions and saved passes. On a device check links from the Home Screen, radio and APRS Live Activities, and Dynamic Island. WidgetKit controls refresh timing. The glance views use a dark background in both Studio appearances. |

Test small and large text, light and dark, and portrait and landscape. Check that settings and drafts stay where you left them, the expected **Done**, **Cancel** or Back action is available, and confirmation controls stay visible. Native permission prompts, share sheets, keyboards and file pickers follow iOS.

The [phone layout checks](../Tests/StudioWave6Check/) render production SwiftUI content with isolated settings, sample radio states, an offline pass library and simulated service providers. The [remote lifecycle checks](../Tests/RemoteLifecycleCheck/) exercise connection, playback and reconnection against a temporary Mac service. The Wave 6 validation used in-memory test pairing storage. Keychain persistence, real audio, hardware, notification delivery and physical iPhone interaction still need a device run.

## Start the comparison on Mac

1. Finish any recordings and intentionally close your running Skywave app before opening the signed **Skywave Studio** test copy. Both use the same preferences, radio access and live data. Do not run them together.
2. Choose **View → Receiver Layout → Classic** for a starting point. Classic is the default when the preference is missing or unrecognized. Note the selected radio, activity, frequency and audio state.
3. Choose **View → Receiver Layout → Studio** in the same app and window. Repeat the same task. Return to Classic without closing the Desk. **Settings → Appearance** also switches the layout and remembers your choice on this Mac.
4. For each layout, note the window size, radio and connection, what took extra steps, anything hard to read, and any interruption. To return to the installed version, finish recording, choose Classic, quit the test app and open the installed copy. Switching layouts does not undo changes to pins, profiles, radio settings or recordings.

## Wave 5 settings, help and Mac utilities

Open **Compare.html** beside the test copy to see the same examples in Classic, Studio Dark and Studio Light. The example devices, pairings, listening results and messages are simulated. The app itself uses your actual Mac settings and data.

### Five-minute comparison

1. Open **Settings** with **⌘,** and use **Appearance** to switch layouts. Check the inspector and sidebar controls. Scroll down to **OpenAI** and the song settings. You can check key status without entering, testing, saving or removing a key.
2. Open **Help → Skywave Help**, search for **waterfall** and switch layouts with the results visible. Check that the search stays in place. Open a result, switch again and try Back and Forward. Then open **How the Core ML classifier works**.
3. In **Receiver Desk**, open **Signal Controls → About Signal Controls**. Compare the gain and filter explanations and the Squelch help popover. Check **Receiver Details**, the pinned station count and the details of a running activity if one is available.
4. In **Workspace → iPhone Remote**, compare the connection status and any connected phones. Keep the pairing key hidden. Leave remote access as it is. This window controls the Mac side of the connection.
5. Press **⌘K** on the Desk and search for **Public Safety**. Choose **FCC Radio Listings** to open **Nearby Public Safety Radio**. Then open **Software Credits → Behind the Signal** and search for **Core ML**. Try a search with no matches and clear it.

### Secondary screens

| Where to look | What to compare |
| --- | --- |
| **Channel Lists → Wi-Fi** and **Bluetooth** | Expand the antenna guides. Check channel history and nearby networks, then inspect a Bluetooth advertisement. With an already connected device, check service details and readings. The gallery also shows restricted access and hidden names. |
| **Receiver Desk → music note** | Find the receiver and frequency in Song Identification. Compare the listening, cancel and **About This Song** states in the gallery without sending a request. |
| **Channel Lists → HF Aviation** and **Broadcast TV** | Compare aviation filters, channel details and squelch. In the TV edition check scan results, program selection and the player. Switching layouts should leave an active player running. |
| **Positioning → ACARS Inbox** and **Aircraft Data Inbox** | Search the message list and select a report. Compare aircraft details and decoded text. Check the selection after switching layouts. |
| **Workspace → Local Listening Guide** | Check **Receiver Results**, **Licensed Nearby** and **Channel Presets → Weather**. Compare the FCC listing shortcut when there is no local index. No scan or retune is needed. |
| **Emcom → Emergency Frequencies** | Check the three charts. Open **Add Entry** and **Edit**, then cancel each without changing the reference list. |
| **Emcom → AUXFOG Field Guide** | Check the import and download options. If a PDF is already available, search it and compare the page, zoom and bookmarks before and after switching. |
| **FCC and Radio News → FCC Daily Digest** and **ARRL News** | Check search, timestamps and publisher links. The gallery includes offline examples with and without saved headlines. |

The gallery uses a three-page sample in the AUXFOG reader. Look for the saved bookmark on page 2 and the two search results for **field** on pages 1 and 3. The offline checks verify that changing layouts preserves the document, bookmarks and zoom. File dialogs, permission prompts and system menus use macOS controls.

## Wave 4 handhelds and radio management

From **Radtel APRS Map**, open **Receiver Setup** at the top right.

- Scroll down to **Radio identities & connections**, just above **Try a demo without hardware**.
- For **Saved Radio Configurations**, select the **Kenwood TH-D74** USB tile. The button is below **Configure Radio** and requires a detected Kenwood USB connection. Snapshots are specific to Kenwood USB.
- Open **Diagnostics & Support** at the top right of Receiver Setup or use **Help → Diagnostics & Support**.

Start with **Receiver Setup** while an SDR is playing. Select a different receiver in the availability grid, then switch layouts. The same device should remain selected for inspection and the original SDR should keep playing at the same frequency. Compare at the smallest window size and again with room to expand the details.

### Radtel cable choices

1. In **Radtel APRS Map → Connection**, look for the detected cable and any verified Bluetooth option. **In use** identifies an existing session. **Detected** means macOS sees the adapter. Confirm the attached radio and its KISS setting before starting reception.
2. If the same radio has old USB connections, enable **Show saved connections** to reveal them. **Disconnected** entries stay saved. Port numbers distinguish connections in Skywave and may differ from markings on a physical hub.
3. With the cable idle, unplug it and reconnect it to the same port. Check that an open picker updates. Use **Check USB** to refresh manually. Expect a fresh KISS confirmation before starting. A new USB location may need verification in Receiver Setup.
4. Check **Receiver Setup**, **Radio identities & connections**, **APRS Setup**, **GNSS Lab** and **Diagnostics & Support**. On an updated iPhone, compare **Through Mac → Radtel → Start Radtel APRS → Mac connection** when a connection is available. Cancel the review. Direct iPhone reception uses Bluetooth.

### Compare without changing a radio

1. Open **Receiver Setup → Try a demo without hardware**. Pick a demo station and switch layouts. The demo selection, spectrum and any replay should stay in place.
2. Select **Kenwood TH-D74** and expand **Support**. Open either local PDF. Change page and zoom, switch layouts and check the reading position. **Source PDF** opens the manufacturer's site.
3. Open **Kenwood APRS Map** on an idle connection. Select USB or Bluetooth. Compare **Connection health**, **Packet setup summary**, the setup guide and **APRS Tools**. Try **Load Sample Packets** if available. Repeat with **Radtel APRS Map** when a radio is available.
4. Open **GMRS Radio** and expand **Antenna Guide**. Check that the selected channel, squelch and any active monitor stay put while switching. Channel windows can start a monitor on an available SDR.

### Secondary screens and sessions

| Route | What to check |
| --- | --- |
| Receiver Setup → Radio identities & connections | Distinguish USB control, USB audio and Bluetooth endpoints. Keep associations unchanged. Inspect receiver-specific feature groups, the FM station finder, diagnostics and the support report preview. |
| Kenwood → Configure Radio | Compare both bands, last-read settings, packet and power fields. Switch with an unsaved edit. Verify the draft survives. Cancel without applying. A guided read can require an idle radio. |
| Saved Radio Configurations | Inspect an existing snapshot and its settings. If a restore preview is already open, verify the differences stay unchanged. Cancel the preview. Leave any USB recovery reminder unacknowledged. |
| D-STAR Listening and Text/Data | Check audio, DV tuning, squelch, stream history, text and hex input, and handheld setup. Check any pending send review without submitting it. |
| Kenwood APRS Map → USB and Bluetooth | Check the connection controls, station selection, packet inspection, history, messages, health, beacon editor, saved contacts and packet setup. Changing appearance must preserve the active transport and any pending review. |
| Radtel → Receiver Setup and Receiver Desk | Check Link state and slots A/B/C. Inspect the tuning proposal, squelch, diagnostics and APRS setup review. With existing cable audio, verify the same recording continues. Bluetooth Link does not supply cable audio. |
| Radtel APRS Map → APRS Tools | Compare the selected radio, KISS endpoint, received packet details, messages, health and beacon review. Retain the same Link and KISS assignments. |
| APRS-IS Map | Check the feed and saved presets, station list, History & Export, watchlist, message composer, beacon symbol, sent history and connection details. The Internet feed is independent of the handheld radio route. Leave pending feed changes unapplied. |
| Amateur, CB, FRS, GMRS, MURS, Marine VHF and Railroad Radio | Compare channel groups, guides, selected frequency, pin menu, monitor, audio, squelch and plots where supported. Test resizing with the same channel selected. |
| Nearby → FCC Radio Listings (Nearby Public Safety Radio) and Nearby → Amateur Repeaters | Search the Receiver Desk sidebar for **FCC** to find public safety. Select a result and compare frequency, mode, distance, details and available listening actions. Keep the search and selected result through the switch. |
| Meshtastic Explorer and Digital Voice Hotspot | Inspect RF Activity and Decoded Packets, then check the hotspot's Last Heard, Handheld Signal Check, Activity History and Connection Timeline. Check the current monitor, endpoint and selection after a switch. |

Keep transmit permissions unchanged. No transmission, restore, tuning change or association is required for a layout comparison. Reviews still expire on their original timers. File panels, system prompts and confirmation dialogs retain native controls. On iPhone, check that the existing Remote connection and radio ownership survive Mac layout changes. The iPhone interface retains its own layout.

## Wave 3 digital modes, weather and satellites

Keep the same window open as you switch **View → Receiver Layout**. Compare the two Studio appearances in **Settings → Appearance**. Where a sheet blocks the menu, cancel it, switch and reopen it. The app uses the same stored data and receiver assignments in either layout.

### Quick comparison without a radio

1. In **Weather Balloon Tracker → Try It → Load Sample Flight**, select the flight, choose **Fit Flight** and inspect its flight profile. Switch layouts and check the selected flight and altitude history.
2. In **Cockpit Weather → Options → Load Sample Weather**, inspect the airport report, change the radar product and switch layouts. Check that the filter, product and map position stay put. Return to regional radar to see the sample blocks.
3. In **Backyard Sensors → Data → Load Sample Readings**, select a sensor and inspect its values and history. Compare a small window with your usual size. Open **Marine Warning Inbox → Examples → Load Sample Messages** and read the forecast. Check the station, category, search field and selected message.
4. In **GNSS Lab → Explore → Load GPS Example**, compare the UTC readout, sky plot and position fix. Expand **Constellation Info** and **Navigation Data**. Try the satellite rows and position map. The example does not contain every kind of navigation data.
5. Open **Sat Pass Planner**. Try an existing saved pass or a predicted pass at your planning site. Compare the ground track, elevation, forecast and receive settings, then open the tracking dashboard and **Rehearse this pass**. Avoid changing radio settings or notification permissions for the comparison.

### Secondary screens and live checks

| Route | What to compare |
| --- | --- |
| Digital Modes Activity Map | Select a decode and inspect its details. Compare the Wide Graph, waterfall history, mode, band, period, gain and audio controls. Check that the map and selected message survive the switch as new decodes arrive. |
| WSPR Propagation Map | Use **Import Spots or WAV** with an existing file or compare live spots. Check the station list, source filter, sort, map framing, strongest and farthest hits, and antenna guide. |
| Amateur RTTY | Compare the band, baud, shift and polarity controls. Keep a transcript open through the switch. Avoid Clear. |
| Digital and weather tools → Kenwood | With a compatible radio, expand the last-read band settings. Inspect **Radio Configurations** and a saved snapshot. Cancel any preview. If recovery is already required, review the instructions without acknowledging or sending commands. |
| NOAA Weather Radio | Try WX1–WX7, **Squelch** and its help, **Recordings**, a saved transcript and **Alerts**. Check SAME code validation and test visibility. Leave sound, recording and notification settings unchanged. Live transcription requires macOS 26 or later. |
| Aviation WX | Select an airport with a broadcast. Compare the search area, filters, map, airport table, selected frequency, receiver, squelch and audio controls. Location lookup and directory refresh may need internet access. |
| HD Weather/Traffic | Expand station search details and compare **Weather** and **Traffic**. Check the time controls, image-only view, map, profile editor and offline map manager. |
| GOES Satellite Weather | Open an existing image folder, select a series, try time-lapse and return to **Latest**. Inspect **Receiver Setup** and the decoder output during a capture. |
| Backyard Sensors and Weather Balloon Tracker | Inspect a sensor’s history, the selected flight’s profile, descent estimate and reception guides. Check the import and decoder choices without replacing an active input. |
| Marine Warning Inbox and Cockpit Weather | Open message details and reception guides. Check search and selection, radar legend and airport reports. Sample and imported data are for comparison only. |
| Shortwave Weather Fax | Inspect station and carrier, next broadcast, guide, received image, save and archive controls. Leave any scheduled reception in place. |
| Space Weather Now | Check NOAA scales, Ap and Kp controls, forecasts, X-ray chart, expanded bulletins and **Open WSPR Map**. Check timestamps before relying on cached information. |
| NWS Location Weather | Compare the weather site, official alerts, details and hourly forecast. Open **Saved Locations** and the editor, then cancel. Selecting a weather site should leave the satellite planning site unchanged. |
| Sat Pass Planner | Compare satellite filters, **What Can I Work Tonight?**, **Ranked Passes**, predictions, saved passes, locations and radio profiles including both editors. Open **Pass Notifications** and cancel. In a pass, try offline and detailed maps, downlinks, profile, programming worksheet, CSV export, dashboard, rehearsal and cue controls. |
| GNSS Lab → SDR receiver | Select **SDRplay** by name in **Receiver**. The **Input** row below it shows **Antenna A** and **Antenna B**. Pick a port before starting and switch layouts. If another service owns the radio, the choice is for the next session. During GNSS reception the active port stays visible and locked. Leave antenna power unchanged. With **Auto**, check the receiver name beside the menu. RTL-SDR has no A/B selector. |
| GNSS Lab | Check decoder setup, gain, constellation information, satellite selection, **Navigation Data → Almanac / Ephemeris / Raw Subframes**, position map, spectrum and diagnostics as supported by the selected source. |

For a two-receiver test, leave the Desk playing FM and explicitly choose the free SDR in NOAA Weather Radio. Start listening and switch layouts without closing either window. Both assignments and the WX channel should stay the same. Stop weather reception and check the Desk again. Deliberately closing a receiving window may stop its service.

Wave 3 uses the Mac layout preference. iPhone Remote keeps its existing screens and commands. System menus, permission prompts and open, save and share dialogs use macOS controls.

## Wave 2 signal tools

Start with a window open and use **View → Receiver Layout** to go from Classic to Studio and back. Change **Settings → Appearance** to compare Studio Light and Dark. Keep the same window and receiver. When a sheet blocks the menu, close the sheet, switch layouts and reopen it. Avoid discarding unsaved edits.

### Five-minute comparison

1. With no receiver attached, try **Signal Discovery → Saved**. Open a session if you have one. Compare the report, the frequency details and the return to the saved list. An empty archive is expected on a new Mac.
2. In **Signal ID**, find a reference, inspect its waterfall, open **Journal** and return to the same result. Check the filter, selection and inspector width. A first library download needs internet access.
3. Open **RF Band Guide**. Choose a band and compare the examples in both Studio appearances. Open **U.S. Allocations**, zoom the PDF and switch layouts. Check that you keep your place.
4. With an available receiver, play a station and open **Signal Discovery → Receiver → Explorer**. Compare the live capture limits without pressing Tune. Check that the dial and audio remain unchanged when changing layouts.
5. With a second compatible SDR, select it explicitly in **Broadcast FM**. Start a scan and switch layouts. Check scan progress, result count, selected row and the first radio's audio. Stop the scan before closing the window.

### Secondary screens

| Route | What to compare |
| --- | --- |
| Discovery → Receiver | Select a detection in Live. Follow it into Signal ID. Inspect Watchlist, 24 hours, Alerts & saves and the contextual Help popovers. Check the same SDR stays selected. |
| Discovery → Monitor this band | With a saved Explorer range, prepare a plan from the receiver or All receivers. Check the selected SDR, profile, range and threshold. Confirm this leaves playback alone. Open an archived session in Combined report and check the historical profile, waterfall and reception review. |
| Discovery → Insights | Check Profiles, Bookmarks, Patterns, Compare and Filters. Open a bookmarked signal in the journal. Check that filters and setup selections persist when changing layout. |
| Discovery → Shortwave | Inspect Best bets, Carriers, Next hour, World map, History and DX logbook. Try the schedule, arrivals, tuning preview and log editor. The linked Shortwave Guide supports on-air and tuned-frequency searches. |
| Discovery → All receivers, Saved and Combined report | Compare the receiver rows, saved session and activity filters, watchlist, alerts, reception records and combined report. Inspect a frequency and return. |
| Training samples | Check Samples, Readiness, Dataset quality, Model check and Train & compare. Open a sample, reveal the guided hints, inspect the enlarged comparison and fine spectrum when available. Check media options and training history. Avoid starting collection or fitting a model solely for this comparison. |
| Signal ID → Journal and library | Check saved entries, bookmarks, notes, DX fields, recording import, offline files, reference image indexing and suggested tuning. Cancel editors and any file dialogs. Inspecting a match should leave playback alone. |
| Desk → waterfall detections | Compare active and recent signals, sensitivity and help. Inspect a row without tuning. Also try the pinned station and location profile editors, then cancel. |
| Scan → Broadcast FM and Broadcast AM | Check receiver selection, thresholds, FM RDS wait, result tables and listening controls. If prompted to interrupt listening on a busy receiver, choose Cancel and confirm playback continues. |
| Scan → Scan My Pins | Check the profile, selected count, priority markers and recording option. Open Transmission Inbox. In Activity Calendar select an hour with clips and check that the filtered inbox shows the matching channel and time. |
| Workspace → Activity Calendar | With no pins, listen to an SDR channel in Automatic, then look for it by MHz. Select a measured hour, change appearance and confirm the same week, source and channel stay selected. Check the Monitor Band view on GMRS and compare two receivers if available. Discovery should show checks, other sources should show durations. |
| Activity Calendar → Band Activity, Most Active and Insights | Try Today, 7, 30, 90 and custom dates. Confirm quiet and unobserved cells differ. Compare a sampled and measured source, open a cell, sort a column and drill into an insight. Confirm the dates, mode, source and antenna are preserved, including at minimum window size. |
| Background Monitoring → Plans | Open from Workspace, Activity Calendar and Signal Discovery. With Desk playing, create a daily Channels plan on a spare SDR. Confirm audio, notifications and Keep Mac awake default off. Enable a second plan starting when the first ends. Try an overlapping Once window and check that Save paused remains available. |
| Background Monitoring → New plan | Check Channels, Band Discovery, Overnight, Band Patrol and both shortwave presets. Verify compatible legacy patrols migrate once, paused, with the saved dial and windows. Confirm a draft survives tab and layout changes. |
| Background Monitoring → Automatic Captures | Check plan-specific waterfalls, channel versus band audio, training options, limits, free space and optional Journal expiry. Confirm Cancel leaves the draft unchanged. Apply settings to a test plan and verify after reopening. |
| Background Monitoring → Listen Along | On a test plan, compare Live and Desk volume and mute. Close the Desk and check that sound stops while charts keep updating. Reopen and verify that other receivers and phone listeners keep their settings. |
| Background Monitoring → Live | Enable Band Discovery with **2 meters** on the spare. Check three RTL-SDR or four SDRplay slices, a live dial, spectrum and waterfall. Open **Manage Plan** from Desk, close both windows, reopen and check progress. Pause and confirm release while Desk and iPhone continue playing. |
| Background Monitoring → History | Compare five-minute coverage, noise, interruptions, range visits and checks with Signal Discovery → Monitoring. Verify the same run after relaunch with the SDR disconnected. In Activity Calendar filter by Background Monitor and verify that channel seconds and Band Discovery checks remain separate. |
| Background Monitoring → Morning | Compare dates, receiver filters, coverage and separate rankings with Signal Discovery → Combined report. Search by MHz and open the matching run in History. Check a channel’s clip count against Transmission Inbox, then return via View session in the main Inbox. Compare a waterfall with its Signal Journal entry and the matching Activity Calendar hour. Inspect training links and highlights. Verify Copy report includes rows hidden by search. |
| Receiver Desk → antenna menu | In Studio beside the receiver and in Classic beside the pin location, select a saved setup. Check Signal Discovery → Insights → Profiles and switch back there. Both windows should agree without changing the antenna input, pins, tuning or audio. A profile switch during background monitoring should start a new session without moving the dial. In Activity Calendar, filter by each setup on the same SDR and check that Discovery counts and Desk time stay separate, including after relaunch. |
| Settings → Activity History | Switch to Monitoring Only and verify ordinary listening stops adding history. Switch to Off and check that new scans leave the calendar unchanged. Existing history should remain visible. Restore the original setting and verify that recording options have not changed. |
| Scan → Antenna A/B Test | Check the channel list, run status, signal margins and the chart for the selected row. Keep the same receiver and location between measurements. |
| Spectrum | Compare the RF band details, the two reference charts and Cellular Explorer. Check sweep controls, measured spectrum, saved areas and license detail. The ARRL chart requires internet access. |

Use a small window as well as your usual size. Make sure Return, Escape, keyboard focus, scrolling and tab selection work in context. A deliberate tune, closing a scan window, or accepting a receiver interruption can stop current work. Changing the layout alone should leave it running.

The Mac layout preference applies to these tools wherever you open them. System alerts, file dialogs and menus keep their macOS behavior. Separate destinations such as Receiver Setup, decoder apps and the full Help guide follow their own rollout schedules. iPhone Remote keeps its existing interface.

## Wave 1 map comparison

Use **View → Receiver Layout** with a map open. The Desk and the three maps follow the same Mac setting. Studio uses the appearance selected in **Settings → Appearance**. Each window keeps its own receiver controls. Closing a map can stop reception, so leave the window open for the comparison.

| Map | Try this in both layouts |
| --- | --- |
| Live Aircraft Map | Start tracking on SDRplay. Select an aircraft and pan the map. Switch layouts, then check the receiver, selected aircraft and camera. In Studio, hide and restore the aircraft list. Adjust gain in **Signal Controls** and watch for new messages. |
| Local APRS Map | While idle, use **Load Sample Packets** for a receive-only preview. Select a station, filter the map and switch layouts. Check that the selected station, filters and activity panel are still there. **Other Maps** opens the separate APRS windows. For live testing, check that packets keep arriving without reconnecting or changing the input. |
| Live Ship Map | With an SDR, check both AIS channel counts. Inspect a vessel with a long record, hide and restore the list, then switch layouts. Check that tuning and the selected vessel are preserved. If using Kenwood USB Detect, check the selected single channel instead. |

Compare a compact window and a full-size window. In Studio try both Light and Dark. With one SDR tracking and a second playing audio, check the audio and receiver assignments after each layout change. A new target can age out normally when its transmissions stop.

### Wave 1 detail screens

Start in **Local APRS Map**. For each comparison, use **Done** to return to the map, change **View → Receiver Layout**, then reopen the same detail. This works even when a sheet prevents access to the View menu.

| Open | What to check |
| --- | --- |
| **Load Sample Packets → Inspect Reception** | The preview should be labeled as a sample. Read the source, destination and path entries. Expand **Reading the path** in Studio. Sample packets are separate from saved history. |
| **Packets → Inspect Reception** during reception | Pick a relayed packet. Compare the used entries and matching copies. A wrapped packet has a separate embedded origin. The view describes that copy even if more packets arrive. |
| **APRS Tools → History** | Inspect a saved packet, then close the inspector. Check the input, saved counts and reception status. Export and Clear are separate actions. No history needs to be cleared for this comparison. |
| **APRS Tools → Stations** | Search, filter and open a station. Compare the map and packet details, open the inspector and return. Check that Watchlist opens without enabling alerts. |
| **APRS Tools → Messages** and **Health** | The SDR inbox remains receive-only. Verify the receiver and session counts in Health. With an existing USB KISS connection, check the draft controls and saved contacts. Cancel any message or beacon review without sending. |
| **Telemetry** and **Bulletins** in APRS Tools | Open a retained report, inspect its packet and return to the list. These views can be empty when the selected input has no stored reports. |
| **Symbol Reference** and **Offline Maps** on the map | Search for a symbol, change tables, and check its preview. Open the offline manager and return without changing map mode or starting a download. |
| **Diagnostics & Support** | Check the radio selection and open the report preview. This is a separate Mac window, so the same Studio choice applies wherever it is opened. |

On **Live Aircraft Map**, inspect a track and open **Signal Controls**. On **Live Ship Map**, select a vessel and scroll through its details. Use the antenna guide on each map. If you choose a radio that is already playing audio and Skywave asks to interrupt it, select **Cancel** and check that playback continues.

The dedicated Kenwood, Radtel and APRS-IS map windows retain their existing layouts. macOS continues to provide standard alerts, file dialogs and permission prompts. Studio on Mac does not change the iPhone Remote layout.

## Find the controls

| Task | Where to look in Studio |
| --- | --- |
| Open an app | Press **⌘K**, search by name or category, use the arrow keys and press Return. Browse **All**, or star and reorder favorites. The full catalog has 62 destinations in 12 categories. The build without Broadcast TV has 61. Both keep separate APRS maps, setup, iPhone Remote, help and credits. |
| Arrange the Desk | **View → Studio Panels** controls sidebar, pins, inspector and activity visibility. In **Settings → Appearance**, select System, Light or Dark, set the sidebar width, or choose Automatic, Right or Bottom. A narrow window moves the inspector below the plots. |
| Select a receiver | Use the lower-left picker. Active receivers have tiles along the bottom. Select one to inspect it, or use its chevrons for status and available actions. The list menu can reach activity beyond the visible strip. Check the owner before using Stop. |
| Listen on an SDR | Edit the MHz field and press Return, choose a mode and step, or tune a saved station. Use the pin icon to save. **All stations** offers Tune, Edit and confirmed removal. Short windows put this list beside the dial. The location menu selects a profile. Receiver details include Force Mono. |
| See more stations | Select **Spectrum → Wide Capture** before playback. Use Automatic tuner bandwidth. This setting lasts for the session on that SDR. Changing it while playing restarts reception, clears replay and requires a fresh HD lock. Hover for a frequency preview and click a live waterfall row to tune. |
| Review a signal | Open the Spectrum menu for level range, smoothing and Full FM. A full-band refresh pauses reception during the sweep. Use Freeze, zoom and Fit on the waterfall. Right-click a trace for the Signal ID inspector. Reviewing an observation leaves tuning alone. **Tune here** is explicit. The compact comparison uses local references. Open **Full Signal ID** for the complete analysis tools. |
| Adjust reception | The inspector groups Receiver, Channel, Audio and Hardware. Use the applicable gain, channel width, squelch, noise cleanup and filter controls. Hardware and decoder restrictions still apply. **Reset Filters** preserves squelch. |
| Adjust aircraft gain | While tracking, open **Signal Controls** next to **Fit Aircraft** in Live Aircraft Map, or select the tracking receiver in the Desk. Adjust **LNA state** on SDRplay. Turn off **Automatic IF gain** to set the reduction manually. Both views share the same aircraft gain. **Reset Gain** returns to defaults. |
| Check audio | Replay and Go Live share the same audio buffer. The bar shows available history. The arrows move between saved stations. Mute, volume and Song Identification use the existing listening session. |
| Kenwood TH-D74 | Stop USB listening before changing A/B. Check frequency, mode, step, radio squelch, read-back and battery. USB plots show the audio or Detect output. Bluetooth APRS shows packet activity, recent stations and connection controls. A packet connection does not provide SDR spectrum. |
| Radtel RT-950 Pro | Select a known radio. Compare A/B/C state, Link freshness, battery, GNSS and APRS. Selecting a control band does not change which band sends audio. Review a tune and cancel it. USB Link provides audio plots and recording. Bluetooth alone does not. |

## Hands-on checks still needed

- [ ] Collapse the pins list and enter a pinned frequency manually. Check that the saved name and decoded station details appear together. Try FM and HD on the same frequency, then switch profiles. Use the music note beside volume to identify a song and the waveform beside Freeze to inspect a signal.
- [ ] Try **Spectrum → Wide Capture** in Studio with Automatic tuner bandwidth. Enable it before starting to avoid interrupting a station. On SDRplay, use **Fit** at 94.9 and check both plots span 89.9–99.9 MHz. The shaded outer edges can attenuate signals. Hover over a fresh waterfall row at 99.7 and click. Confirm the station changes, old rows clear, both plots recenter at 99.7 and the scale now reaches 104.7. Verify Broadcast FM audio and HD1 lock separately where stations are available.
- [ ] On the RTL-SDR Blog V4, expect 93.62–96.18 MHz from 94.9. Try 96.1 next. Check the other receiver keeps its existing activity and that zooming or switching layouts leaves audio running. Confirm replay starts afresh only on a retune or capture change. The phone and Classic keep the decoder width. With a manual tuner bandwidth, confirm the standard view returns and Automatic restores Wide Capture.
- [ ] Check one narrow voice service and a sideband. On NOAA Weather, use **Fit** to see the seven channels, then zoom out and confirm a click outside the service leaves tuning alone. On amateur USB or LSB, check that the frequency preview agrees with the tuned signal after zooming in. Dedicated aircraft tracking and AIS remain on their service profiles.
- [ ] On FM, zoom out to 88–108 MHz. Confirm both plots stay aligned and audio continues. Check that clicking outside the measured range leaves tuning alone. Choose **Fit** and zoom in on a trace.
- [ ] With SDRplay tracking and RTL-SDR playing FM, stop tracking in the map. Find SDRplay in the lower-left picker and tune it. Verify the RTL-SDR keeps playing.

- [ ] Start tracking on SDRplay and listen on RTL-SDR. Change aircraft gain in the map, then in the Desk. Confirm the map stays on 1090 MHz, the message counter advances when signals are present, and RTL-SDR audio continues. After stopping tracking, verify the original listening gain returns.

- [ ] On the same SDR at the same tuning, switch while listening and again during replay. Confirm uninterrupted audio, spectrum motion, waterfall history and receiver ownership. Compare responsiveness, CPU and memory at equal window sizes, with the same controls open, over several minutes.
- [ ] Start scanning or Discovery and connect a paired iPhone. Confirm counters advance and the phone keeps audio and command ownership through both switches. Test an idle receiver, a busy receiver and the return to the original station.
- [ ] On the Kenwood, check USB audio and replay, then separately Bluetooth APRS and last-read data. Confirm switching layout sends no tune or reconnect.
- [ ] On the Radtel, record a short receive-only USB sample. Switch layouts with a different band selected for review. Cancel the review, stop and save recording, and listen for gaps. Check the Bluetooth-only view separately.
- [ ] Check focus, keyboard access, VoiceOver and display scaling. Test closing the Desk, sleep and wake separately from switching. Use the [baseline checklist](STUDIO_BASELINE.md) for detailed expectations.

## Validation record

The development builds use their own Xcode output under `.build/Studio/`. The A/B copy uses the signed arm64 Debug configuration with Broadcast TV. The second compile uses `SKYWAVE_WITHOUT_ATSC` for compatibility. Neither build creates an installer or changes the saved Classic copy. The iPhone keeps its own interface. Wave 5 shares Signal Controls help text and accessibility headings with iPhone. It leaves remote models, commands, pairing and connection handling unchanged.

| Check | Coverage |
| --- | --- |
| [Navigation](../Tests/StudioNavigationCheck/) and [native menu](../Tests/ReceiverDeskMenuCheck/) | Window identifiers, edition filtering, search, favorite order and persistence, both layout choices and four reversible panel preferences. |
| [Wave 1 map windows](../Tests/StudioMapCheck/) | Hidden Mac windows with simulated aircraft, vessels and APRS packets. Checks include map identity, camera position, receiver ownership and tuning, compact sizes, light and dark appearance, selected vessel, retained packets and stopping on close. These checks do not use a physical receiver or transmit packets. |
| [Wave 1 detail screens](../Tests/StudioMapCheck/Details.swift) | The test presents production views in individual hidden hosts while an APRS simulation runs. It compares Classic, Studio Dark and Studio Light for the inspector and all four Tools tabs. Other fixtures cover sample and third-party packets, station details, Watchlist, data tools, offline maps, symbols, message review and diagnostics. The hands-on checks above cover actual clicks, nested presentation and keyboard focus. |
| [Wave 2 signal tools](../Tests/StudioToolCheck/) | Production Mac views in hidden windows with simulated reception, a second SDR for scanning, temporary journals, recordings, local references and training samples. Checks include appearance changes, nonempty detections, playback, ownership, scan progress, stopping on close and preservation of saved data. Sheets and popovers are rendered directly. Check their opening actions, focus and dismissal by hand. |
| [Wave 3 digital, weather and satellite tools](../Tests/StudioWave3Check/) | Production views in isolated windows with simulated radios, local forecast responses, sample orbits, temporary archives and a fake notification client. Checks cover appearance changes, retained maps and data, active NOAA reception alongside FM, and release on close. Detail fixtures render the views directly. Manual checks cover opening and dismissing sheets, keyboard focus, physical radios, online layers and live decoders. |
| [Wave 4 radio management](../Tests/StudioWave4Check/) | Uses simulated receivers, serial ports, audio, radio links and an in-memory Internet feed. Checks USB and Bluetooth reviews, D-STAR, map identity, radio ownership, channel and mesh monitoring, setup drafts, manual zoom and direct message controls. No real radio is connected or commanded. |
| [Wave 5 settings and utilities](../Tests/StudioWave5Check/) | Renders Classic and both Studio appearances with isolated preferences, fake credentials and offline fixtures. Checks help history, wireless readings, saved guides, news, player and receiver state while a simulated Desk stays on 94.9 MHz. |
| [GNSS antenna selection](../Tests/StudioAntennaCheck/) | Checks the native A/B control in Classic and both Studio appearances at compact and standard widths. Includes automatic and named choices, an SDRplay in use by another service, release, and a simulated GNSS assignment. Verifies that changing the pending input leaves simulated FM playback and receiver ownership intact. |
| [Activity history storage](../Tests/ActivityHistoryCheck/run.sh) and [monitoring checks](../Tests/ActivityHistoryCheck/monitors.sh) | Run the storage check directly. For monitoring, set `SKYWAVE_DERIVED_DATA` to the arm64 Debug build folder. Uses simulated SDRs, isolated defaults and temporary clips. Covers schedule conflicts, independent scanning and playback, reconnects, profile changes, linked clips and combined morning reports. |
| [Digital Modes stress check](../Tests/FTActivityStressCheck/run.sh) | Run with **--switch-layout** for Classic, Studio Dark, Classic, Studio Light and back. The graph must keep advancing with 500 decodes, 300 waterfall rows and concurrent simulated receiver updates. The check also verifies the assigned radio and unrelated receiver activity. |
| [Wide Capture](../Tests/WideCaptureDSPCheck/) and [receiver tests](../Tests/SignalControlsCheck/) | Synthetic local and distant signals in all 19 listening modes on both SDR types. Checks cover frequency placement, decoder isolation, manual and automatic filters, scan restoration and fallback. The Desk harness exercises the frequency selection code and renders the two tunings without sending a mouse event. |
| [Simulated Desk](../Tests/ReceiverDeskLayoutCheck/) | 100 switches per Mac configuration, 20 during replay. Includes a phone-owned stream, APRS, FM scan, Discovery, pinned tuning, real Settings picker, explicit close, light and dark modes, right and bottom inspectors, hidden panels and widths from 900 to 1440 pt. Local Signal ID inspected a signal 20 kHz away without retuning. |
| [Kenwood](../Tests/KenwoodSpectrumCheck/) | Simulated USB input, silence, audio and FFT updates, Bluetooth packet filtering and ownership through switches. |
| [Radtel](../Tests/RadtelAudioCheck/) | 301 cable-audio checks plus a recording spanning layout switches. All 9,216 Band B frames reached one WAV. Band A review survived USB and Bluetooth layout changes and canceled on dismissal. |
| [Signal Controls](../Tests/SignalControlsCheck/), [audio](../Tests/SongAudioCheck/) and [replay](../Tests/AudioBufferCheck/) | Receiver isolation, stale commands, filters, squelch, replay, timers, automatic capture, background patrol, detection, identification and remote audio. |
| [iPhone Remote](../Tests/RemoteCheck/) | SkywaveRemote and extension built for a generic iOS Simulator. Local TLS tests exercised pairing, wrong-key rejection, commands, audio, jitter and disconnect cleanup. |

These tests use simulated hardware and isolated settings. Native screenshots use stand-in receiver selectors. The isolated Radtel audio source bypasses the shared activity list, so its USB screenshot shows an empty strip during playback. The captures do not validate hardware or audible continuity.

### Performance sample

One offscreen run at 1320 × 940 pt kept the same simulated radio sessions and Settings window open. Each CPU sample lasted five seconds and uses one core as 100%. Studio opens Signal Controls by default. Classic starts with them closed unless previously changed.

| Signal Controls | Classic | Studio |
| --- | ---: | ---: |
| Closed | 33.3% | 29.9% |
| Open | 65.1% | 55.3% |

In this run, having the controls open cost more CPU in either layout. These short measurements cannot establish a speed advantage. The process peak rose to 266.1 MiB across both layouts and multiple screenshots. It includes earlier samples, so it cannot measure either layout's memory in isolation. Repeat with real receivers and audio during the hands-on test.
