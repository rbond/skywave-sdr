# overnight | Overnight monitoring
@keywords: start timed session monitor any band UHF VHF HF fixed frequency timer laptop screen saver sleep keep awake recording disabled
@related: patrol, report, samples, watchlist, explorer, receivers

Use **Signal Discovery → Overnight** to monitor one SDR for up to 24 hours. The timer works in daylight too. A fixed session listens to one capture. A band patrol moves between captures.

## Start an overnight session | background
1. Start live listening in **Receiver Desk**. For shortwave schedules, choose **Shortwave AM** and enable **Shortwave Hunting Mode**. On other bands use a compatible listening mode.
2. Check the range in **Explorer**. Adjust the detection settings before starting the timer.
3. In **Overnight**, choose **Duration** in minutes or **End time** in local time. Leave **Band patrol** off to stay on this dial.
4. Choose **Start overnight session**. Look for **Receiving** or **Quiet band**. Both mean coverage is working.

## Record watched signals on the dial | save
Under **Automatic saves**, scroll below **Training samples…** and enable **Record watched signals on the dial**. First add frequencies with **Watch** in Live. Audio requires a watched signal at the tuned channel. An off-dial detection leaves the dial alone.

**Sample strong signals on the dial** saves up to 10 seconds of audio when a signal reaches 12 dB above noise for at least five seconds. **Journal unknowns after 5 seconds** can save waterfall traces across the capture.

Set clip and trace limits before starting. A zero limit prevents those automatic saves. If disk space is low or unavailable, saves pause while monitoring continues.

## Can the display sleep?
Enable **Keep Mac awake, let display sleep** to prevent idle system sleep. The screen saver and display sleep can still work. Leave the lid open, power connected and Receiver Desk open. You can close Signal Discovery.

## Why won’t it start?
Use a live SDR under Mac control. Replay, dedicated ADS-B or AIS reception and phone control can block monitoring. If a range is outside the capture, adjust it in Explorer. Set a future deadline within 24 hours or enter 1 to 1,440 minutes.

## End session & save report | save
The deadline or **End session & save report** stops detection, training collection and automatic saves. A fixed session leaves the receiver playing. Return to **Overnight** for the latest report or **Combined report** for earlier sessions.

# patrol | Band patrol
@keywords: Edit plan scan five bands two minute test local windows custom dial MHz shifts waiting schedule retune
@related: overnight, explorer, report, combined

Choose **Overnight → Edit plan…** to rotate through up to 24 frequency ranges on this receiver. You can miss brief signals while visiting another range.

## Try a two-minute patrol | tune
1. With a live shortwave-capable SDR, choose **Two-minute test** and **Use 2-minute test**.
2. Choose **Start patrol & retune**. Expect a minute near 9.395 MHz and a minute near 6.050 MHz.
3. At the end, check **Morning report → Band patrol** for both visits. A normal finish restores the original dial, mode and Explorer range.

## Build a custom plan | save
Choose **Add range** or edit a preset. **Five shortwave bands** and **Two-minute test** replace the rows in the editor and enable the switch to Shortwave AM. Clear that switch to use the current receiver mode throughout a custom plan.

- Enter **From MHz** and **To MHz**. Each range must fit a single capture. Leave **Dial MHz** blank for automatic centering or enter a channel inside the range to hear during that visit.
- Enter **Minutes** per visit. Check **Set** to use a local 24-hour window. A window from 20:00 to 07:00 crosses midnight.
- **Use plan** saves the rows and checks **Band patrol**. Starting a timer here or from **All receivers** then authorizes retuning. Uncheck **Band patrol** for fixed monitoring.

## Why did patrol pause or stop?
Patrol cycles through eligible rows in order. Outside all windows it waits on the last dial. Scheduled waiting is excluded from coverage. At least one window must open before the deadline.

If a row fails at startup, narrow its range or clear the dial field. Check the antenna range and listening mode. Manual tuning or a receiver handoff ends patrol and leaves the new settings in place.

# report | Morning report
@keywords: session so far read results monitoring gaps missing quiet coverage noise floor recurring unknowns yesterday audio waterfall interrupted checklist
@related: reportDetail, reception, combined, overnight, samples, readiness, profiles

Open **Signal Discovery → Overnight** to see **Session so far** during a run and **Morning report** after it ends. Begin with coverage, then look for frequencies worth revisiting.

## Read the chart
- **Coverage** measures the share of expected time with fresh data. Scheduled patrol waits are excluded.
- **Active** in mint means at least one signal appeared. **Quiet** means reception worked and no signals qualified. **Missing** in orange means Skywave lacked usable observations. Expand monitoring gaps for recent causes.
- The cyan line shows five-minute average noise levels in dBFS. A more negative value means a lower measured floor. Compare similar gain and receiver settings.

## Find a promising frequency | listen
Expand **Band patrol** for visits and time received in each range. **Morning highlights** draws on earlier activity with this setup and tracks lasting at least five seconds.

Rank by **Duration**, **Appearances** or **Strength**. An absence of at least ten monitored seconds starts a new appearance. **Recurring unknowns only** keeps returning groups without a suggestion. Clear that filter and the search to restore all rows.

Select a frequency to open its details. **High** confidence describes evidence of activity. Interference can earn a high rating too. A frequency group can contain several detections.

## Training contribution
**Saved** records the original number of training saves. **In library** counts those still readable on this Mac. **Unreviewed**, **Usable signals** and **Controls** reflect current reviews. Rejected, unusable and excluded samples can also be in the library. Choose **Check library** or **Refresh** to update the counts. **Review samples…** opens the session without changing receiver settings.

## Fix a saved antenna or location | save
In a completed report, use **Correct historical profile…** beside the recorded setup. Leave any field you want to keep blank in the replacement column. Check **Review changes** before saving. To change another receiver’s labels, select its own session in **Combined report**.

## Copy or find reports | save
**Copy report** puts the session summary, frequencies, gaps and intervals on the clipboard. **Reports** opens this receiver’s archive in Finder. Skywave writes checkpoints about once a minute and saves a text report at the end. An interrupted run may show only its last checkpoint.

# reportDetail | Review a frequency
@keywords: captured waterfall review audio tune disabled watch watching frequency detail activity confidence overlap journal
@related: report, reception, watchlist, signalID, combined

Select a frequency or highlight in **Overnight** or **Combined report**. Opening the details leaves the receiver where it is.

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

Open **Reception history & station matches…** from a finished report or its frequency details to see when a signal appeared and which shortwave broadcasts fit those times.

## Compare visits | listen
The mint bars show each patrol range’s active share of monitored time. Select a frequency to see cyan bars for the share of sampled observations with a detection on each visit. Visit starts use local time.

Choose a training sample, when available, to inspect its waterfall. Older reports can outlast the detailed history or samples on disk.

## Recheck HFCC
**Recheck HFCC** reads the schedule stored on this Mac. It compares exact shortwave frequencies and retained observation times. **Matched at** uses UTC. A shared frequency may have several candidates. The original report stays unchanged.

If the cache is missing, use **Update HFCC** in Shortwave while online, then recheck here. Older reports may have fewer timestamps. A missing listing alone tells you little about the signal.

## Restore missing rows
Turn off **Matches only**, clear the search and choose **All bands** when shown. Frequencies outside shortwave can have activity and visit history without HFCC matches.

# combined | Combined report
@keywords: morning all receivers multiple SDR offline disconnected yesterday earlier archived sessions noon compare copy refresh
@related: receivers, report, reportDetail, reception, overnight, readiness, profiles

Choose **Signal Discovery → Combined report** to read timed sessions across SDRs, including saved reports when the radios are unplugged.

## Find a night
1. Choose **Morning**. Sessions that start between local noon and the next noon share the date of the following morning. For example, Monday evening and early Tuesday appear under Tuesday.
2. Select **All receivers** or one SDR. Compare each session’s setup, mode, coverage and gaps.
3. Search for a frequency, signal or receiver. Click a frequency to inspect that session’s captures.

## Correct an earlier setup | save
Under the receiver’s session, select **Correct historical profile…**. Use the start time to distinguish multiple sessions from one radio. The correction applies to linked records for this session only. Live collection continues with the profile selected in **Insights → Profiles**.

## Compare training contributions
**Training contribution** shows current library totals for the sessions in the report and breaks them down by run. Use **Review samples…** beside a receiver to inspect its captures, including after disconnecting it. Copying a checked report includes the latest library totals and check time. Archived reports keep their original save counts.

## Why do rows repeat?
**Distinct groups** counts each frequency once. The ranked list keeps a separate observation for each session. **Visits** in this list counts appearances of the signal. Coverage combines monitored and missing time across receivers, so simultaneous listening contributes time from each radio.

## Refresh or copy
**Refresh** rereads local archives. Running sessions update while you watch. If nothing appears, check the morning and receiver selection, then clear the search. A timed session creates a report. Live detection alone leaves this list empty.

**Copy report** includes all rows for the selected morning and receiver, even when search hides some. **Reports** opens the combined archive in Finder.

# samples | Training samples
@keywords: collect while detecting overnight training library capacity full storage maximum fine spectrum labels review queue decision confirm reject recordings audio raw IQ I/Q FFT disk space
@related: guidedReview, readiness, quality, modelCheck, retraining, synthetic, overnight, glossary, classifier

Open **Signal Discovery → Saved → Training samples…** to review the whole library without an SDR. For collection, go to **Receiver → Overnight → Automatic saves → Training samples… → Samples**. The collection controls apply to the named SDR. The session picker filters saved samples across receivers.

## Collect while detecting | background
Enable **Collect while detecting** and run **Detect Signals** on a live receiver. After five seconds of activity Skywave can save a waterfall, measurements and setup information locally. Collection works during ordinary detection too. A timed session turns collection off when it ends.

## Choose optional media | save
Click **Media options…** in **Samples**. These choices apply to future captures on this receiver. You can set them before starting collection. Each option starts off and works independently.
- **Fine spectrum** saves a narrow plot from a temporary I/Q buffer. Move over the plot to inspect frequency and level. A retune or incomplete buffer can leave a waterfall without a fine plot.
- **Dial audio** can save up to three seconds from a signal on the tuned channel. Use **Play audio** during review.
- **Off-dial audio** tries to save up to three seconds from a detection elsewhere in this receiver’s live span. It uses a temporary I/Q buffer and the current analog listening mode. The receiver stays on its channel. Enable both audio options to cover both cases.
- **Raw I/Q** stores up to 128 KiB from the full receiver span and can include other signals. Leave this off to keep only the fine plot when using **Fine spectrum**.

## Review a sample | save
1. Choose a session and select a trace. **Guided review** starts with more evidence. **Review queue** keeps one usable trace per unconfirmed group. Turn off **Show hints** to inspect a sample without the model result.
2. Choose **Confirmed** for a family you recognize or **Rejected** for a proposed label you can rule out. Use **Family** to fill in a supported name or enter a classification. Leave uncertain samples **Unreviewed**.
3. Add notes and click **Save review** before changing rows. Each decision affects only that sample. **Delete…** removes it and its media after confirmation.

## Why aren’t more samples appearing?
Each SDR collects at most once per minute and skips the same frequency group for 30 minutes. Check **Refresh**, the search and **All samples**. Journal entries are separate.

## What happens when the training library is full?
All receivers share **10,000 samples** or **4 GiB**, whichever comes first. Two SDRs running for ten hours can add up to 1,200 samples. Audio and raw I/Q use more space. Check the library totals and the Overnight free-space reserve before starting.

Skywave keeps older samples when the library fills. For a backup, choose **Samples → Open folder** and copy the Training folder in Finder. **Export dataset…** includes only eligible examples and omits the original media. If needed, use **Delete…** on unwanted examples, then re-enable collection.

# guidedReview | Guided signal review
@keywords: guided review compare learn compare waterfalls family AM SSB modulation skip restore skipped evidence hints unknown audio off-dial audio receiver tuning uncertainty low confidence known noise interference
@related: samples, classifier, readiness, modelCheck, idOffline, desk, shortwaveGuide

Open **Signal Discovery → Saved → Training samples… → Samples** with or without a receiver. Choose **Show → Guided review** if you came from a report. Start with a trace that has extra evidence. You can explore the entire screen without saving a label.

## What should I review first?
**Guided review** puts unreviewed samples with useful audio, fine spectrum or a saved station hint near the top. It picks a usable waterfall per group and skips repeated images and groups with a usable confirmation. The small line beneath the date tells you what is available. **Review priorities** instead favors gaps in the training set. **All samples** includes repeats, previous decisions and captures with quality issues.

## Read the evidence | model
Read across the waterfall for frequency. Look for a central line, matching activity on both sides or two lines taking turns. Check **Fine spectrum** when available. A few wide columns can hide a much narrower structure. A strong signal or a good schedule match can still be ambiguous.

**Show hints** displays the bundled Core ML result and any saved identification clue. An uncalibrated score describes the model’s preference among its training families. It does not give the probability that you received a particular station. **Unknown** means the model declined to suggest a family. The question mark beside the score opens the classifier walkthrough.

On shortwave, **Schedule** shows a saved HFCC clue or checks the cached season within 1 kHz at the capture time in UTC. A listing indicates a planned broadcast. It cannot tell you which station reached your antenna. If Core ML suggests FM alongside a shortwave listing, compare AM as well and skip when the evidence is inconclusive.

## Compare and learn
Choose **Compare & learn**. Pick a family under **Compare with** to see your capture beside an identified waterfall from the local Signal Identification Wiki library when available. **Enlarge** opens a bigger comparison. A clearly marked synthetic example can stand in for missing images. The time and frequency scales can differ. Browsing examples leaves your review untouched.

- **AM** often has a steady central carrier and similar activity to either side. For a typical shortwave broadcast try Shortwave AM in Receiver Desk.
- **SSB** voice often clusters on one side with gaps between words. USB and LSB both belong to SSB. Shortwave is a frequency range and can carry many signal types.
- **NFM** often appears as narrow bursts of voice. **WFM** can occupy a much broader channel, as in FM broadcasting. Check the scale before comparing widths.
- **FSK** here means two tones that alternate. **Carrier** means a steady line without detectable modulation. A weak AM station can also look like a single line.
- **Noise / interference** is a separate control. Only confirm interference you can independently recognize. An unfamiliar signal, silence or a rejected label is insufficient.

## Listen or tune | tune
**Play audio** plays a saved clip locally. Check the listening mode and whether it came from the dial or an off-dial preview. An unsuitable decoder may produce garbled sound. **No clip** means there is no playable recording. Enable **Media options… → Dial audio** and **Off-dial audio** for future collection.

Off-dial previews need a compatible live analog stream at 2.048 million samples per second and room for the channel inside its span. A retune, a short buffer or an edge detection can leave only the waterfall. These clips stay in the training folder. The watched and strong signal journal recorders still use the dial.

**Tune…** lets you choose a listening mode and explicitly tune the original SDR to the observed frequency. It can start listening. Select that SDR in Receiver Desk first. Wait for any timed session, recording, replay or phone use to end. What is on air now may differ from what was captured.

## Decide or skip | save
Choose **Family** only when you have independent evidence. Set **Confirmed** for a recognized family or **Rejected** for a specific label you can rule out. **Save review** writes your decision for this sample. No model prediction, reference choice or schedule hint fills the classification field. Notes are optional.

Choose **Skip** if you are unsure. It leaves the saved sample untouched. **Restore skipped** brings skipped rows back. Changing the session, filter or search also resets skips. If you have unsaved edits, Skip asks before discarding them. Save edits before changing rows.

# readiness | Training readiness
@keywords: CNN readiness dashboard neural network 600 goal family progress signal diversity coverage collection suggestions review priorities missing bands controls noise interference low contrast training contribution
@related: samples, quality, retraining, modelCheck, classifier, report, combined

Open **Signal Discovery → Overnight → Automatic saves → Training samples… → Readiness**. The dashboard uses all receivers and sessions, including samples outside an overnight run. Opening it leaves your labels and radios alone.

## What counts toward 600?
The six signal families each have a goal of 100 usable confirmations. The bars show actual counts. AM example 101 stays available for training or testing, but adds no credit toward another family. The total includes captures reserved for testing. This collection goal helps plan an experimental convolutional neural network (CNN). It cannot predict accuracy. The current classifier uses boosted trees and can train before you reach the goal.

**Excluded confirmations** opens reviews with an unsupported label, conflicting labels, repeated inputs, quality problems or unsuitable resolution. **Dataset quality** also checks whether individual waterfall files can be exported.

## What should I collect next?
**Collection suggestions** lists the largest family gaps first. For each missing family Skywave suggests a search window with fewer confirmed examples of that family. These are possible places to look. A signal inside a suggested range still needs identification. The suggestions leave the dial and patrol plan unchanged.

**Dataset diversity** compares all saved captures with usable confirmations, including controls. Switch between receiver, antenna, frequency range, signal margin above noise and local time. The app uses saved profile labels and the Mac’s local time zone. If a label is wrong, choose **Correct historical profile…** in that receiver’s morning report, then refresh the library. A band with one strong station can have many saves but little variety.

## Review priorities
Choose **Review priorities** to open unreviewed traces in **Samples**. The list alternates between frequency ranges and favors new channels, gaps in coverage and less represented setups or conditions. It skips repeats and selects one example per session and frequency group. Use **Show → All samples** to see the full selection.

## Confirm noise or interference | save
Use **Low contrast** to inspect faint, unreviewed traces. A weak signal may still be genuine. If you can independently recognize noise or interference, choose **Family → Noise / interference**, select **Confirmed**, then click **Save review**. Leave uncertain captures **Unreviewed**. Rejecting one label does not establish noise.

**View controls** shows usable controls. They teach the model when to decline identification and count separately from the 600 signals. Controls can include low-contrast traces with real variation. Flat, clipped or malformed captures still fail. **Model check → Your captures** reports how often the model correctly answers **Unknown** for these controls.

# quality | Dataset quality
@keywords: training dataset export JSON duplicates held out labels conflicts quality notes unusable waterfall session groups review samples exportable disabled
@related: samples, readiness, retraining, modelCheck, synthetic, classifier

In **Training samples… → Dataset quality**, check whether your selection contains distinct, usable examples. A saved waterfall needs a reliable label before you can use it for a comparison.

## Choose what to review
**Review samples** picks one clear, usable trace per session and frequency group without a usable confirmation. Samples outside timed sessions are grouped by UTC day. An empty queue can coexist with unreviewed repeats. See them under **Samples → Show → All samples**.

Choose an overnight session to see how many saved samples fell in each range. Overlapping ranges can include the same sample. A journal trace in an original report can exist independently of this library.

## Why is Exportable lower than Confirmed?
**Quality notes** lists problems such as missing or clipped waterfalls. Only usable confirmations with a label qualify. Skywave holds back repeat images, repeats in the same group and conflicting confirmations. Review conflicting labels independently. A warning about an optional audio file alone still allows a usable waterfall through.

## Export dataset | save
**Export dataset…** writes eligible examples from the selected scope to local JSON. The file includes labels, normalized 32 × 32 waterfalls, measurement scale, sample and session identifiers and frequency groups. Audio, raw I/Q, review notes and profile names stay in the library. Exporting leaves the model unchanged.

For a better evaluation, collect examples of each family across independent sessions.

# classifier | How the Core ML classifier works
@keywords: SkywaveModulation v1.0 Apple Create ML CoreML machine learning AI model prediction inference boosted decision trees feature engineering unknown confidence threshold AM depth slider sidebands synthetic accuracy training CPU neural engine waterfall classifier
@related: synthetic, modelCheck, retraining, samples, quality, idMatches, glossary

Skywave looks at the shape of a waterfall and asks which family of signals it resembles. A steady line might be a bare carrier or an AM broadcast whose sidebands are too faint to see. Try changing the modulation depth to see why the distinction matters.

## Try the waterfall experiment | model
Start at **0%** and move the AM depth slider toward **100%**. Watch for energy appearing on both sides of the center line. Choose a signal from the menu to compare seven other examples.

These are recorded predictions from **SkywaveModulation v1.0**. The slider steps through 51 simulated waterfalls. It works offline and leaves your receiver and recordings alone.

## Why does 48% depth give Unknown?
Modulation depth describes how much the AM signal varies. The scores alongside the waterfall describe the model’s choices. These numbers answer different questions.

- At **0%**, the example has a steady carrier. Up to **38%**, the model still picks Carrier, even though modulation is already present.
- From **40% to 48%**, Skywave returns **Unknown**. At 48%, AM leads with about **0.753** and Carrier scores **0.243**. The top score passes, but the lead of **0.510** falls short of the required **0.55**.
- At **50%**, AM scores about **0.800** and leads by about **0.604**. Skywave accepts AM. It continues to do so through 100% in this example.

Those transition points belong to this simulation. Noise, fading and receiver settings can change how much of a real broadcast you see.

## Which signals can Skywave recognize?
The model learns seven categories. Look for these clues as you compare the examples.

- **AM** often shows a steady center carrier with energy on both sides.
- **NFM** is narrow frequency modulation. Look for activity confined to a relatively narrow channel.
- **WFM** is wide frequency modulation, such as broadcast FM. Check the frequency span under the image. Each picture fills the same space on screen.
- **SSB** combines upper and lower sideband signals. Energy tends to concentrate on one side.
- **FSK** here means a signal switching between two distinguishable tones.
- **Carrier** is a persistent, relatively steady line with little visible modulation.
- **Other** includes noise, interference and simulated patterns outside the six target families. If Other wins, Skywave displays **Unknown**.

An **Unknown** result can also mean the evidence was ambiguous. A family prediction cannot name a station, identify a specific protocol such as FT8 or decode a message.

## From antenna to 29 measurements
1. The SDR supplies I/Q samples. An FFT separates the signal into frequency bins. Successive spectra form a waterfall. Frequency runs left to right, the newest row is at the top and color shows relative strength.
2. Skywave crops a saved trace, estimates its background and contrast, and normalizes it to **32 × 32** pixels. This helps compare weak and strong versions of similar shapes.
3. Skywave calculates **29 measurements** using those 1,024 values and the frequency scale of the original crop. This step is called **feature engineering**. The developer chooses what to measure. Training learns which combinations help separate the families.

For example, **occupiedHz** represents occupied width, **pairedEnergy** measures energy on both sides of a peak, **peakPersistence** tracks how often that peak is present and **peakSpacing** describes the distance between peaks. Other measurements capture asymmetry, drift, motion, contrast and changes in width.

The prediction uses only those measurements. Station names, absolute frequency, receiver mode, schedules, location, optional fine spectrum, audio and raw I/Q files stay out of the model.

## How machine learning uses boosted decision trees
Imagine one tree asking whether a signal is narrow, then whether its peak is steady. Another might examine sideband energy. Each branch compares one measurement with a learned threshold. A leaf contributes to a family’s score.

**Gradient boosting** builds trees in stages. Each stage learns from the errors of the preceding ones. The bundled v1.0 model combines **322 trees** across seven categories, with **46 trees per category**, **9,952 nodes** and a maximum configured depth of five.

One real split compares **peakGap** with about **0.443**. This measurement describes the strength difference between the main peak and a second peak farther away. That split contributes one part of a much larger decision.

## What do Apple’s frameworks do?
**Accelerate** helps compute spectra. **TabularData** organizes the measurements and known family labels into columns. **Create ML** trains the boosted trees and saves the learned rules in a model file. The bundled model is about 320 KB.

**Xcode** compiles the model into the Mac app. When you open **Model check**, **Core ML** runs it on this Mac’s CPU. Applying a trained model to an example is called **inference**. This version runs without the GPU, Neural Engine or an internet connection. **SwiftUI** displays the results.

Skywave supplies the radio measurements and makes the final acceptance decision. Receiver Desk’s Explore suggestions, live detection and Signal ID library rankings run separately. Skywave Remote receives no classifier data.

## When does Skywave decline a prediction?
The top category must score at least **0.75** and lead the runner-up by at least **0.55**. The original waterfall must also have a scale of **100 to 8,000 Hz per stored column** before resizing. Above **1,000 Hz per column**, only WFM can be reported.

When any check fails or **Other** wins, Skywave returns **Unknown**. This is called **abstention**. Try the Other example. Even a score above 0.98 produces Unknown because that example represents a control.

These scores have yet to be calibrated on real receivers. A score of 0.95 by itself cannot establish a 95% chance of a correct identification.

## How was the model trained?
Skywave’s radio simulator generated **1,200 examples per category**, for **8,400 training examples**. It varied signal level, noise, drift, fading, modulation depth, frequency deviation, keying speed, nearby signals and receiver resolution. The simulated samples went through spectrum analysis and waterfall preparation.

The simulator knew which family it generated. Learning from examples paired with known answers is called **supervised learning**. Every training example in v1.0 was synthetic. Real equipment and propagation can produce patterns the simulator missed.

## How accurate is it?
Each test used **1,200 target signals** held apart from training and **200 separate controls**. Unknown counts against a target signal. For a noise or interference control, Unknown is the desired response.

- **Held out** had 1,046 correct (87.2%), 15 incorrect and 139 Unknown. Skywave rejected 197 of 200 controls (98.5%).
- **Changed conditions** varied fading, interference, drift and other settings. It had 963 correct (80.25%), 42 incorrect and 195 Unknown. Skywave rejected 193 of 200 controls (96.5%).

Each family had 200 targets per test. Correct rates in **Held out** and **Changed conditions**, respectively, were AM 74% and 58%, NFM 86% and 85%, WFM 97.5% and 97%, SSB 97% and 89.5%, FSK 99% and 92.5%, and Carrier 69.5% and 59.5%.

The two tests share the same simulator. They show why weak AM and a bare carrier are hard to separate. **Accuracy on real receivers remains unverified.**

## Does Skywave learn from my recordings?
The shipped model stays fixed. Confirmations help you evaluate it. Saving a label or exporting a dataset never retrains the model or uploads a recording.

1. Open **Signal Discovery → Overnight → Training samples…** and enable **Collect while detecting**.
2. Review known signals under **Samples** before revealing predictions. Confirm only a family you can independently verify. Keep uncertain examples unreviewed.
3. Check **Dataset quality**, then open **Model check → Your captures**. Compare correct, incorrect and Unknown outcomes. Only eligible confirmations with supported labels count.
4. Use **Synthetic tests** to inspect individual families. Collect observations across separate sessions, receivers and conditions before drawing conclusions about your own reception.

To train a separate model using confirmed waterfalls, choose **Train & compare**. Skywave saves the new model and its results on this Mac. **Model check** continues to use the bundled version.

# modelCheck | Model check · Your captures
@keywords: Core ML machine learning classification classifier accuracy compared zero 0 usable unreviewed preview predictions no comparable confirmations unsupported labels unknown
@related: samples, quality, retraining, synthetic, idMatches, classifier

Open **Training samples… → Model check → Your captures** to compare the bundled classifier with your own reviews. It runs locally and leaves tuning, saved labels and Signal ID rankings unchanged. To train a separate model, open **Train & compare**.

## Why does Compared show zero? | model
**Unreviewed preview** counts usable traces awaiting a decision, including repeats. **Targets compared** requires exportable confirmations in the six supported signal families. Confirmed controls appear separately. You can have hundreds of previews and zero comparisons.

1. Choose **Review samples** or open **Samples**. Confirm only a family you recognize, then **Save review**.
2. Check **Dataset quality** for exclusions. Choose the same session when returning to **Model check**.
3. Use **Show predictions** after your independent review. It shows guesses across the remaining unreviewed traces. These never become labels automatically.

## Which labels work?
Use **AM**, **NFM**, **WFM**, **SSB** (including USB or LSB), **FSK** for two-tone frequency shift keying, or **Carrier**. Plain FM is ambiguous. A station name or a specific protocol such as FT8 falls outside these families.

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
@keywords: retrain retraining local model candidate confirmed captures Create ML v1.1-local holdout test night compare performance train disabled review samples
@related: samples, readiness, quality, modelCheck, classifier, synthetic

Open **Signal Discovery → Overnight → Automatic saves → Training samples… → Train & compare**. Build a separate model on your Mac to see whether your confirmed waterfalls improve recognition. Training starts only when you request it. **Model check** keeps using the bundled model.

## Prepare examples
1. Choose **Review samples**. Inspect the waterfall and any supporting evidence before revealing predictions. A dial setting or station suggestion alone cannot establish the modulation.
2. For a signal you can identify, use **Family**, choose **Confirmed**, then click **Save review**. Leave uncertain examples **Unreviewed**.
3. Check **Dataset quality** for conflicting labels, repeated images and unusable traces. Return to **Train & compare** to check the counts across all receivers and sessions.

## Why can’t I train yet?
You need at least one exportable confirmation in a supported family. Choose **AM**, **NFM**, **WFM**, **SSB** (including USB or LSB), two-tone **FSK** or **Carrier**. The model accepts 100 to 8,000 Hz per original waterfall column. Above 1,000 Hz per column only WFM and confirmed noise or interference controls qualify.

## Retrain the model on this Mac | save
Click **Train & compare**. Create ML trains **v1.1-local** from 8,400 simulated examples plus the eligible captures assigned to training. It uses the waterfall shape and frequency scale. Audio and raw I/Q stay out of the model. Nothing is uploaded.

**Open model folder** shows the selected saved comparison. Each completed run has its own folder under **Training/Models**, including the model and **Comparison.json**. Running the comparison leaves your reviews and receiver settings alone.

## Which night is reserved for testing?
Each night runs from local noon to the following noon. Skywave groups sessions from all receivers by the night they started. With two or more nights of eligible confirmations, it sets aside the most recent one. Both models face the same examples from that night. With only one night, all eligible captures go into training and the comparison uses the two synthetic tests only.

## Read the comparison | model
Compare **Correct**, **Incorrect** and **Unknown** on the same test. An Unknown counts as a miss for a known signal. For a noise or interference control, Unknown is the desired rejection. Check whether fewer wrong predictions came at the cost of more Unknowns.

A single night or one signal family gives limited evidence. Try observations from different nights and reception conditions before drawing conclusions.

## Training history
Select a **Run** in **Training history** to review a previous experiment. The results show the selected model alongside the bundled classifier. When the tests match, the change in local accuracy is shown in percentage points relative to the preceding saved result. Check the change in rejected controls separately. A different test night or different test examples can change the difficulty, so Skywave withholds those comparisons.

Older reports without enough information to verify matching test examples may lack a change value. A damaged model or report can also prevent comparison. **Open model folder** opens the selected run in Finder.
