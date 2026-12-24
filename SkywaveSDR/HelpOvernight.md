# monitoring | Background Monitoring
@keywords: create manage plans new plan monitor this band Channels Band Discovery scan SDR spare receiver schedule paused start launch relaunch overlapping conflict automatic notifications
@related: monitorLive, autoCaptures, monitorHistory, overnight, patrol, activityCalendar, profiles, combined

Open **Workspace → Background Monitoring → Plans** on the Mac. Choose **New plan**, a preset and the SDR. Select the antenna profile you are using in Receiver Desk or Signal Discovery. Both windows share that choice.

## Which preset should I use?
- Choose **Channels** to visit known frequencies in turn. Add channels, pins or a range with a tuning step. A single channel stays tuned. Longer lists can miss short calls between visits.
- **Band Discovery** looks for several signals at once. Try **2 meters** for 144–148 MHz. Choose **Preview** to see each slice of the band. The receiver stays on one slice or rotates through several, normally spending eight seconds on each plus tuning time. Discovery exclusions and learned noise rules apply.
- **Overnight** starts a one-time draft from the SDR’s current tuning and Explorer range when available. You can change the dates or repeat daily.
- **Band Patrol** visits ranges in sequence. Set each range’s visit length, optional fixed dial and local time window under **Customize patrol visit**. Check the mode on any saved patrol that Skywave imported.

## Monitor this band | background
In **Signal Discovery**, choose **Monitor this band** in Live, Explorer or All receivers. Apply range changes in Explorer first. Review the new draft in Plans. This shortcut leaves ordinary playback running. Free the SDR before the plan starts.

From **Activity Calendar**, choose **Monitoring**. From **Signal Discovery → Monitoring**, choose **Manage Plans**. You can use the same receiver for several plans with separate schedules.

## Set the schedule | background
1. Choose **Continuous**, **Once** with dates, or **Daily** with local times. A daily end earlier than the start crosses midnight. One plan can end at 07:00 and another start at 07:00 on the same SDR.
2. Set **Threshold** in dB above the noise floor. Lower it for weaker signals. Choose **Background** for silence or **Listen Along** for playback in Receiver Desk.
3. Review **Automatic Captures…** if you want waterfalls, recordings or training samples. These start off. **Notify on activity** is separate. Skywave limits alerts to one per minute per SDR and one per 15 minutes on the same channel.
4. Choose **Save paused** to keep the plan for later, or save and enable it. Review **Live** to see whether the SDR is receiving or waiting.

## Filter DC spikes
**Filter DC spikes** is on by default for Band Discovery, including existing plans. A receiver can produce a thin line at the center of its spectrum, which may be different from the dial. Skywave looks for a persistent, isolated peak there in the high-resolution spectrum. It keeps the original spectrum visible and withholds suspected spikes from activity, alerts, Journal and training captures. The Activity Calendar skips masked checks at the affected frequency. Other signals remain eligible.

On a silent, automatically tuned single slice, Skywave may move the RF center once during startup if the full range still fits and dial recording is off. A line that reappears at the new center suggests a receiver artifact. A real station can still appear at the original frequency. Fixed dials, Listen Along and rotating scans keep their planned tuning. Channels and the coarse broadcast FM display do not use this filter.

**Live**, **History** and **Morning** show the affected center and filtered checks. A narrow real carrier can also sit at the center. If in doubt, compare with another tuning or turn off **Filter DC spikes** for that plan. Skywave leaves existing captures, reviews and exclusions unchanged.

## Why is the plan waiting?
Check **Live** for the receiver and reason. A plan waits for a disconnected or busy SDR. End ordinary playback, a phone session or a decoder using that SDR. If another enabled plan overlaps, change the schedules or pause one. For a patrol, the plan and at least one range must be inside their time windows.

**Activity History → Off** pauses all plans. Choose **Automatic** or **Monitoring Only** to collect activity. **Keep Mac awake** prevents idle sleep during monitoring. Leave Skywave running and the Mac awake for a future start.

## Why did monitoring resume on launch?
Skywave resumes enabled plans when their schedule allows. Closing a window leaves monitoring active. Choose **Pause** to release the receiver and keep the plan disabled across launches. A finished or missed one-time plan stays disabled until you choose new dates. Removing a plan leaves its history and saved media available under their own retention rules.

# monitorLive | Live monitoring and Listen Along
@keywords: listen along live monitoring audio hear no sound volume mute speaker Receiver Desk read only reserve tuner view in desk controls remote phone operation hold rotating next band countdown training samples collected
@related: monitoring, autoCaptures, monitorHistory, waterfall, desk, activityCalendar

Open **Background Monitoring → Live** to see enabled plans, receiver status, current tuning, spectrum, waterfall and recent signals. Select **Manage plan** to change a plan or **Pause** to free the receiver.

## When will the receiver switch to the next band?
**Operation** shows **Hold** when the receiver stays on one tuning. **Rotating** means the plan moves between tunings. **Next band** counts down to a different range. **Next slice** means the next tuning covers another part of the same range. **Window ends** appears when the schedule ends before the next move. Channel scans show **Variable** because signals can extend a visit.

## How many training samples have I collected?
**Training** shows whether the plan collects training samples. **Samples** and **Waterfalls** count training samples and Signal Journal waterfalls saved during this session. **Audio previews** counts saved off-dial training previews. Tuned audio and Journal clips have separate settings. **Off** means previews are disabled. A zero means none have been saved yet. Silent background plans can collect previews.

Changing the antenna profile or reaching 24 hours starts a new session with fresh counts. Opening Live leaves the receiver’s countdown unchanged.

## Hear a plan in Receiver Desk | listen
1. In **Plans**, choose **Listen Along** and save the plan. A new plan defaults to silent **Background** playback.
2. When the plan is receiving, choose **View in Desk** from Live or select the monitored SDR in Receiver Desk. The dashed line marks the dial. On a band sweep, you hear that dial as it moves. A signal elsewhere in the waterfall can be outside the audio passband.
3. Adjust the plan’s volume or mute in either window. Closing Receiver Desk silences all plans while monitoring continues. Reopening the Desk allows unmuted plans to play again.

## Why is the receiver read-only?
The plan controls tuning. Switching the Desk to another SDR leaves the plan running. To tune manually, **Pause** the plan and select the SDR for ordinary listening. For later analysis, enable waterfall captures and open a saved entry in Signal ID.

## Why is there no sound?
Check that the plan is receiving, **Listen Along** is selected, Receiver Desk is open and the plan is unmuted. Volume and mute belong to this plan. Playback uses the Mac and bypasses ordinary Desk squelch. Skywave Remote cannot listen to the monitored stream. Muting or closing the Desk leaves opt-in capture settings unchanged.

# autoCaptures | Automatic Captures
@keywords: automatic captures record watched strong unidentified unknown waterfall screenshots audio clips disk storage free space expiration expiry retention raw I/Q training
@related: idJournal, monitoring, monitorHistory, watchlist, samples, activityCalendar, monitorLive

In **Background Monitoring → Plans**, open **Automatic Captures…** for your plan. All options start off. Choose what to keep or select **Turn all off**, then click **Apply to plan** and save the plan. Existing captures stay in their libraries.

## Save waterfalls in the Signal Journal | save
Choose **Unidentified signals**, **Strong signals** or **Watched frequencies**. Add watches under **Signal Discovery → Watchlist** for the same SDR. An unidentified signal has no matching reference, schedule or known channel hint. Strong signals need at least 12 dB above the noise floor.

A detection needs at least five seconds of activity. Within a session, Skywave can save the same frequency and mode once every 30 minutes. A short visit or a signal below the plan threshold can leave activity without a saved waterfall.

Open **Signal Discovery → Saved → Journal…** or **Signal ID → Journal**. Waterfall counts in Live, History, Morning and Activity Calendar lead back to the same entries. Select **Journal entry** to edit or export a capture. Choose **Analyze in Signal ID** or **Review audio in Signal ID** to inspect it.

## Where does recorded audio go? | save
- For **Channels**, choose **Record audio on active channels** to save clips in **Transmission Inbox**. A session’s clip count opens those recordings. Inbox storage limits apply separately.
- **Band Discovery** can attach up to ten seconds of audio to a Signal Journal waterfall. Choose **Record watched signals** or **Sample strong signals**. To target a frequency, set **Dial MHz** on the range. Signals away from the dial can leave a waterfall without audio.
- **Listen Along** controls playback. You can record with the Desk closed or listen with recording off.

## Collect classifier training samples | save
Enable **Collect training samples**. Tuned audio, off-dial previews, fine spectrum detail and raw I/Q are separate choices. Some require a compatible live stream. Raw I/Q can include other signals within the receiver span. Open **Signal Discovery → Saved → Training samples…** for the separate training library.

For a **Band Discovery** plan, you can also choose **Save decoder-confirmed digital samples**. Check the list of matching USB dials below the switch. Apply the changes and save the plan. Skywave checks standard FT8, FT4 and WSPR USB dials inside the current range using the same SDR stream, even if the listening mode is LSB. For 40 m FT8, include 7.074–7.078 MHz. A single tuning can stay put. When rotating, allow at least a minute per tuning for FT8 or FT4 and four minutes for WSPR. The usual eight-second visit is too short. The plan keeps its schedule.

This option needs the matching WSJT-X helper and a compatible 2.048 MHz receiver stream. It adds local processing. Each complete UTC recording can yield one isolated, resolved signal. Tuning, profile changes and gaps discard incomplete recordings. The **Samples** total in **Live** includes these separate digital captures. See **Training samples** for how to review them.

## Set storage limits and expiry | save
Scroll to **Storage**. Per session the defaults are 100 waterfall-only saves and, for Band Discovery, 30 Journal clips. Each limit accepts 0–500. Zero disables that kind of save. **Keep free on disk** defaults to 2 GB and accepts 1–100 GB.

Journal captures stay until deleted unless you enable **Expire unedited Journal captures**. The initial choice is 90 days. Choose 1–3,650 days for new captures. Saving an edit keeps that entry. Activity History, Inbox recordings and training samples have independent limits.

# monitorHistory | Monitoring history
@keywords: history background sessions coverage and noise floor five minute intervals 5 minute gaps interruptions highlights visits missing checks clips report saved waterfall history
@related: report, combined, monitoring, activityCalendar, autoCaptures, idJournal, samples, profiles

Open **Background Monitoring → History** or **Signal Discovery → Monitoring**. Filter by Channels or Bands and search for a plan, SDR or antenna profile. Select a session to see its actual tuning, coverage and detections. **Morning report** compares sessions across receivers.

## Read coverage and noise floor
Move over a five-minute interval to read the average noise floor and missing time. Gray shows coverage and orange marks missing time, including tuning and settling. Cyan tracks noise in dBFS. Green shows active time for Channels or checks with signal for Band Discovery. One transmission may span many checks.

Expand **Band patrol** to compare range visits, coverage and checks. Consecutive slices within a visit count together. Expand **Interruptions** to see gaps and reasons. Older sessions with totals only have no detailed chart.

## Review a detection
Use the waterfall count to open saved Signal Journal entries, the clip count for Transmission Inbox or the training sample count to filter the training library. A channel’s clip count narrows results by frequency and mode. **View session** in the Inbox returns to the linked session while its history remains available.

## Why did one plan create several sessions?
Changing the antenna profile starts a new session. A continuous run also starts a new session after 24 hours. Each session retains the first 2,048 distinct signal entries. Activity History keeps sessions for 90 days by default. Journal entries, recordings and training samples can outlast a session or expire separately.

# overnight | Overnight monitoring
@keywords: start timed session monitor any band UHF VHF HF fixed frequency timer laptop screen saver sleep keep awake recording disabled copy Background Monitoring plan schedule
@related: monitoring, patrol, monitorLive, autoCaptures, monitorHistory, report, explorer

Open **Workspace → Background Monitoring → Plans**. Overnight and Band Patrol are presets in **New plan**. You can run them at any time of day. Existing Signal Discovery reports remain in **Combined report**.

## Start an overnight session | background
1. Choose **New plan → Overnight** and select the SDR. Check the name, receiver, antenna profile, tuning and threshold. Add a range if the receiver has no current tuning.
2. Review **Once** and its local start and end dates. Choose **Daily** for a repeating window. For example, 20:00 to 07:00 runs across midnight. Choose **Continuous** to run whenever the receiver is available.
3. Choose **Background** for silent monitoring or **Listen Along** to hear the plan’s current dial with Receiver Desk open. Review **Automatic Captures…** before enabling the plan.
4. Choose **Save paused** to keep the plan for later, or save and enable it. Check **Live** for the first measurements. Free the SDR from any other listener or decoder before the scheduled start.

## Start from a live band | background
Use **Monitor this band** in Signal Discovery. In Explorer, apply any edited range first. Review the draft in Plans. This shortcut leaves the original receiver playing until you stop playback. Plans follow the current antenna profile for that SDR.

## Can the display sleep?
**Keep Mac awake** prevents idle system sleep while monitoring. Display sleep still works. Leave Skywave running and the Mac awake for a future start. **Listen Along** lets you change volume and mute in Live and Receiver Desk. Closing the Desk silences playback and leaves the plan running.

## Why won’t it start?
Plans wait for a busy or disconnected SDR. Enable Activity History, check the scheduled window and confirm the selected SDR can tune the range with its current antenna input. If another enabled plan on the same SDR overlaps, change the times or pause one plan.

## End session and review results | save
**Pause** releases the SDR and keeps the plan. A finished or missed one-time plan stays disabled until you choose new dates. Open **History** for one session or **Morning** to compare receivers.

# patrol | Band patrol
@keywords: Edit plan scan five bands two minute test local windows custom dial MHz shifts waiting schedule retune migration saved patrol
@related: monitoring, overnight, monitorHistory, autoCaptures, explorer, report, combined

Choose **Background Monitoring → Plans → New plan → Band Patrol**, then select an SDR. Each range has its own visit length, dial and optional time window. You can miss short calls between visits.

## Recover saved patrols
When an SDR is available, Skywave copies its compatible saved patrol into Plans once. The copy is paused. Check the mode, schedule and antenna before enabling it. Older custom patrols used the Desk’s mode without saving it. The original settings remain available through **New plan → Band Patrol** if you need to review or fix a range.

## Try a two-minute patrol | tune
1. Choose **New plan → Shortwave presets**, select a suitable SDR and choose **Two-minute test**.
2. Review the start and end times and free the receiver. Save and enable the plan before the start.
3. Check **Live** as the SDR visits both bands, then **History → Band patrol** for visits, fresh reception and checks. The **Five shortwave bands** preset offers a longer rotation.

## Build a custom plan | save
Choose **Range** or edit an existing row. Set the mode and MHz limits. Under **Customize patrol visit**, choose 1–1,440 minutes. Leave **Dial MHz** blank for automatic tuning. A fixed dial must be inside the range and cover it in a single receiver capture.

Use **Preview** to check the slices. A wide range divides its visit time among slices, with at least eight seconds per slice. A single slice stays tuned while eligible. Tuning takes additional time.

## Why did patrol pause or stop?
**Limit to a daily window** uses local 24-hour HH:mm times. A range runs only when both its window and the plan schedule are open. A closing window can shorten a visit. If all windows close, the SDR is released until the next eligible window. **Pause** disables the plan until you enable it again.

# report | Morning report
@keywords: session so far read results monitoring gaps missing quiet coverage noise floor recurring unknowns yesterday audio waterfall interrupted checklist
@related: monitorHistory, reportDetail, reception, combined, overnight, samples, readiness, profiles

Open **Background Monitoring → Morning** or **Signal Discovery → Combined report**. Choose the date and receiver. Use **History** to review one background run, including its antenna, settings, peaks and first and last detections.

## Read the chart
In Morning, expand **Coverage and noise floor** on a new background run. In History, the chart is already open. Move over a five-minute interval to read the values. Coverage counts fresh receiver time. Missing time includes tuning and settling. Expand **Interruptions** for recent gaps. A lower dBFS value means a lower noise floor. Compare similar gain, receiver and antenna settings.

For Channels, activity measures observed time. Band Discovery counts spectrum checks with a signal. A single transmission can span many checks. Expand **Band patrol** for visits, covered time and checks per range. Consecutive slices within one visit count together. Older runs with totals only have no detailed chart.

## Find a promising frequency | listen
Review **Morning highlights** for strong or frequent signals. Band comparisons use earlier observations on the same receiver, setup and mode. A high peak alone cannot identify a broadcaster.

Choose a waterfall count in Morning or History to review the associated Signal Journal entries. Use **Journal entry** to inspect a discovery or open it in **Signal ID**. A channel’s audio count opens **Transmission Inbox**. Activity Calendar also links matching waterfall captures from a channel’s hour. Saved media can expire independently of the report.

## Training contribution
Choose the training sample count beside a background session to review that run. The count reflects original saves. For older Signal Discovery reports, **Training contribution** compares original saves with examples still in the library.

## Fix a saved antenna or location | save
For an archived Signal Discovery timer, use **Correct historical profile…** beside the recorded setup. Review changes before applying them. Choose the current antenna profile separately for future monitoring.

## Copy or find reports | save
Choose **Copy report** or **Save…** for the selected morning and receiver. The folder button shows archived Signal Discovery reports when available.

# reportDetail | Review a frequency
@keywords: captured waterfall review audio tune disabled watch watching frequency detail activity confidence overlap journal
@related: report, reception, watchlist, signalID, combined

Select a frequency or highlight in an archived Signal Discovery session under **Combined report**. Opening the details leaves the receiver where it is.

## Check the evidence | listen
Read the observed duration, number of appearances and peak dB above noise together. A long, repeated signal offers more evidence than one isolated peak. Schedule matches are possible broadcasters. Select **Reception history & station matches…** after the session ends for a fresh check against the local schedule.

## Inspect a saved capture
Choose a time in **Captures covering this frequency**. A nearby trace can include several signals. **Open in Signal ID** or **Review audio** loads the saved discovery there. Finish any active Signal ID analysis first.

No overlapping waterfall? The report tracks detections even without a journal save. Check your automatic saves and storage limits. Training samples are separate.

## Watch | save
**Watch** adds the frequency to the receiver’s watchlist. **Watching** means it is already there. Remove it in **Watchlist**.

## Tune | tune
**Tune** changes the dial and uses the report’s receiver mode. Select the original SDR in Receiver Desk and wait until monitoring has ended. Reports from an unavailable receiver remain readable with tuning and watching disabled.

# reception | Reception history & station matches
@keywords: HFCC recheck exact frequency candidate schedule matches only broadcaster site UTC visit chart bars reception
@related: reportDetail, report, bestBets, samples

Open **Reception history & station matches…** from an archived Signal Discovery report or its frequency details to see when a signal appeared and which shortwave broadcasts fit those times.

## Compare visits | listen
The mint bars show each patrol range’s active share of monitored time. Select a frequency to see cyan bars for the share of sampled observations with a detection on each visit. Visit starts use local time.

Choose a training sample, when available, to inspect its waterfall. Older reports can outlast the detailed history or samples on disk.

## Recheck HFCC
**Recheck HFCC** reads the schedule stored on this Mac. It compares exact shortwave frequencies and retained observation times. **Matched at** uses UTC. A shared frequency may have several candidates. The original report stays unchanged.

If the cache is missing, use **Update HFCC** in Shortwave while online, then recheck here. Older reports may have fewer timestamps. A missing listing alone tells you little about the signal.

## Restore missing rows
Turn off **Matches only**, clear the search and choose **All bands** when shown. Frequencies outside shortwave can have activity and visit history without HFCC matches.

# combined | Combined report
@keywords: morning all receivers multiple SDR offline disconnected yesterday earlier archived sessions noon compare copy refresh save Background Monitoring Channels Band Discovery clips
@related: monitorHistory, monitoring, receivers, report, reportDetail, reception, readiness, profiles

Open **Signal Discovery → Combined report** or **Background Monitoring → Morning**. Both show background plans and earlier Signal Discovery reports across SDRs, even after you unplug the radios.

## Find a night
1. Choose **Morning**. Sessions that start between local noon and the next noon share the date of the following morning. For example, Monday evening and early Tuesday appear under Tuesday.
2. Select **All receivers** or one SDR. Compare each session’s setup, mode, coverage and gaps.
3. Search for a frequency, plan, signal or receiver. Select a background frequency to open its session in **History**, or a timed session’s frequency to inspect its captures.

## Compare results
**Frequencies** counts each frequency once across sessions. Each ranking keeps the sessions separate. **Channels** ranks visits with a signal. **Band Discovery** ranks checks with a signal. A single transmission can span many checks. Timed sessions rank by time observed. Coverage combines received and missing time across SDRs, so simultaneous listening counts time on each radio.

Choose a background session’s clip count for its recordings in **Transmission Inbox**. The count beside a channel narrows the list to that frequency and mode. Clips can expire separately from session history.

## Correct an earlier setup | save
Under a completed Signal Discovery timer, select **Correct historical profile…**. Use the start time to distinguish multiple sessions from one radio. The correction applies to linked records for this session only. Live collection continues with the profile selected in **Insights → Profiles**.

## Compare training contributions
For archived Signal Discovery sessions, **Training contribution** shows current library totals and breaks them down by run. Use **Review samples…** beside a receiver to inspect its captures, including after disconnecting it. Copying a checked report includes the latest library totals and check time. Archived reports keep their original save counts.

## Refresh, copy or save
**Refresh** rereads local archives. Running sessions update while you watch. If nothing appears, check the morning and receiver selection, then clear the search. Live detection alone leaves this list empty.

**Copy report** and **Save…** include all rows for the selected morning and receiver, even when search hides some. Background sessions follow Activity History retention. Save a text copy to keep them longer. The folder button opens archived Signal Discovery reports in Finder.

# samples | Training samples
@keywords: decoder confirmed training samples FT8 FT4 JT9 WSPR RTTY MFSK collect while detecting overnight training library capacity full storage maximum fine spectrum labels review queue decision confirm reject recordings audio raw IQ I/Q FFT disk space
@related: autoCaptures, guidedReview, readiness, quality, modelCheck, retraining, synthetic, glossary, classifier

Open **Signal Discovery → Saved → Training samples…** to review the whole library without an SDR. For live collection, go to **Receiver → Watchlist → Training samples… → Samples**. For scheduled collection, turn on **Collect training samples** under the plan’s **Automatic Captures…** and apply the changes. The collection controls apply to the named SDR. The session picker filters saved samples across receivers.

## Collect while detecting | background
Enable **Collect while detecting** and run **Detect Signals** on a live receiver. After five seconds of activity Skywave can save a waterfall, measurements and setup information locally. Collection works during ordinary detection too.

## Save decoder-confirmed samples | save
On the Mac, choose **Save decoder-confirmed training samples** before starting **Digital Modes Activity Map**, **WSPR Propagation Map** or **Amateur RTTY**. For a scheduled band plan use **Automatic Captures** instead. Phone-initiated sessions and imported files do not collect these samples.

FT8, FT4 and WSPR require a successful decode in the same complete UTC slot. A live JT9 decode supplies an **MFSK** example. RTTY supplies a two-tone **FSK** example only after a six-second check of both tones, character framing and text. RTTY has no checksum, so inspect doubtful results. Even a successful decode can be skipped if nearby signals overlap, the trace is weak or the recording ends early.

Skywave saves a narrow waterfall measured from that recording, with the receiver profile, dial, time and decoder evidence. It discards the training audio and leaves the message out of the sample. Three-second previews, frequency matches and classifier hints cannot confirm a sample. Existing captures keep their reviews.

Choose **Show → Decoder confirmed** to inspect the results. Change **Family** or the verdict and click **Save review** to correct a decision. The original decoder evidence remains visible. Training a local model is a separate action under **Train & compare**.

## Choose optional media | save
For live detection, click **Media options…** in **Samples**. For a monitoring plan, choose the media under **Automatic Captures… → Collect training samples**. These choices apply to future captures. You can set them before starting collection. Each option starts off and works independently.
- **Fine spectrum** saves a narrow plot from a temporary I/Q buffer. Move over the plot to inspect frequency and level. A retune or incomplete buffer can leave a waterfall without a fine plot.
- **Dial audio** can save up to three seconds from a signal on the tuned channel. Use **Play audio** during review.
- **Off-dial audio** tries to save up to three seconds from a detection elsewhere in this receiver’s live span. It uses a temporary I/Q buffer and the current analog listening mode. The receiver stays on its channel. Enable both audio options to cover both cases.
- **Raw I/Q** stores up to 128 KiB from the full receiver span and can include other signals. Leave this off to keep only the fine plot when using **Fine spectrum**.

## Review a sample | save
1. Choose a session and select a trace. **Guided review** starts with more evidence. **Review queue** keeps one usable trace per unconfirmed group. Turn off **Show hints** to inspect a sample without the model result.
2. Choose **Confirmed** for a family you recognize or **Rejected** for a proposed label you can rule out. Use **Family** to fill in a supported name or enter a classification. Leave uncertain samples **Unreviewed**.
3. Add notes and click **Save review** before changing rows. Each decision affects only that sample. **Delete…** removes it and its media after confirmation.

## Why aren’t more samples appearing?
Ordinary detection collects at most once per minute per SDR and skips the same frequency group for 30 minutes. Decoder collection can add up to one example per minute for each mode and dial. Check **Refresh**, the search and **All samples**. Journal entries are separate.

## What happens when the training library is full?
All receivers share **10,000 samples** or **4 GiB**, whichever comes first. Two SDRs running ordinary detection for ten hours can add up to 1,200 samples. Decoder samples count toward the same limits. Audio and raw I/Q use more space. Check the library totals and the plan’s free-space reserve before starting.

Skywave keeps older samples when the library fills. For a backup, choose **Samples → Open folder** and copy the Training folder in Finder. **Export dataset…** includes only eligible examples and omits the original media. If needed, use **Delete…** on unwanted examples, then re-enable collection.

# guidedReview | Guided signal review
@keywords: guided review compare learn compare waterfalls family AM SSB modulation skip restore skipped evidence hints unknown audio off-dial audio receiver tuning uncertainty low confidence known noise interference
@related: samples, classifier, readiness, modelCheck, idOffline, desk, shortwaveGuide

Open **Signal Discovery → Saved → Training samples… → Samples** with or without a receiver. Choose **Show → Guided review** if you came from a report. Start with a trace that has extra evidence. You can explore the entire screen without saving a label.

## What should I review first?
**Guided review** puts unreviewed samples with useful audio, fine spectrum or a saved station hint near the top. It picks a usable waterfall per group and skips repeated images and groups with a usable confirmation. The small line beneath the date tells you what is available. **Review priorities** instead favors gaps in the training set. **All samples** includes repeats, previous decisions and captures with quality issues.

## Read the evidence | model
Read across the waterfall for frequency. Look for a central line, matching activity on both sides or two lines taking turns. Check **Fine spectrum** when available. A few wide columns can hide a much narrower structure. A strong signal or a good schedule match can still be ambiguous.

Choose **Inspect waterfall** to keep the original rows open in a resizable window. Hover to read a point, zoom and drag to pan, or click two peaks to measure their spacing. Yellow guides show **Fine span** when the separate fine spectrum is available. See **Signal Journal** for the time axis and marker controls. Opening another capture leaves the first window available for comparison.

**Show hints** displays the bundled Core ML result and any saved identification clue. An uncalibrated score describes the model’s preference among its training families. It does not give the probability that you received a particular station. **Unknown** means the model declined to suggest a family. The question mark beside the score opens the classifier walkthrough.

On shortwave, **Schedule** shows a saved HFCC clue or checks the cached season within 1 kHz at the capture time in UTC. A listing indicates a planned broadcast. It cannot tell you which station reached your antenna. If Core ML suggests FM alongside a shortwave listing, compare AM as well and skip when the evidence is inconclusive.

## Compare and learn
Choose **Compare & learn**. Pick a family under **Compare with** to see your capture beside an identified waterfall from the local Signal Identification Wiki library when available. **Enlarge** opens a bigger comparison. A clearly marked synthetic example can stand in for missing images. The time and frequency scales can differ. Browsing examples leaves your review untouched.

- **AM** often has a steady central carrier and similar activity to either side. For a typical shortwave broadcast try Shortwave AM in Receiver Desk.
- **SSB** voice often clusters on one side with gaps between words. USB and LSB both belong to SSB. Shortwave is a frequency range and can carry many signal types.
- **NFM** often appears as narrow bursts of voice. **WFM** can occupy a much broader channel, as in FM broadcasting. Check the scale before comparing widths.
- **FT8**, **FT4** and **WSPR** have distinct tone spacing and timing. Use **MFSK** for other multi-tone frequency shift keying such as JT9. Multiple audible pitches alone can also be several unrelated stations. Leave the family unreviewed if unsure.
- **FSK** here means two tones that alternate, as in RTTY. **Carrier** means a steady line without detectable modulation. A weak AM station can also look like a single line.
- **Noise / interference** is a separate control. Only confirm interference you can independently recognize. An unfamiliar signal, silence or a rejected label is insufficient.

## Listen or tune | tune
**Play audio** plays a saved clip locally. Check the listening mode and whether it came from the dial or an off-dial preview. An unsuitable decoder may produce garbled sound. **No clip** means there is no playable recording. Enable **Media options… → Dial audio** and **Off-dial audio** for future collection.

Off-dial previews need a compatible live analog stream at 2.048 million samples per second and room for the channel inside its span. A retune, a short buffer or an edge detection can leave only the waterfall. These clips stay in the training folder. The watched and strong signal journal recorders still use the dial.

**Tune…** lets you choose a listening mode and explicitly tune the original SDR to the observed frequency. It can start listening. Select that SDR in Receiver Desk first. Wait for any timed session, recording, replay or phone use to end. What is on air now may differ from what was captured.

## Decide or skip | save
Choose **Family** only when you have independent evidence. Set **Confirmed** for a recognized family or **Rejected** for a specific label you can rule out. **Save review** writes your decision for this sample. No model prediction, reference choice or schedule hint fills the classification field. Notes are optional.

Choose **Skip** if you are unsure. It leaves the saved sample untouched. **Restore skipped** brings skipped rows back. Changing the session, filter or search also resets skips. If you have unsaved edits, Skip asks before discarding them. Save edits before changing rows.

# readiness | Training readiness
@keywords: CNN readiness dashboard neural network 1000 goal family progress signal diversity coverage collection suggestions review priorities missing bands controls noise interference low contrast training contribution
@related: samples, quality, retraining, modelCheck, classifier, report, combined

Open **Signal Discovery → Saved → Training samples… → Readiness**. The dashboard uses all receivers and sessions, including samples outside an overnight run. Opening it leaves your labels and radios alone.

## What counts toward 1,000?
The ten signal families each have a goal of 100 usable confirmations. The bars show actual counts. AM example 101 stays available for training or testing, but adds no credit toward another family. The total includes captures reserved for testing. This collection goal helps plan an experimental convolutional neural network (CNN). It cannot predict accuracy. The current classifier uses boosted trees and can train before you reach the goal.

**Excluded confirmations** opens reviews with an unsupported label, conflicting labels, repeated inputs, quality problems or unsuitable resolution. **Dataset quality** also checks whether individual waterfall files can be exported.

## What should I collect next?
**Collection suggestions** lists the largest family gaps first. For each missing family Skywave suggests a search window with fewer confirmed examples of that family. These are possible places to look. A signal inside a suggested range still needs identification. The suggestions leave the dial and patrol plan unchanged.

**Dataset diversity** compares all saved captures with usable confirmations, including controls. Switch between receiver, antenna, frequency range, signal margin above noise and local time. The app uses saved profile labels and the Mac’s local time zone. If a label is wrong, choose **Correct historical profile…** in that receiver’s morning report, then refresh the library. A band with one strong station can have many saves but little variety.

## Review priorities
Choose **Review priorities** to open unreviewed traces in **Samples**. The list alternates between frequency ranges and favors new channels, gaps in coverage and less represented setups or conditions. It skips repeats and selects one example per session and frequency group. Use **Show → All samples** to see the full selection.

## Confirm noise or interference | save
Use **Low contrast** to inspect faint, unreviewed traces. A weak signal may still be genuine. If you can independently recognize noise or interference, choose **Family → Noise / interference**, select **Confirmed**, then click **Save review**. Leave uncertain captures **Unreviewed**. Rejecting one label does not establish noise.

**View controls** shows usable controls. They teach the model when to decline identification and count separately from the 1,000 signals. Controls can include low-contrast traces with real variation. Flat, clipped or malformed captures still fail. **Model check → Your captures** reports how often the model correctly answers **Unknown** for these controls.

# quality | Dataset quality
@keywords: training dataset export JSON duplicates held out labels conflicts quality notes unusable waterfall session groups review samples exportable disabled
@related: samples, readiness, retraining, modelCheck, synthetic, classifier

In **Training samples… → Dataset quality**, check whether your selection contains distinct, usable examples. A saved waterfall needs a reliable label before you can use it for a comparison.

## Choose what to review
**Review samples** picks one clear, usable trace per session and frequency group without a usable confirmation. Samples outside timed sessions are grouped by UTC day. An empty queue can coexist with unreviewed repeats. See them under **Samples → Show → All samples**.

Choose an archived Signal Discovery session to see how many saved samples fell in each range. Overlapping ranges can include the same sample. A journal trace in an original report can exist independently of this library.

## Why is Exportable lower than Confirmed?
**Quality notes** lists problems such as missing or clipped waterfalls. Only usable confirmations with a label qualify. Skywave holds back repeat images, repeats in the same group and conflicting confirmations. Review conflicting labels independently. A warning about an optional audio file alone still allows a usable waterfall through.

## Export dataset | save
**Export dataset…** writes eligible examples from the selected scope to local JSON. The file includes labels, the confirming decoder mode where applicable, normalized 32 × 32 waterfalls, measurement scale, sample and session identifiers and frequency groups. Audio, raw I/Q, review notes and profile names stay in the library. Exporting leaves the model unchanged.

For a better evaluation, collect examples of each family across independent sessions.

# classifier | How the Core ML classifier works
@keywords: SkywaveModulation v2.0 Apple Create ML CoreML machine learning AI model prediction inference boosted decision trees feature engineering unknown confidence threshold AM depth slider sidebands synthetic accuracy training CPU neural engine waterfall classifier
@related: synthetic, modelCheck, retraining, samples, quality, idMatches, glossary

Skywave looks at the shape of a waterfall and asks which family of signals it resembles. A steady line might be a bare carrier or an AM broadcast whose sidebands are too faint to see. Try changing the modulation depth to see why the distinction matters.

## Try the waterfall experiment | model
Start at **0%** and move the AM depth slider toward **100%**. Watch for energy appearing on both sides of the center line. Choose a signal from the menu to compare eleven other examples, including FT4, FT8, WSPR and MFSK.

These are recorded predictions from **SkywaveModulation v2.0**. The slider steps through 51 simulated waterfalls. It works offline and leaves your receiver and recordings alone.

## Why does 48% depth give Unknown?
Modulation depth describes how much the AM signal varies. The scores alongside the waterfall describe the model’s choices. These numbers answer different questions.

- At **0%**, the example has a steady carrier. Up to **26%**, the model still picks Carrier, even though modulation is already present.
- From **28% to 48%**, Skywave returns **Unknown**. At **30%**, Carrier scores about **0.763**. That passes the score check, but its lead of **0.534** falls short of **0.55**.
- At **48%**, AM leads with about **0.609** and Carrier scores **0.387**. Both the top score and the lead fall short.
- At **50%**, AM scores about **0.803** and leads by about **0.610**. Skywave accepts AM. It continues to do so through 100% in this example.

Those transition points belong to this simulation. Noise, fading and receiver settings can change how much of a real broadcast you see.

## Which signals can Skywave recognize?
The model learns ten signal families and a control category. Look for these clues as you compare the examples.

- **AM** often shows a steady center carrier with energy on both sides.
- **NFM** is narrow frequency modulation. Look for activity confined to a relatively narrow channel.
- **WFM** is wide frequency modulation, such as broadcast FM. Check the frequency span under the image. Each picture fills the same space on screen.
- **SSB** combines upper and lower sideband signals. Energy tends to concentrate on one side.
- **FSK** here means a signal switching between two distinguishable tones, including RTTY.
- **Carrier** is a persistent, relatively steady line with little visible modulation.
- **FT4** shifts among four tones about 20.83 Hz apart.
- **FT8** shifts among eight tones 6.25 Hz apart. Multiple stations can appear side by side.
- **WSPR** beacons use four tones only about 1.46 Hz apart. A wide view can make one look like a carrier.
- **MFSK** covers other signals that shift among several tones, including JT9.
- **Other** includes noise, interference and simulated patterns outside those ten families. If Other wins, Skywave displays **Unknown**.

An **Unknown** result can also mean the evidence was ambiguous. A digital prediction describes a shape. For example, an **FT8** prediction means the trace resembles simulated FT8. A successful decode provides separate evidence of the mode. Hearing several tones alone cannot distinguish one multitone transmission from several stations.

## From antenna to 29 measurements
1. The SDR supplies I/Q samples. An FFT separates the signal into frequency bins. Successive spectra form a waterfall. Frequency runs left to right, the newest row is at the top and color shows relative strength.
2. Skywave crops a saved trace, estimates its background and contrast, and normalizes it to **32 × 32** pixels. This helps compare weak and strong versions of similar shapes.
3. Skywave calculates **29 measurements** using those 1,024 values and the frequency scale of the original crop. This step is called **feature engineering**. The developer chooses what to measure. Training learns which combinations help separate the families.

For example, **occupiedHz** represents occupied width, **pairedEnergy** measures energy on both sides of a peak, **peakPersistence** tracks how often that peak is present and **peakSpacing** describes the distance between peaks. Other measurements capture asymmetry, drift, motion, contrast and changes in width.

The prediction uses only those measurements. For decoder-validated examples, Skywave first builds a narrow waterfall from the received signal. The decoder text and mode, notes, station names, absolute frequency, receiver mode, schedules, location, optional fine spectrum, audio and raw I/Q files stay out of the feature vector.

## How machine learning uses boosted decision trees
Imagine one tree asking whether a signal is narrow, then whether its peak is steady. Another might examine sideband energy. Each branch compares one measurement with a learned threshold. A leaf contributes to a family’s score.

**Gradient boosting** builds trees in stages. Each stage learns from the errors of the preceding ones. The bundled v2.0 model combines **506 trees** across eleven categories, with **46 trees per category**, **14,440 nodes** and a maximum configured depth of five.

One real split compares **peakGap** with about **0.442**. This measurement describes the strength difference between the main peak and a second peak farther away. That split contributes one part of a much larger decision.

## What do Apple’s frameworks do?
**Accelerate** helps compute spectra. **TabularData** organizes the measurements and known family labels into columns. **Create ML** trains the boosted trees and saves the learned rules in a model file. The source model is about 478 KB.

**Xcode** compiles the model into the Mac app. When you open **Model check**, **Core ML** runs it on this Mac’s CPU. Applying a trained model to an example is called **inference**. This version runs without the GPU, Neural Engine or an internet connection. **SwiftUI** displays the results.

Skywave supplies the radio measurements and makes the final acceptance decision. Receiver Desk’s Explore suggestions, live detection and Signal ID library rankings run separately. Skywave Remote receives no classifier data.

## When does Skywave decline a prediction?
The top category must score at least **0.75** and lead the runner-up by at least **0.55**. Skywave also checks the width in Hz of each stored waterfall column before resizing.

- **WSPR**, **FT8** and **FT4** need columns no wider than their tone spacing, about **1.46**, **6.25** and **20.83 Hz** respectively. **MFSK** accepts up to **100 Hz** per column. A 250 Hz waterfall cannot resolve any of these. Zooming or adding a single fine spectrum does not change its resolution.
- **FSK** and **Carrier** accept up to **1,000 Hz** per column. **AM**, **NFM** and **SSB** require **100 to 1,000 Hz**. **WFM** accepts **100 to 8,000 Hz**.
- All supported inputs, including controls, must fall within **0.25 to 8,000 Hz** per column.

When any check fails or **Other** wins, Skywave returns **Unknown**. This is called **abstention**. Try the Other example. Even a score above 0.98 produces Unknown because that example represents a control.

These scores have yet to be calibrated on real receivers. A score of 0.95 by itself cannot establish a 95% chance of a correct identification.

## How was the model trained?
Skywave’s radio simulator generated **1,200 examples per category**, for **13,200 training examples**. It varied signal level, noise, drift, fading, modulation depth, frequency deviation, keying speed, nearby signals and receiver resolution. The simulated samples went through spectrum analysis and waterfall preparation.

The simulator knew which family it generated. Learning from examples paired with known answers is called **supervised learning**. Every training example in v2.0 was synthetic. Real equipment and propagation can produce patterns the simulator missed.

## How accurate is it?
Each test used **2,000 target signals** held apart from training and **200 separate controls**. Unknown counts against a target signal. For a noise or interference control, Unknown is the desired response.

- **Held out** had 1,831 correct (91.55%), 33 incorrect and 136 Unknown. Skywave rejected 198 of 200 controls (99%).
- **Changed conditions** varied fading, interference, drift and other settings. It had 1,695 correct (84.75%), 48 incorrect and 257 Unknown. Skywave rejected 194 of 200 controls (97%).

Each family had 200 targets per test. For example, Skywave recognized 199 of 200 simulated FT8 signals in **Held out** and 184 in **Changed conditions**. In the first test, it also called four other MFSK signals FT8. Open **Model check → Synthetic tests** and select a family for its full breakdown.

The two tests share the same simulator. The mix of families and examples changed in v2.0, so the overall rates cannot establish an improvement over v1.0. **Accuracy on real receivers remains unverified.**

## Does Skywave learn from my recordings?
The shipped model stays fixed. Confirmations help you evaluate it. Saving a label or exporting a dataset never retrains the model or uploads a recording.

1. Open **Signal Discovery → Watchlist → Training samples…** and enable **Collect while detecting**.
2. Review known signals under **Samples** before revealing predictions. Confirm only a family you can independently verify. Keep uncertain examples unreviewed.
3. Check **Dataset quality**, then open **Model check → Your captures**. Compare correct, incorrect and Unknown outcomes. Only eligible confirmations with supported labels count.
4. Use **Synthetic tests** to inspect individual families. Collect observations across separate sessions, receivers and conditions before drawing conclusions about your own reception.

To train a separate model using confirmed waterfalls, choose **Train & compare**. Skywave saves the new model and its results on this Mac. **Model check** continues to use the bundled version.

# modelCheck | Model check · Your captures
@keywords: Core ML machine learning classification classifier accuracy compared zero 0 usable unreviewed preview predictions no comparable confirmations unsupported labels unknown
@related: samples, quality, retraining, synthetic, idMatches, classifier

Open **Training samples… → Model check → Your captures** to compare the bundled classifier with your own reviews. It runs locally and leaves tuning, saved labels and Signal ID rankings unchanged. To train a separate model, open **Train & compare**.

## Why does Compared show zero? | model
**Unreviewed preview** counts usable traces awaiting a decision, including repeats. **Targets compared** requires exportable confirmations in the ten supported signal families at a suitable frequency resolution. Confirmed controls appear separately. You can have hundreds of previews and zero comparisons.

1. Choose **Review samples** or open **Samples**. Confirm only a family you recognize, then **Save review**.
2. Check **Dataset quality** for exclusions. Choose the same session when returning to **Model check**.
3. Use **Show predictions** after your independent review. It shows guesses across the remaining unreviewed traces. These never become labels automatically.

## Which labels work?
Use **AM**, **NFM**, **WFM**, **SSB** (including USB or LSB), **FSK** for two-tone frequency shift keying such as RTTY, **Carrier**, **FT4**, **FT8**, **WSPR** or **MFSK** for other verified multitone modes. Plain FM is ambiguous. Keep an accurate digital label even if a coarse waterfall cannot qualify for comparison.

## Read the results
**Targets compared** includes **Correct**, **Incorrect** and **Unknown**. **Controls compared** lists recognized noise and interference examples. **Correctly rejected** counts Unknown responses on these controls. **False identifications** counts controls mistaken for real signals. **Unsupported labels** counts otherwise exportable labels outside these families. Keep accurate labels even when unsupported.

The model uses waterfall shape and frequency scale. Fine spectrum, audio, schedule listings and tuned mode stay outside the model. Interference, limited resolution and ambiguous patterns can lead to **Unknown**. Even a confident prediction can be wrong.

# synthetic | Model check · Synthetic tests
@keywords: machine learning Core ML synthetic signals offline demonstration simulated test controls generated training benchmark held out classifier examples
@related: modelCheck, retraining, quality, samples, classifier

In **Training samples… → Model check**, select **Synthetic tests** to explore the bundled model without collecting or labeling a signal. The tests and examples are part of the app and work offline.

## Read the test results | model
**Held out** uses generated examples kept separate from training. **Changed conditions** varies audio, fading, drift and interference. The table shows results from the bundled test report. Changing the selected receiver session leaves these numbers unchanged.

- **Correct**, **Incorrect** and **Unknown** cover the target signal families.
- **Controls rejected** counts noise and interference examples where the model answered **Unknown**. That is the desired outcome for these controls.

## Inspect one family
Above each waterfall is the generated family. Below it is this Mac’s prediction for that example. **Other** shows a control. Select a trace to see how all generated examples of that family were classified in each test. Select it again to hide the breakdown.

## What can I conclude?
These tests show how the model handles simulated signals. Real antennas and local interference can produce different patterns. Use **Your captures** with independent confirmations to measure performance on received signals.

# retraining | Train & compare
@keywords: retrain retraining local model candidate confirmed captures Create ML v2.1-local holdout test night compare performance train disabled review samples
@related: samples, readiness, quality, modelCheck, classifier, synthetic

Open **Signal Discovery → Saved → Training samples… → Train & compare**. Build a separate model on your Mac to see whether your confirmed waterfalls improve recognition. Training starts only when you request it. **Model check** keeps using the bundled model.

## Prepare examples
1. Choose **Review samples**. Inspect the waterfall and any supporting evidence before revealing predictions. A dial setting or station suggestion alone cannot establish the modulation.
2. For a signal you can identify, use **Family**, choose **Confirmed**, then click **Save review**. Leave uncertain examples **Unreviewed**.
3. Check **Dataset quality** for conflicting labels, repeated images and unusable traces. Return to **Train & compare** to check the counts across all receivers and sessions.

## Why can’t I train yet?
You need at least one exportable confirmation at a suitable resolution. Choose **AM**, **NFM**, **WFM**, **SSB** (including USB or LSB), two-tone **FSK**, **Carrier**, **FT4**, **FT8**, **WSPR**, **MFSK** or a known **Noise / interference** control. Ordinary 250 Hz columns cannot resolve the four multitone families. Above 1,000 Hz per column only WFM and confirmed controls qualify. See **How the Core ML classifier works** for all scale limits.

## Retrain the model on this Mac | save
Click **Train & compare**. Create ML trains **v2.1-local** from 13,200 simulated examples plus the eligible captures assigned to training. It uses the waterfall shape and frequency scale. Audio and raw I/Q stay out of the model. Nothing is uploaded.

**Open model folder** shows the selected saved comparison. Each completed run has its own folder under **Training/Models**, including the model and **Comparison.json**. Running the comparison leaves your reviews and receiver settings alone.

## Which night is reserved for testing?
Each night runs from local noon to the following noon. Skywave groups sessions from all receivers by the night they started. With two or more nights of eligible confirmations, it sets aside the most recent one. Both models face the same examples from that night. With only one night, all eligible captures go into training and the comparison uses the two synthetic tests only.

## Read the comparison | model
Compare **Correct**, **Incorrect** and **Unknown** on the same test. An Unknown counts as a miss for a known signal. For a noise or interference control, Unknown is the desired rejection. Check whether fewer wrong predictions came at the cost of more Unknowns.

A single night or one signal family gives limited evidence. Try observations from different nights and reception conditions before drawing conclusions.

## Training history
Select a **Run** in **Training history** to review a previous experiment. The results show the selected model alongside the bundled classifier. When the tests match, the change in local accuracy is shown in percentage points relative to the preceding saved result. Check the change in rejected controls separately. A different test night or different test examples can change the difficulty, so Skywave withholds those comparisons.

Older reports without enough information to verify matching test examples may lack a change value. A damaged model or report can also prevent comparison. **Open model folder** opens the selected run in Finder.
