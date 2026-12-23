# signalID | Signal ID
@keywords: identify unknown signal identification radio source start offline no SDR identify signal here right click
@related: idAnalysis, idRecording, idLibrary, idMatches, idJournal, waterfall
Open **Signal ID** in Receiver Desk’s sidebar to compare something you received with known signals. You can also explore the reference library and saved observations with the receiver disconnected.

## Identify a live signal | listen
1. Start listening on an SDR in Receiver Desk. In Signal ID, choose **Use Current Dial**.
2. Choose **Analyze 45 s**. Leave the receiver on the same frequency and mode until sampling ends, or choose **Stop & Compare**.
3. Select a suggestion under **Possible matches**. Look for agreement in frequency, shape and timing. Listen to both clips if available.
4. Choose **Save Discovery** to keep the observation even if you are unsure of the signal type.

## Inspect a trace away from the dial | listen
Right-click the trace in Receiver Desk’s waterfall and choose **Identify Signal Here**. With detection enabled, you can also click a detection box or use **Identify** in Signal Discovery. These actions leave the dial in place.

Use **Freeze** to hold the waterfall steady. A frozen snapshot lets you look up the frequency and compare the image. A past detection can also include estimated measurements. New samples require a live signal.

## Try it without a receiver | listen
Choose **Load Recording** for a local audio file. For a practice run, open a downloaded library entry and click **Analyze Sample**. To revisit a past observation, choose **Journal** and then **Open & Compare**.

## Keep your current work
Save the observation before switching sources or closing Signal ID. **Clear** cancels any analysis and removes the observation from this window. Saved discoveries stay in the Journal.

# idLibrary | All signals and filters
@keywords: library search by frequency MHz kHz bandwidth modulation category SigIDWiki database results empty no matches
@related: idUnidentified, idFavorites, idRecent, idMatches, idOffline
**All signals** includes known signals and unidentified reports from the Signal Identification Wiki. You can browse the local catalog without tuning the receiver.

## Find a reference | listen
- Enter a name such as **FT8** or a frequency in **Search name or MHz**. Both **14.074** and **14074 kHz** search for the same frequency. A bare number means MHz.
- Narrow by **Band or category** and **Modulation** when you know them. **Bandwidth ±20%** takes hertz. Enter **3000** to find listed widths from 2400 to 3600 Hz.
- Select a row. The right pane shows available frequencies, listening options, an image, a sample and technical details. Scroll for the full entry. **Wiki** opens the original article online.

## Understand the badges
**Active** and **Inactive** reflect community catalog labels. Check the live waterfall for current activity. An orange question mark means the report is unresolved. **Audio listed** means a sample is referenced online. **Audio offline** means the file is on this Mac.

## Why are results missing?
All filters apply together. **Reset Filters** clears the search and filters in the current section. Try **All signals** if you were looking in Favorites or Possible matches. Frequency search uses listed channels and recognized ranges. Some entries lack bandwidth or modulation data, so broaden the search when details are uncertain.

# idUnidentified | Unidentified reports
@keywords: UNID unknown mystery orange question mark similar report unidentified signals
@related: idLibrary, idMatches, idSave, idJournal
**Unidentified** gathers unresolved reports from the wiki. To find your own saved observations, search the **Journal** for **Unidentified**.

## Compare an unknown signal | listen
Select a report and look at the waterfall shape, spacing and rhythm. If a recording is available, choose **Load sample** while online and then **Play reference**. Star the entry to return to it later.

## What does Similar report mean?
A downloaded report can resemble your audio or waterfall. Skywave limits its score to 35 out of 100 and labels it **Similar report**. The identity remains unknown. Record the resemblance in your notes and save the discovery as **Unidentified** or **Tentative**.

## Why is there no recommendation?
An unresolved report has no automatic receiver settings. If a frequency is known, choose an appropriate mode under **Listen in**. **Tune** moves the receiver, and the selected mode may produce little usable audio.

# idMatches | Possible matches
@keywords: score strength probability confidence evidence rank results no candidates top five show all compare suggestions similarity
@related: idAnalysis, idFingerprints, idUnidentified, idSchedule, modelCheck, classifier
Skywave ranks library entries by the evidence available for the current observation. **Possible matches** becomes available when you select a source. The top result is a starting point for comparison.

## Read the score
The score out of 100 measures relative support. It cannot tell you the probability that a match is correct. Read the reasons below the name to see which clues contributed.

- **Strong** starts at 75. **Possible** covers 36 through 74. **Weak** is below 36. **Similar report** marks an unresolved comparison.
- Frequency, selected mode, measured RF width, repeating intervals and tone spacing can contribute. A different mode, width mismatch or sample gaps can lower the score.
- Audio and waterfall percentages describe similarity between two patterns. Simple tones and common shapes can look alike. Signal ID’s library ranking is separate from the Core ML tests in **Training samples**.

## Compare by eye and ear | listen
Select a candidate. Compare your trace with **Wiki reference**. Each image has its own frequency and time scale, so compare shapes and rhythm before comparing apparent sizes. Use the zoom slider to enlarge both, then **Fit** to reset.

Alternate **Play capture** and **Play reference**. **Mute live Desk audio** changes the shared receiver mute setting. Turn it off again when you want to hear the Desk.

## Why are there so few suggestions?
Choose **Show all** to expand the top five and **Reset Filters** to remove restrictions. If no entry has enough evidence, try **All signals** for a manual comparison. A longer live sample or more downloaded reference files can help.

# idFavorites | Favorites
@keywords: star starred favorite favourite pin remove saved references
@related: idLibrary, idOffline, idJournal, watchlist
Favorites are shortcuts to reference entries on this Mac. Use the Journal to keep your own observations and the Watchlist to monitor a frequency.

## Add or remove a favorite | save
Open a library entry and click the star beside its name. A filled star marks a favorite. Choose **Favorites** in the Library column to see your list. Click a filled star again to remove it. The catalog entry and downloaded files stay available.

## Why is a favorite missing?
Choose **Reset Filters** to clear the search and any narrow filters. Favorites point to entries in the current catalog. If you want the image or audio available offline, load that media while online or download the library.

# idRecent | Recently viewed
@keywords: recent history last entries viewed library previous references
@related: idFavorites, idJournal, idLibrary
**Recently viewed** lists up to 30 library entries you selected on this Mac. The most recently selected entry appears first.

## Reopen a reference | listen
Select a row to view its details. Selecting it again moves it to the top of the list. Click the star if you want to keep a shortcut after the entry ages out of this list.

## Where did my observation go?
This list tracks reference selections. Choose **Journal** for saved captures. A suggestion shown automatically in Possible matches only enters your history when you select its row. **Reset Filters** clears any search hiding a recent reference.

# idAnalysis | Analyze 45 s and read measurements
@keywords: stop and compare live RF analyze freeze off dial no audio peak spacing noise signal width repeat waterfall dashed lines yellow cyan center
@related: signalID, idMatches, idRecording, idTune, idSave
**Analyze 45 s** measures fresh radio samples on a live SDR audio channel. **Stop & Compare** ends sampling early and compares what you collected.

## Capture useful audio | listen
Choose **Use Current Dial** on an ordinary live audio channel. Analysis can keep the first ten seconds of dial audio. An off-dial trace can supply RF measurements only. Replay and dedicated decoder streams do not provide live analysis.

Changing the SDR, dial or mode can interrupt the sample. If you already changed settings, choose **Use Current Dial** again. A recording or saved trace can be compared as it stands.

## Read the waterfall
- **Cyan** lines mark the estimated interval containing 99% of the measured signal energy in sampled RF or audio. A detection’s **Est. width** is a coarser waterfall estimate.
- **Yellow** marks the estimated RF center when available. Single sideband uses the suppressed-carrier dial. **Center Dial** moves the receiver if an eligible center estimate is available.
- **Focus** zooms to a narrow measured trace after sampling. **Full span** restores the surrounding spectrum.

## Read the numbers
- **Peak offset** measures how far the strongest peak lies above or below the inspected frequency. **Audio peak** is a tone frequency in the recording.
- **Peak / noise** is the peak above the estimated noise floor in dB. **Peak spacing** measures the gap between recurring peaks in Hz.
- **Last burst** is the duration of the last completed burst. **Repeat** measures the interval between starts and needs at least three regularly spaced starts.

## Why are there dashes?
A dash means too little evidence. A continuous signal may never have a repeat interval. A trace touching the analysis edge can hide its width and center. **Sample gaps** mean samples were missed. Try another observation when the whole signal is visible.

# idRecording | Load Recording
@keywords: load test recording import file audio WAV MP3 AIFF M4A FLAC analyze sample no SDR recorded in UTC
@related: signalID, idAnalysis, idMatches, idSchedule, idSave
Open **Signal ID** and click **Load Recording** in the top row to analyze a local audio file without an SDR. The original file stays intact.

## Analyze a recording | listen
1. Pick a playable audio file. Try WAV, MP3, AIFF, M4A or FLAC.
2. Enter the original dial in MHz if known. For 9580 kHz enter **9.580**. Choose the listening mode or leave **Unknown**.
3. If you know the time, check **I know the recording time** and enter the original date and time in UTC. Shortwave schedule matching needs both time and frequency.
4. Click **Analyze**. Compare the audio waterfall and suggested references. **Save Discovery** keeps the measurements and available preview in your Journal.

## What can audio reveal?
Skywave analyzes up to the first 45 seconds and keeps up to ten seconds for playback. Tone spacing and repeated bursts can be useful clues. Decoded audio cannot recover the original RF center or occupied radio bandwidth.

## Try a downloaded example
Select an entry with **Audio offline** and choose **Analyze Sample**. A match marked **Original library sample** is expected if you compare a recording to itself. Skywave limits that entry’s score to 60.

## Why can’t I analyze this file?
Use a file macOS can decode, with 1–8 channels at 8–192 kHz. Try a longer clip if the sample is very short. Leave the frequency blank or enter a value from 0.001 to 2000 MHz. If another sample is running, let it finish first.

# idTune | Tune and recommended settings
@keywords: tuning frequency list manual mode unsupported modulation listen in range apply recommended settings channel filter center dial decoder disabled
@related: desk, idAnalysis, idSchedule, idLibrary
Choose a reference to see listening options. Check the selected SDR in Receiver Desk before tuning. If a background plan is using it, choose **Pause** to free the receiver.

## Choose a frequency | listen
Use **Listed value** or the arrows for listed channels. When two values appear, choose **Two values** for separate channels or **Range** for lower and upper limits. Enter a frequency in MHz inside that range. **Use observed** restores a suitable observation frequency when available.

## Listen in and Tune | tune
Choose an audio mode under **Listen in**, then click **Tune**. Skywave uses that mode’s existing channel filter. You can listen to an unsupported modulation in an available mode, though the audio may be unintelligible. Check the chosen frequency and mode if tuning is unavailable.

## Apply Recommended Settings | tune
Check the displayed frequency, mode and filter first. **Apply Recommended Settings** tunes the receiver and remembers that filter width for the suggested mode. You can adjust it later in Receiver Desk’s **Signal Controls**. Recommendations appear only for compatible references and modes.

## Center Dial | tune
**Center Dial** tunes a nearby estimated RF center in the observation’s mode and leaves its filter unchanged. Look for it above the selected reference after live analysis. Audio recordings, clipped signals and single sideband lack this tuning correction.

## Open a decoder
Some entries offer **Open** followed by a decoder name. This opens its dedicated window. Check the frequency and receiver there before starting reception.

# idSchedule | Scheduled broadcasts
@keywords: shortwave schedule matching HFCC station UTC broadcast transmitter season radio guide
@related: shortwaveGuide, idRecording, idTune, idSave
For shortwave observations, Signal ID checks the local HFCC schedule for broadcasts within 1 kHz of the observation frequency at the recorded UTC time.

## Narrow the station list | listen
Compare the listed broadcaster, language, site and time with what you heard. If several stations share the frequency, filter by language, broadcaster or transmitter site and expand **Show all**. **Guide** opens the full schedule. A listing is a lead until you verify reception.

## Update HFCC | save
Choose **Update HFCC** while online to cache the current season. This schedule downloads separately from the Signal ID library. If a recording came from an earlier season, the current schedule may have different entries.

## Why is the schedule missing or empty?
Check the dial and UTC date, including a possible change of day from local time. Imported recordings need both values. Clear the station filter and verify the schedule season. Some transmissions have no listing.

## Listen to a scheduled broadcast | tune
For a supported row, check the frequency, mode and filter. **Apply Recommended Settings** moves the receiver and saves the suggested width for that mode. A broadcast listed at the recording time may be off the air now.

# idSave | Save or edit a discovery
@keywords: save discovery edit bookmark title notes tentative confirmed status DX logbook disabled
@related: idJournal, bookmarks, logbook, samples
Choose **Save Discovery** after inspecting a signal, or **Bookmark** on a detection in Signal Discovery. Both use the same local Journal.

## Describe what you received | save
1. Enter a name you can find later, such as **Narrow bursts near 14.074 MHz**.
2. Choose **Unidentified** for an unknown, **Tentative** for a likely match or **Confirmed** when you have verified it.
3. Add notes about timing, sounds or how you confirmed the signal. Check the media listed near the bottom and click **Save**.

Skywave keeps available measurements, suggestions, waterfall and audio excerpt. A bookmark also keeps the reception trail and strength samples. Journal status and training sample labels are separate.

## Why is Save disabled?
Give the entry a name. If **Include in DX logbook** is selected, the identification must be **Confirmed**. For an uncertain station, leave that option off. You can add the transmitter details and readability later in **Edit**.

## Edit an existing entry
Open the Journal, select the discovery and choose **Edit**. Change the title, status or notes. Edits preserve the captured media. **Cancel** leaves the stored entry unchanged.

# idJournal | Signal Journal
@keywords: journal history saved captures bookmarks find search notes export delete recordings open compare similar discovery waterfall inspector inspect waterfall zoom pan peak spacing fine span markers
@related: autoCaptures, monitorHistory, activityCalendar, idSave, bookmarks, alerts, idMatches
Open **Signal ID → Journal** or **Signal Discovery → Saved → Journal…** to review discoveries, bookmarks and automatic saves from your receivers. The list is available offline.

## Find a saved signal
Search for a name, frequency, monitoring plan, antenna profile, status or phrase from your notes. The list shows UTC times. Recordings with no known original time show the import time. In **Signal Bookmarks**, only bookmarks appear. Open **Journal** in Signal ID for the full list.

## Waterfall Inspector
Choose **Inspect waterfall** next to a saved waterfall in the Journal, a monitoring gallery or **Training samples…**. A resizable window keeps that capture open as you browse. Open another to compare captures side by side. The inspector works offline and leaves tuning, recordings, notes and labels alone.

1. Read frequency from left to right. The newest row is at the top. Move across the image for frequency, row age and relative level in dB. **Age (s)** counts back from the newest saved row. **Row** counts rows from zero when timing is unavailable. Observed duration can include activity outside the saved image.
2. Pinch or use the zoom slider, then drag to pan. **Fit** restores the whole view. Zooming enlarges the original measurements without adding resolution.
3. Click a peak to place **A**, then click another to place **B**. **Spacing** shows the absolute frequency separation, time or row separation when available, and the change in level from A to B. A third click starts a new pair. **Clear** removes the markers in the current view.
4. When a matching fine spectrum was saved, **Fine span** marks its coverage in yellow. Select **Fine spectrum** to measure the separate 128 ms snapshot in dBFS. It has its own zoom and markers. **Snap to peak** selects a nearby local maximum. Turn it off for individual bins. The snapshot may cover only part of the waterfall and comes from a different instant. Imported audio uses audio frequencies in Hz.

## Waterfalls from Background Monitoring
In **Background Monitoring → Plans → Automatic Captures…**, choose which waterfalls to save. Open a waterfall count in Live, History, Morning or the Activity Calendar to browse thumbnails. Select a capture by time, then choose **Journal entry** for its details, **Analyze in Signal ID** for its waterfall or **Review audio in Signal ID** when it includes audio.

**Tune** requires the original SDR to be selected and available. Pause its plan before tuning. Editing a capture keeps it past the plan’s optional expiry date. Deleting the Journal entry removes the saved media from all of these views. Separate Inbox clips and training samples stay in their libraries.

## Open & Compare | listen
Select an entry and choose **Open & Compare** to load its saved evidence into Signal ID. The receiver stays on its current frequency. Today’s library may give different results from **Suggestions when saved**. A **Similar discovery** link points to a nearby past observation with compatible details.

## Export a copy | save
Choose **Export** and select a destination. Skywave creates a folder with a text summary, JSON metadata and any available WAV preview and PNG waterfall. Check notes, receiver details and audio before sharing.

## What does Delete remove?
**Delete** removes the entry and its saved media after confirmation. It leaves the original imported recording and reference library intact. Export a copy first if you might want to keep the discovery.

# idOffline | Download Entire Library
@keywords: offline signal library download entire database missing images sounds update sync pause resume unavailable travel flight
@related: idLibrary, idFingerprints, idRecording, idSchedule
Prepare the Signal ID catalog, primary waterfall images and audio examples for offline use on this Mac. Skywave Help itself is included with the app and needs no library download.

## Prepare before going offline | save
1. While connected, open **Signal ID** and choose **Download Entire Library** at the bottom. Wait for the catalog and file checks.
2. Compare **To download** with **Available space** and review any unavailable files. Click **Download Entire Library** in the sheet to start. If only catalog entries changed, choose **Update Catalog**.
3. When finished, select a reference with **Audio offline** and try **Play reference**. Look for a saved image too.

## Keep browsing while files download | background
Choose **Hide**, then **Show Progress** to return. Leave Signal ID open. **Pause** keeps completed files. Choose **Resume** when ready. If you close Signal ID, reopen the download sheet and check again. Skywave skips files that are already current.

## What does Update Library do?
**Update Library** refreshes the catalog. The bulk download checks media too, including unidentified reports. Full wiki pages, secondary attachments and raw I/Q files remain outside the collection. Use **Update HFCC** separately for shortwave schedules.

## Why are some files missing?
Expand the unavailable files list and run **Check for Updates** when online to retry. Some entries lack images or audio, and some links may be broken. If a saved Ogg file won’t play on macOS, choose **Show Ogg file in Finder** to open it with a compatible player.

# idFingerprints | Local fingerprints
@keywords: indexing fingerprint image audio waterfall similarity skipped files progress rebuild pause resume
@related: idOffline, idMatches, idRecording, modelCheck
A fingerprint is a compact description of a reference sound or waterfall. Click **Fingerprints** at the bottom of Signal ID to review the local index. While it is being built, the button shows **Indexing**.

## Include more references | background
Load a reference image or choose **Load sample** while online. For broader coverage, download the library. Skywave indexes the saved files on this Mac. **Pause indexing** leaves completed work in the cache. **Resume indexing** picks up remaining work. **Rebuild fingerprints** recalculates them from the local files.

## How does comparison work?
Skywave compares up to ten seconds of capture audio with up to 45 seconds of each indexed reference. It also checks trace shapes and timing against indexed images. Comparison runs locally. Similar patterns can occur in unrelated signals, so check the other evidence too.

## Why are the counts different?
An entry can have both an image and a sample, or neither. Very short recordings, unsupported formats and low-contrast images can be skipped. Wait for a library transfer to finish or pause it before rebuilding. If the cache could not be saved, comparisons remain available for this session.
