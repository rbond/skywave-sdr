# start | Find your way around Skywave
@keywords: home offline getting started tutorials how to learn instructions help user guide first steps without radio aircraft flight
@related: desk, waterfall, live, explorer, signalID, monitoring, activityCalendar, glossary

Use **Signal Discovery** to find activity across a range. Use **Signal ID** to investigate one signal. Both open from the Receiver Desk sidebar on your Mac.

## Explore without an SDR
Everything in this guide is on your Mac. Choose a topic in the sidebar or press **⌘F** to search for a control or a term. Press Return to open the top result. **Expand all** opens every answer in the current article.

- **Review saved training samples** in Signal Discovery → Saved → Training samples…. You can compare examples, play saved clips and skip uncertain captures.
- **Review a previous night** in Signal Discovery → Combined report. Open a frequency to inspect the saved evidence.
- **Practice identification** in Signal ID → Load Recording with a local file. You can also try Analyze Sample on a reference with downloaded audio.
- **Review your discoveries** in Signal ID → Journal. Saved captures stay available when the radio is disconnected.

These activities use what you already have. Downloading new reference material or refreshing broadcast schedules needs a connection.

## Find a signal you can barely hear | listen
1. Start listening in Receiver Desk. For shortwave broadcasts choose **Shortwave AM**.
2. In **Signal Discovery → Explorer**, choose **Use capture** and **Apply range & detect**. On shortwave, enable **Shortwave Hunting Mode** to include persistent weak carriers.
3. Open **Live**. Look for a trace that returns or holds steady. Select the row and choose **Identify** to inspect it, or **Watch** to follow future activity.
4. Use **Bookmark** to keep the evidence. Choose **Tune** separately if you want to move the dial and listen.

## Pick the right tool
- **Receiver Desk → Explore** helps you choose how to listen at the dial.
- **Signal Discovery → Explorer** sets the range and rules for detection.
- **Watchlist** follows frequencies in the current capture.
- **Background Monitoring** runs plans on an available SDR. Choose **Monitor this band** in Live or Explorer to prepare a draft. **Overnight** and **Band Patrol** are presets in **New plan**.
- **Activity Calendar** shows which channels were active at each local hour. Select a background channel and hour to review saved waterfalls.
- **Insights** compares your setups and finds patterns. **Shortwave** adds broadcast schedules and a DX logbook.
- **Signal ID** ranks possible matches. **Training samples** lets you review examples for a separate machine learning experiment.

## Get help while working
Choose **Help** or the question mark beside the control. The panel describes that screen and can show a snapshot of what was happening when you opened it. Reopen it after changing your settings for a fresh explanation.

**Open Full Guide** opens a separate window. Searching and following related topics only change what you read. They never tune, record or change a running session.

# desk | Explore a listening mode
@keywords: Receiver Desk modulation AM shortwave broadcast radio FM NFM WFM amateur unclear signal suggestion decoder listen as USB LSB recommended settings EQ equalizer bass treble speech music soft highs replay
@related: squelch, waterfall, monitorLive, explorer, idTune, signalID, glossary

Use **Explore** in Receiver Desk when you can see a transmission and want to work out how to listen. It examines the signal at the dial. For discovery across many frequencies, open **Signal Discovery → Explorer**.

## Try a suggestion
1. Center the signal on the dial and give the display a moment to settle.
2. Check the reason beside **Listen as**. **Suggested** uses spectral clues. **Pinned** draws on saved station information.
3. Choose **Apply** to use the suggested decoder, or select one yourself. The listening mode changes at this frequency. Audio can pause while the receiver switches.
4. **In use** means the current decoder already matches the suggestion.

## AM, shortwave AM and other listening modes
- **AM** suits many medium-wave and shortwave broadcasters. Broadcast AM and Shortwave AM both recover amplitude modulation. Their tuning ranges and station tools differ. Choose **Shortwave AM** for shortwave schedules and carrier hunting.
- **NFM** means narrow FM, common on voice channels. **WFM** means wide FM, used by FM broadcast stations.
- **USB** and **LSB** listen to the upper or lower sideband. Try the other sideband if voice sounds distorted, then fine-tune.

## Adjust the playback equalizer | listen
Choose **EQ** beside volume. Try **Speech** for voices, **Music** for broadcasts or **Soft highs** for a gentler treble. Choose **Flat** to reset all five bands to 0 dB. Drag a slider up to boost a band or down to cut it. **Auto trim** lowers the input level by the largest boost.

Switch EQ off to compare with the original sound. The sliders keep their positions. Each SDR keeps its own settings until you quit. EQ affects live audio and Replay on this Mac. It leaves recordings and shared audio unchanged. On iPhone, adjust your own sound in **Radio → Listen on iPhone → Equalizer**.

## Why does it say Unclear signal?
The analyzer needs steady energy around the dial. A carrier alone, a brief burst, noise or several overlapping signals may leave too little evidence. Check the center frequency, wait for the next transmission or try the modes manually. A suggestion cannot confirm a station or decode arbitrary digital audio.

# squelch | Manual and adaptive squelch
@keywords: Receiver Desk live spectrum signal controls channel filter squelch threshold margin headroom noise floor hiss static quiet mute weak fading signal AM FM USB LSB SSB shortwave CB NOAA weather Explore
@related: desk, detection, live, waterfall, glossary

Squelch quiets the radio between transmissions. It can also hide a weak station. Start with **Off** while tuning, especially on a fading shortwave signal.

## Quiet a channel | listen
1. In **Receiver Desk**, open **Live Spectrum & Waterfall → Signal Controls → Channel Filter**.
2. Under **Squelch**, choose **Adaptive**. Start with **Margin** at **6 dB** and listen through a gap in the conversation.
3. If static keeps breaking through, raise the margin a little. If you lose parts of words, lower it or switch to **Off**.

In NOAA Weather, Aviation Weather and HF Aviation, choose an SDR source and click **Squelch** beside the receiver picker. NOAA alerts, recording and live transcription still receive audio when squelch closes.

## Which setting should I use?
- **Off** is the default. You hear the channel continuously.
- **Manual** works well when noise is steady. **Threshold** sets how far the signal must rise above the surrounding spectrum noise to open the audio, from **1 to 35 dB**. On a quiet channel, raise the threshold just until the static stops, then check the next transmission.
- **Adaptive** tracks the channel's background as it changes. **Margin** sets the extra signal strength needed to open the audio, from **1 to 20 dB**.

Interference can still open the audio. Squelch cannot clean up hiss while someone is speaking. Try **Noise Reduction** if available.

## Why can I see a signal but hear nothing?
Switch squelch **Off** to check for a weak signal. The waterfall, Signal Discovery and decoder inputs keep working even when squelch silences playback. To change which signals appear in Live, use **Signal Discovery → Explorer → Detection**.

## Which modes share my setting?
Skywave saves squelch for each receiver and listening mode. **Explore** uses the mode selected under **Listen as**. Two-way FM modes share a setting on each receiver. CB AM has its own. **Reset Filters** leaves squelch alone.

For ordinary listening, squelch works in analog RTL-SDR and SDRplay modes, including NOAA Weather and single sideband. The Mac and Skywave Remote hear the same squelched audio. You can adjust it in **Signal Controls** on supported versions of Skywave Remote. HD Radio and dedicated digital modes have no listening squelch. External radios keep their own hardware settings. **Listen Along** in Background Monitoring uses separate Mac playback and bypasses Desk squelch.

# waterfall | Freeze and inspect the waterfall
@keywords: where is freeze button resume zoom fit wide capture rtl sdrplay detect signals live spectrum detections list boxes right click marker history identify signal here
@related: desk, monitorLive, autoCaptures, live, detection, signalID, idAnalysis, glossary

In **Receiver Desk**, select **Live Spectrum & Waterfall**. Frequency runs across the display. Each new row adds another moment in time. A line that stays in one place can reveal a persistent signal even when audio is weak.

## Why is this waterfall read-only?
If **Manage Plan** and **Pause** appear, Background Monitoring controls the receiver. The dashed line marks the current dial. Choose **Listen Along** in the plan to hear that dial. To freeze, tune or identify a signal live, pause the plan and start ordinary listening. To inspect a saved waterfall, open **Signal ID → Journal**.

## Where is Freeze? | listen
Look at the right end of the waterfall toolbar beside the waveform button. **Freeze** holds this picture for inspection. **Resume** returns to the moving display. Receiver audio and live detection can continue while the picture is frozen.

Use the magnifiers to zoom and **Fit** to restore the available span. Zoom only changes the display. Change the monitored frequencies in **Signal Discovery → Explorer**.

## See more stations in Studio | listen
Choose **Spectrum → Wide Capture** for the selected SDR and leave tuner bandwidth on **Automatic**. Turn it on before playing a station. Changing capture during playback restarts reception, clears replay history and requires HD Radio to lock again. The setting lasts until you quit Skywave.

With **Fit** at 94.9 MHz, SDRplay shows 89.9–99.9 MHz. Signals near the amber edges can be weaker. RTL-SDR shows 93.62–96.18 MHz. Narrow services open at their own band limits. Zoom out to see surrounding frequencies.

Hover over a live waterfall trace to preview the frequency. Click to tune and start a fresh waterfall. Only measured frequencies within the current service are selectable. Detection uses the narrower decoder input. To inspect a detection box, choose **Freeze** first.

## Inspect without tuning | listen
Right-click a trace and choose **Identify Signal Here**. The waveform button inspects the dial frequency. With **Detect Signals** on, select a marked detection or open the numbered list and pick a live or recent entry.

A frozen image can supply a frequency and picture. A saved detection can also carry coarse measurements. Fresh analysis needs a live source. An ordinary click on unmarked live spectrum can tune the receiver.

## Understand the detections list
Choose the numbered list beside **Detect Signals** to review active and recent detections and change **Sensitivity**. Higher sensitivity can reveal weak activity and more noise.

**Clear history** removes recent detections from this list. Saved journal entries and reports remain. **Signal Discovery & Spectrum Explorer…** opens the discovery workspace. Select **Explorer** to change your monitoring range.

# savedDiscovery | Saved discoveries without an SDR
@keywords: saved discoveries without a receiver offline mode no SDR connected no USB unplug disconnected reconnect check for SDRs local archives training samples journal watchlist guided review
@related: samples, guidedReview, combined, receivers, idJournal, activity, patterns, compare, history, logbook

Open **Signal Discovery → Saved** on your Mac. Skywave opens this view automatically when no receiver is available. You can return here with an SDR connected. Opening saved data leaves the live receivers and plans alone.

## Review saved data
- **Training samples…** opens the entire local library, including captures made outside overnight sessions. Use **Guided review**, **Readiness**, **Dataset quality**, **Model check** and **Train & compare** here. **Review** beside a session filters the samples to that run.
- **Sessions** lists archived Signal Discovery timers by local start time. For current background sessions, choose **Monitoring** at the top of Signal Discovery. Choose **Morning report** beside a session to view the combined report for that morning. Use **Combined report** to browse other dates.
- **Journal…** opens saved discoveries. **Bookmarks…** narrows the list to saved bookmarks. **Signal ID** lets you browse cached references or load a recording.

## Browse activity and history
**24 hours**, **Watchlist** and **Alerts & saves** show the selected receiver’s saved records. The 24-hour window rolls forward even when the SDR is unplugged. Choose **Patterns** for a listening location or **Compare** for two periods. **Shortwave history** uses a saved setup. **DX logbook** uses your journal. Select **Refresh** for a new snapshot of each list.

## Return to a receiver
Connect the SDR and choose **Check for SDRs** or **Receiver Setup**. Once a receiver appears, choose **Receiver** or **All receivers**. Skywave keeps the saved view open until you switch. For live collection use **Receiver → Watchlist → Training samples…**. You can still review an open training sample if its receiver disconnects. Live detection, tuning, recording and changes to watches require an available SDR.

# receivers | Choose and monitor receivers
@keywords: follow desk select in desk all receivers disconnected no SDR multiple radios RTL SDRplay remote phone detect stop all
@related: explorer, live, profiles, monitoring, monitorHistory, patrol, combined

Open **Signal Discovery** from the Receiver Desk sidebar. Each physical SDR can have its own detection settings, watchlist, activity and monitoring plans. The journal can contain discoveries from several radios.

## Follow the Desk or stay with one SDR
Use **Receiver → SDR → Follow Desk** to follow the radio selected in Receiver Desk. Choose a named device to keep inspecting that radio while listening to another. **Select in Desk** brings it forward for tuning or live Signal ID.

With no SDR, Skywave opens **Saved**. Review samples and past activity here or choose **Combined report**. After connecting a radio, click **Check for SDRs**, then choose **Receiver** or **All receivers**.

## Run several receivers | background
1. Start listening on each SDR in Receiver Desk.
2. Open **All receivers**. Use **Detect** on each receiver you want to follow. Each row links to Live, Explorer and Watchlist.
3. **Monitor this band** prepares an editable background plan for that SDR. Review it in **Plans**. Stop playback on the assigned SDR before enabling the plan.
4. **Stop all live detection** asks for confirmation and leaves monitoring plans alone. Pause individual plans in Background Monitoring.

## Why is one radio unavailable?
A phone-controlled radio, a scan, a dedicated decoder or a disconnected device can prevent selection. Check the message under that SDR. For live discovery, use a Mac-controlled listening stream. A temporary USB identity may change after reconnecting.

# live | Live signals
@keywords: last seen fading intermittent recently lost persistence disappear weak signals watch bookmark record ignore no matching signals identify tune peak
@related: watchlist, explorer, detection, waterfall, idAnalysis, bookmarks, filters

**Signal Discovery → Live** shows detections for the selected receiver. The live count tracks signals present now. The list can also keep recently lost signals so you have time to inspect them.

## Where are Watch and Bookmark?
Select a frequency in the left list. **Watch** is beside the frequency at the top of the detail pane. It adds that frequency to this receiver’s Watchlist. Choose **Watching** to remove it.

**Bookmark** beside the reception trail opens a journal draft. Add notes and save to keep a record of this observation. You can both watch the frequency and bookmark a particular sighting.

## Last seen and Persistence | listen
**Now** means the signal is present. A missing signal first shows **Fading**, then **Recently lost** after five seconds if your persistence setting keeps it that long. **Last seen** shows the age of the last detection.

Choose **Persistence** above the list to keep missing rows for up to two minutes. A nearby returning peak can reuse the row and selection. Two returns within 30 seconds can show **Intermittent**. **Off** drops missing rows immediately. Retained rows never add time to reports or trigger fresh alerts.

## Read the evidence
**Peak** measures how far the signal rises above the estimated noise floor. The trail and reception score combine relative strength, stability and time detected. A steady line can also be interference. A possible library match, schedule or similarity score is a clue to investigate.

## Identify a trace | listen
**Identify** opens Signal ID for this detection. A faded signal uses the last saved trace. If the row disappears, use **Follow live signals** or check the recent detections list in Receiver Desk.

## Tune and listen | tune
**Tune** moves the selected receiver to the suggested channel or observed frequency. Check the proposed mode. Unsupported modulation can leave you listening in the existing mode. **Apply Recommended Settings** can also change saved filters.

Select the SDR in Receiver Desk first. Finish any active Signal ID operation and pause any plan using this receiver before tuning.

## Record 10 s and why recording can be disabled | save
Recording needs a live signal at the dial, supported receiver audio and an available recorder. After tuning, wait for a fresh detection. Choose **Record 10 s** to save audio and a waterfall in the journal. **Stop & Save** finishes early.

## Why did the list go empty?
Clear **Frequency or signal** and turn off **Scheduled only** if shown. Check **Detect Signals**, the receiver and the Explorer range. Try higher sensitivity or reduce the minimum duration. Bursts can end before the next update.

**Ignore…** excludes that frequency for this receiver and location. Undo an exclusion under **Insights → Filters**.

# explorer | Spectrum Explorer
@keywords: start end range bandwidth MHz slice use capture apply range detect tune disabled outside capture reset listening location coordinates any band UHF
@related: detection, live, watchlist, overnight, profiles, desk, glossary

In **Signal Discovery → Explorer**, choose which frequencies to monitor inside one SDR capture. The current range affects Live, watches and the next fixed session. You can monitor supported bands even without a broadcast schedule.

## Use capture and Apply range & detect | listen
1. Start live listening in Receiver Desk. Check **SDR capture** for the available boundaries.
2. Choose **Use capture** to fill both boxes, or enter a smaller range in MHz, lowest first. For example, 4.830 to 4.850 covers 20 kHz around 4.840 MHz if your SDR can see that span.
3. Choose **Apply range & detect**. The active range label changes and detection starts. Open **Live** to see results.

Editing the boxes alone leaves the current range in effect. **Reset** removes the custom range and follows the receiver service again.

## Tune to a different range | tune
Enter both bounds, select **Tune mode** and review the frequency on **Tune to**. The button can start the receiver, change its mode and tune once to cover the requested range. Detection starts with that range. The tuner offset can put the dial away from the midpoint.

To alternate between ranges, use **Background Monitoring → Plans → New plan → Band Patrol**. A fixed range stays in one capture.

## Why is Apply unavailable?
- Check that Start is below End and both values use MHz. The entire range must fit your SDR, antenna input and current live capture.
- If the range falls outside the capture, use **Use capture** to stay here or **Tune to** to move. A very narrow range may be smaller than one spectrum bin.
- Replay and dedicated ADS-B or AIS reception cannot supply a live listening spectrum. Check **Background Monitoring → Live** for plans using this receiver.

## Location and detection settings
Choose a **Profile** for the kind of channels you expect. **Sensitivity**, minimum duration and peak grouping affect which signals reach Live. See **Detection settings** for a quick tuning recipe.

For local information, enter decimal latitude and longitude and choose **Apply**, or use **Use My Location**. **Clear** removes the current fix. Manage saved positions in **Insights → Profiles**. Nearby airport and repeater hints depend on available local data.

## Automatic saves | save
The switches here also appear in Watchlist. During live detection, automatic watched and strong signal recordings need tuned audio. Unknown signals can leave a waterfall from elsewhere in the capture. Background plans have their own **Automatic Captures…** settings. They can save watched, strong or unidentified waterfalls away from the dial.

# detection | Detection settings
@keywords: noise floor weak signal false positives sensitivity low normal high minimum signal duration threshold grouping suppress peaks detection profiles shortwave hunting mode
@related: explorer, live, squelch, filters, profiles, bestBets, glossary

Open **Signal Discovery → Explorer → Detection** to balance weak-signal discovery against noise. Change one control at a time and watch the same range in Live.

## Find a weak signal with Sensitivity | listen
Start at **Normal**. If you see a faint trace, try **High**. The basic threshold drops from 12 dB to 8 dB above the estimated noise floor. **Low** raises it to 17 dB for busy or noisy bands.

On **Shortwave AM**, enable **Shortwave Hunting Mode** to look for persistent carriers and check schedules. The toggle itself leaves the dial in place. A carrier can be visible before speech becomes intelligible.

## Choose a detection profile
**Automatic** follows the listening mode. **General spectrum** looks for activity and local library clues. **Shortwave hunting** checks carriers against active schedules on Shortwave AM.

**Amateur radio**, **Aviation**, **Marine**, **Railroad** and **Broadcast FM** add different channel, directory or station hints. A profile affects recognition. Use Receiver Desk to change the audio decoder.

## Reduce brief or duplicate detections
Increase **Minimum signal** to require longer activity. Set it to zero to include short bursts. **Suppress local noise peaks** reduces likely noise. **Group weaker neighboring peaks** can combine energy near a stronger transmission. Turn grouping off to investigate close neighbors individually.

These settings affect discoveries, alerts and reports. The raw waterfall may still show extra peaks. Review **Insights → Filters** for ignored frequencies and interference rules.

## What happens if I turn off Detect Signals?
Turning detection off stops live training collection and shortwave hunting on this SDR. To stop a scheduled plan, use **Pause** in Background Monitoring. To hide a disappearing row sooner while continuing to monitor, change **Persistence** in Live instead.

# watchlist | Watchlist and automatic saves
@keywords: where is Watch button watching add remove watched frequencies automatic saves monitoring alert play sound audio recordings on dial disabled
@related: live, alerts, idJournal, autoCaptures, monitoring, explorer, arrivals

A watch tells Skywave to look for a frequency inside the current capture. For live detection, keep Receiver Desk open and listening. For a background plan on the same SDR, enable **Watched frequencies** in **Automatic Captures…**. Monitoring continues with the Desk closed. Adding a watch leaves the dial where it is.

## Add or remove a watch | save
Choose a result under **Live**, then click **Watch** at the top right of its detail pane. Or open **Watchlist**, enter a frequency in MHz such as 4.840, optionally name it and choose **Add**. Adding a new watch enables detection.

Use the minus button beside a watch or choose **Watching** on its Live result to remove it. A bookmark keeps a journal entry independently of your watches.

## Record watched signals on the dial | save
Under **Watchlist → Automatic saves**, enable **Record watched signals on the dial**. The same switch is in Explorer. Tune to the watched frequency if you want audio. A watch elsewhere in the capture can still alert you.

A watched signal needs about a second of activity and supported audio. Skywave can save up to ten seconds of tuned audio. Open **Alerts & saves** to review the result. Live automatic saves start off at launch. Background plans keep their saved capture settings.

## Sample strong or unknown signals | save
**Sample strong signals on the dial** needs five seconds at least 12 dB above noise. **Journal unknown signals lasting 5 s** can save a waterfall even away from the dial when there is no reference, schedule or channel hint.

The same frequency can be saved automatically once per 30 minutes. Live detection allows 30 automatic clips and 100 traces per launch. Scheduled plans have their own limits.

## Why did I get no alert?
Enable **Play a sound for alerts**. Watches need activity in the monitored range for about a second. A continuing signal does not repeatedly alert. A minute of absence allows a new alert.

**Alert for scheduled shortwave broadcasts** adds schedule-based alerts. Check **Shortwave → Arrivals** for additional filters.

# activity | 24 hours
@keywords: utc time grid row heading activity history heatmap brightness samples column blank hour copy report
@related: live, alerts, history, report, glossary

**Signal Discovery → 24 hours** shows a rolling view of activity on this receiver. Each row is a frequency group. Columns show UTC hours, oldest on the left and the current hour on the right.

## Read a cell | listen
Check the UTC clock above the grid. The outlined column is the current hour. Hover over an hour for its date and over a cell for the number of samples.

Brighter cells mean more detections. **Peak** is the strongest margin above noise. Frequencies are grouped to 1 kHz and sampled roughly once a second. Multiple samples can come from one long transmission.

## Why are some cells blank?
The receiver could have been elsewhere, off or between patrol visits. An empty cell alone cannot establish that a station was silent. For timed sessions check coverage in **Morning report**.

## Copy report
**Copy report** puts a text summary on the clipboard, including busiest hours, peaks and suggestions. It becomes available after activity or an event. Use **Alerts & saves** for individual journal captures.

# alerts | Alerts & saves
@keywords: sound notification events saved audio recording clip trace waterfall open in signal ID missing entry
@related: watchlist, idJournal, activity, filters, arrivals, overnight

Open **Signal Discovery → Alerts & saves** for recent events on this receiver. Times are shown in UTC. Some entries announce activity. Others link to a saved capture.

## Open in Signal ID | listen
Choose **Open in Signal ID** beside a saved item to load its journal data for review. Save any current observation you want to keep first. If analysis or an import is in progress, wait for it to finish.

An alert without a saved capture has no Open button. If a journal item was deleted, its event can remain visible until the list rolls over.

## Why are there no recordings?
Check **Watchlist → Automatic saves**, the monitored range and the dial. Audio requires a supported live receiver on the signal. A waterfall can be saved from elsewhere in the capture. Time limits, repeated captures, an occupied recorder and storage limits can prevent another save.

## Find older discoveries
The activity view keeps recent events for the last 24 UTC hours, up to 250 entries. For older saved material open **Signal ID → Journal** or use **Combined report** for a saved session.

# glossary | Radio glossary
@keywords: RF SDR FFT I/Q SNR dB dBFS UTC HFCC MHz gain waterfall spectrum bandwidth antennas carrier modulation propagation confidence DX
@related: desk, waterfall, detection, explorer, idMatches, modelCheck

Use these terms to read measurements, compare receivers and understand what a detection can tell you.

## SDR, RF, dial and bandwidth
**SDR** means software-defined radio. **RF** is radio frequency. The **dial** is the frequency you listen to. The **capture** is the wider range the receiver can see at once. **Bandwidth** is the width of a signal or filter. One MHz is 1,000 kHz or 1,000,000 Hz.

## Spectrum, waterfall, FFT and I/Q
A **spectrum** shows energy by frequency. A **waterfall** stacks spectrum rows over time. An **FFT** breaks a short recording into frequency bins. A very narrow transmission may occupy a single bin, so its exact width can be unresolved.

**I/Q** is a pair of measurements that preserves amplitude and phase for later processing. A waterfall image or a decoded audio clip cannot reconstruct the full original I/Q capture.

## Gain, noise floor, dBFS and SNR
**Gain** amplifies receiver input. Too much can overload the receiver. The **noise floor** estimates background energy. **dBFS** measures level relative to digital full scale. A reading of −50 dBFS is stronger than −80 dBFS.

**SNR** means signal-to-noise ratio. Skywave’s **Peak above noise** is the difference between a peak and the estimated background in dB. Use it to compare nearby signals. Measuring transmitter power requires other information.

## Carrier, modulation and sidebands
A **carrier** is a steady radio component. **Modulation** carries information by changing a radio wave. AM changes amplitude and FM changes frequency. **USB** and **LSB** use the upper or lower sideband. A carrier alone may produce no intelligible audio.

## UTC, HFCC, propagation and DX
**UTC** is a common time standard. Shortwave broadcast schedules and Signal Discovery’s 24-hour activity columns use UTC. The Activity Calendar, monitoring plans and patrol windows use local time. **HFCC** provides seasonal shortwave broadcast schedules.

**Propagation** describes how a signal travels from transmitter to listener. Time, band and location all affect reception. **DX** refers to distant reception. A schedule match makes a station a candidate. Check audio or other evidence before confirming it.
