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
@related: reportDetail, reception, combined, overnight, samples

Open **Signal Discovery → Overnight** to see **Session so far** during a run and **Morning report** after it ends. Begin with coverage, then look for frequencies worth revisiting.

## Read the chart
- **Coverage** measures the share of expected time with fresh data. Scheduled patrol waits are excluded.
- **Active** in mint means at least one signal appeared. **Quiet** means reception worked and no signals qualified. **Missing** in orange means Skywave lacked usable observations. Expand monitoring gaps for recent causes.
- The cyan line shows five-minute average noise levels in dBFS. A more negative value means a lower measured floor. Compare similar gain and receiver settings.

## Find a promising frequency | listen
Expand **Band patrol** for visits and time received in each range. **Morning highlights** draws on earlier activity with this setup and tracks lasting at least five seconds.

Rank by **Duration**, **Appearances** or **Strength**. An absence of at least ten monitored seconds starts a new appearance. **Recurring unknowns only** keeps returning groups without a suggestion. Clear that filter and the search to restore all rows.

Select a frequency to open its details. **High** confidence describes evidence of activity. Interference can earn a high rating too. A frequency group can contain several detections.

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
@related: receivers, report, reportDetail, reception, overnight

Choose **Signal Discovery → Combined report** to read timed sessions across SDRs, including saved reports when the radios are unplugged.

## Find a night
1. Choose **Morning**. Sessions that start between local noon and the next noon share the date of the following morning. For example, Monday evening and early Tuesday appear under Tuesday.
2. Select **All receivers** or one SDR. Compare each session’s setup, mode, coverage and gaps.
3. Search for a frequency, signal or receiver. Click a frequency to inspect that session’s captures.

## Why do rows repeat?
**Distinct groups** counts each frequency once. The ranked list keeps a separate observation for each session. **Visits** in this list counts appearances of the signal. Coverage combines monitored and missing time across receivers, so simultaneous listening contributes time from each radio.

## Refresh or copy
**Refresh** rereads local archives. Running sessions update while you watch. If nothing appears, check the morning and receiver selection, then clear the search. A timed session creates a report. Live detection alone leaves this list empty.

**Copy report** includes all rows for the selected morning and receiver, even when search hides some. **Reports** opens the combined archive in Finder.

# samples | Training samples
@keywords: collect while detecting overnight training library fine spectrum labels review queue decision confirm reject recordings audio raw IQ I/Q FFT disk space
@related: quality, modelCheck, synthetic, overnight, glossary, classifier

Go to **Signal Discovery → Overnight → Automatic saves → Training samples… → Samples**. The collection controls apply to the named SDR. The session picker filters saved samples across receivers.

## Collect while detecting | background
Enable **Collect while detecting** and run **Detect Signals** on a live receiver. After five seconds of activity Skywave can save a waterfall, measurements and setup information locally. Collection works during ordinary detection too. A timed session turns collection off when it ends.

## Choose optional media | save
- **Fine spectrum** saves a narrow plot from a temporary I/Q buffer. Move over the plot to inspect frequency and level. A retune or incomplete buffer can leave a waterfall without a fine plot.
- **Dial audio** can save up to three seconds from a signal on the tuned channel. Use **Play audio** during review.
- **Raw I/Q** stores up to 128 KiB from the full receiver span and can include other signals. Leave this off to keep only the fine plot when using **Fine spectrum**.

## Review a sample | save
1. Choose a session, then **Show → Review queue**. Select a trace and inspect the evidence before looking at predictions.
2. Choose **Confirmed** for a family you recognize or **Rejected** for a proposed label you can rule out. Enter the classification you confirmed or rejected. Leave uncertain samples **Unreviewed**.
3. Add notes and click **Save review** before changing rows. Each decision affects only that sample. **Delete…** removes it and its media after confirmation.

## Why aren’t more samples appearing?
Each SDR collects at most once per minute and skips the same frequency group for 30 minutes. Check **Refresh**, the search and **All samples**. Journal entries are separate.

The library holds up to 500 entries or 128 MB. Check the Overnight free-space reserve. If collection stopped, make room and re-enable it. **Open folder** shows the library and **Files** shows the selected sample.

# quality | Dataset quality
@keywords: training dataset export JSON duplicates held out labels conflicts quality notes unusable waterfall session groups review samples exportable disabled
@related: samples, modelCheck, synthetic, classifier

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
@related: synthetic, modelCheck, samples, quality, idMatches, glossary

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

**Gradient boosting** builds trees in stages. Each stage learns from the errors of the preceding ones. The current model combines **322 trees** across seven categories, with **46 trees per category**, **9,952 nodes** and a maximum configured depth of five.

One real split compares **peakGap** with about **0.443**. This measurement describes the strength difference between the main peak and a second peak farther away. That split contributes one part of a much larger decision.

## What do Apple’s frameworks do?
**Accelerate** helps compute spectra. During development, **TabularData** organizes the measurements and known family labels into columns. **Create ML** trains the boosted trees and saves the learned rules in a model file of about 320 KB.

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

Future versions could explore training on independently verified captures or using audio and raw I/Q. Those would require separate evaluation. The current classifier runs on demand on the Mac.

# modelCheck | Model check · Your captures
@keywords: Core ML machine learning classification classifier accuracy compared zero 0 usable unreviewed preview predictions no comparable confirmations unsupported labels unknown
@related: samples, quality, synthetic, idMatches, classifier

Open **Training samples… → Model check → Your captures** to compare the experimental classifier with your own reviews. It runs locally and leaves tuning, saved labels and Signal ID rankings unchanged.

## Why does Compared show zero? | model
**Unreviewed preview** counts usable traces awaiting a decision, including repeats. **Compared** requires exportable confirmations with supported labels. You can have hundreds of previews and zero comparisons.

1. Choose **Review samples** or open **Samples**. Confirm only a family you recognize, then **Save review**.
2. Check **Dataset quality** for exclusions. Choose the same session when returning to **Model check**.
3. Use **Show predictions** after your independent review. It shows guesses across the remaining unreviewed traces. These never become labels automatically.

## Which labels work?
Use **AM**, **NFM**, **WFM**, **SSB** (including USB or LSB), **FSK** for two-tone frequency shift keying, or **Carrier**. Plain FM is ambiguous. A station name or a specific protocol such as FT8 falls outside these families.

## Read the results
**Compared** includes **Correct**, **Incorrect** and **Unknown**. **Unsupported labels** counts otherwise exportable labels outside these families. Keep accurate labels even when unsupported.

The model uses waterfall shape and frequency scale. Fine spectrum, audio, schedule listings and tuned mode stay outside the model. Interference, limited resolution and ambiguous patterns can lead to **Unknown**. Even a confident prediction can be wrong.

# synthetic | Model check · Synthetic tests
@keywords: machine learning Core ML synthetic signals offline demonstration simulated test controls generated training benchmark held out classifier examples
@related: modelCheck, quality, samples, classifier

In **Training samples… → Model check**, select **Synthetic tests** to explore the bundled model without collecting or labeling a signal. The tests and examples are part of the app and work offline.

## Read the test results | model
**Held out** uses generated examples kept separate from training. **Changed conditions** varies audio, fading, drift and interference. The table shows results from the bundled test report. Changing the selected receiver session leaves these numbers unchanged.

- **Correct**, **Incorrect** and **Unknown** cover the target signal families.
- **Controls rejected** counts noise and interference examples where the model answered **Unknown**. That is the desired outcome for these controls.

## Inspect one family
Above each waterfall is the generated family. Below it is this Mac’s prediction for that example. **Other** shows a control. Select a trace to see how all generated examples of that family were classified in each test. Select it again to hide the breakdown.

## What can I conclude?
These tests show how the model handles simulated signals. Real antennas and local interference can produce different patterns. Use **Your captures** with independent confirmations to measure performance on received signals.
