# Signal ID checks

## Skywave Help

The suite also reruns all 51 AM depths and eleven held-out samples in the classifier help experiment through the built Core ML model. It compares the top two scores and the decision against `ClassifierExamples.json`. When updating the model, refresh the recorded examples and review the version, thresholds and benchmark figures in the article together.

Use `zsh Tools/Help/export.sh .build/Hunt-Mac/Build/Products/Debug/SkywaveSDR.app/Contents/Resources "Skywave Help - Offline.html"` to export the built guide. Open the file offline and search for **Core ML**. Try 0%, 48% and 50% AM depth. Expect Carrier, Unknown and AM respectively. Inspect the narrow spans on the FT4, FT8 and WSPR examples and switch to MFSK. Choose Other and check that the result stays Unknown even with a high score.

The browser suite checks the actual Debug app bundle for readable, current help files, validates every topic and related link, and exercises searches such as “Why is Live only empty?” and “Where is Watch?”. To add a topic, register its ID and sidebar group in `SkywaveHelpCatalog.swift`, add a section to the corresponding `Help*.md` file in the Mac target and place a `SkywaveHelpButton` on the screen. Pass a read-only status expression when an action can be blocked. Skywave evaluates it when the button is clicked.

For an offline check, disconnect the SDR and open **Help → Skywave Help**. Press **⌘F**, search for “Load Recording” and press Return. Expand the topic, follow a related link and go back. Check a popover inside a sheet and open the full guide without losing the draft. During a live session, open Help on a frozen observation and a busy receiver. Confirm that the picture, selection, tuning and monitoring schedule stay intact.

## Offline library and native checks

Run `zsh Tests/SignalIDCheck/run.sh` for offline tests including unidentified records, media title normalization, missing links, cancellation, resume and atomic replacement. Include `--live-wiki` to fetch both public categories and verify that FT8 image and audio files can be cached and reopened in a temporary directory. Adding `--check-sizes` queries the complete media inventory in batches and downloads one small unidentified recording and one picture. These checks do not require a receiver.

Run `zsh Tests/SignalIDCheck/browser.sh` with the Mac Debug build in `.build/SignalID-Mac` or set `SKYWAVE_SIGNAL_BUILD` to its DerivedData path. A local test server substitute provides overlapping categories, shared images and a missing file. This exercises the real download controls, pause and resume, storage inventory and reopening the library offline without accessing the network. The native suite also checks overnight HFCC matches, receiver settings, generated WAV import, preview limits, malformed audio, saved media, notes, status, deletion and frozen snapshots. Set `SIGNAL_ID_SAMPLE` to a local MP3 or WAV path to exercise an additional recording.

After building the macOS Debug target, run `SKYWAVE_SONG_BUILD=.build/SignalID-Mac zsh Tests/SongAudioCheck/run.sh` with the matching DerivedData path. This exercises the production receiver with generated FM and AM, simultaneous song, remote and Signal ID observers, clip creation, switching and retuning. Shortwave AM checks cover a generated 9.580 MHz station, nearby interference, filter reset, tuning limits, waterfall edges, guide selection and the mode advertised to Skywave Remote.

## Tuning, export and matching

The native browser suite checks manual tuning without changing filters, invalid frequencies, journal export, audio similarities, waterfall shape, flat inputs, reversed time, file replacement, cache reuse and ranking with no internet access. A local MP3 supplied through `SIGNAL_ID_SAMPLE` also exercises the macOS decoder. The tests use generated samples and a temporary journal.

1. Select a reference with two frequencies. Try the arrows and switch to **Range**. Verify an out-of-range entry is rejected. With an available receiver, try **Tune** in a different mode and check the stored filter is unchanged.
2. Choose a downloaded audio sample and click **Analyze Sample…**. Check **Possible matches** for the original reference and a similarity explanation. A self-match tests the comparison path. It does not measure accuracy on an unknown transmission.
3. Save the result and choose **Journal → Export…**. Check the summary, JSON, audio and waterfall. Reopen the discovery with the receiver stopped.

## Live waterfall detection

The native browser suite also feeds synthetic RF frames through the waterfall detector. It checks sensitivity, one-frame bursts, stale frames, zoom, tuner offset, frozen state, replay, retunes, bounded history, Signal ID inspection without tuning and journal metadata.

For a quick on-air check, start a local FM station on an SDR and turn on **Detect Signals** beside **Live Spectrum & Waterfall**. Look for a mint box and open the list to see the frequency, approximate width and peak level. Click the box and verify Signal ID opens without changing the station. Freeze, zoom and resume to check alignment. Retune, then open the prior entry in the list and verify the previous waterfall and frequency remain available. Disable detection and check ordinary waterfall tuning.

## Signal Discovery and shortwave hunting

Set `SIGNAL_ID_LIVE_LAYOUT=1` when running `browser.sh` to check both Live pane positions as the simulated list empties and refills at three Mac window sizes. This check uses an offscreen AppKit window and verifies that a selected frequency stays selected as it fades and returns. It also checks the five Insights tabs for movement during live updates at three window widths. The regular browser suite covers the five-second fade, intermittent returns, saved waterfall crops, expiry, activity isolation and per-receiver persistence settings.

Use the same two native suites above with the corresponding build directory. Synthetic tests exercise weak carriers, the shortwave FFT center, active and expired schedule entries, cached fingerprints, alert suppression, watch persistence, hourly summaries, automatic journal saves, and watched-channel audio recording during Signal ID and remote playback.

For a short field check, open Signal Discovery and enable Shortwave Hunting Mode. Start Shortwave AM reception on a populated band and check the cached HFCC season. Select a scheduled trace, compare language and time, and click Identify. Verify that the dial stays put until Tune. Add a watch and try Record 10 s on the tuned carrier, then reopen the saved result in Alerts & saves. Try 24 hours → Copy report. An empty schedule or activity view alone does not establish a receiver problem.

## Overnight and Background Monitoring

After a Mac Debug build, run `SKYWAVE_DERIVED_DATA=.build/SignalID-Mac zsh Tests/ActivityHistoryCheck/monitors.sh` with the matching DerivedData path. The simulated receivers cover plan migration, scheduling, ownership, Listen Along, coverage, captures and morning reports.

Keep the native checks for the earlier Signal Discovery timer. Signal ID simulates nine hours across midnight, including quiet time, simultaneous peaks, a return after a fade, a ten-minute disconnection, a stale frame, retuning, free-space changes, save limits, report persistence and checkpoint recovery. SongAudioCheck runs a short real timer against a generated shortwave stream while recording a watch. It checks that timer expiry releases the sleep hold and preserves listening.

1. Open **Workspace → Background Monitoring → Plans → New plan → Overnight**. Select a free SDR, check its profile and set a single range. Set **Once** to start shortly and end two minutes later. Leave **Background** selected and captures off. Choose **Enable once**.
2. Check the dial, spectrum and waterfall in **Live**. For a single slice, verify **Hold**, no countdown and **Off** for training and audio previews. Verify the plan stays silent and **History** shows fresh coverage even on a quiet band. At expiry, check that the plan disables, releases the SDR and leaves its run in History.
3. Open **Morning** and select the receiver. Starts at or after local noon appear under the next morning. Expand **Coverage and noise floor** and hover over an interval. Compare coverage, checks and any interruptions with History. Use **Save…** and reopen the text file. For a longer run, compare several five-minute intervals and check **Morning highlights** when signals were detected.
4. Repeat with **Listen Along** on a known station. Choose **Live → View in Desk**. Verify the volume and mute controls agree in both windows and the plan controls tuning. Close Receiver Desk and confirm that playback stops while coverage grows. Reopen it, check playback and **Pause** the plan before tuning manually. Repeat overnight to test unattended reception.

### Automatic captures

For a DC spike check, use a Band Discovery range of 462.540–462.735 MHz in GMRS FM. Verify **Filter DC spikes** starts on and that a persistent isolated peak at the 462.6375 MHz RF center stays out of the automatic capture totals. A silent single-slice plan using automatic tuning may shift once during startup. Verify the range stays in view and a real signal on the original frequency can still be detected. Inspect the center and filtered checks in Live, History, Morning and the text report. Repeat with Listen Along or a fixed dial to check passive filtering without retuning. Disable filtering on the plan and confirm the choice survives reloading.

Run a single-slice plan alongside a multi-band patrol. In **Live**, check that only the patrol shows **Rotating** and a **Next band** countdown. Switch tabs and return during the same visit. The timer should keep counting down. Check **Next slice** within a wide band and **Window ends** when a rotating plan reaches its last visit.

Enable training on both test plans and off-dial previews on just one. Compare each plan’s **Samples** and **Waterfalls** with the saved items from that session. Check that **Audio previews** counts only saved off-dial training audio. Verify a profile change resets the counts for that receiver and preserves the current visit’s timer.

1. Add a watch for the test SDR in **Signal Discovery → Watchlist**. Edit a Band Discovery range and set **Customize patrol visit → Dial MHz** to that frequency. Open **Automatic Captures…** and select **Watched frequencies** and **Record watched signals**. Verify **Cancel** discards edits. Repeat, choose **Apply to plan**, then save and enable the plan.
2. With at least five seconds of activity, inspect the waterfall count in **History** and **Morning**. Check the trace, receiver and time against **Signal Discovery → Saved → Journal…** and the matching hour in Activity Calendar. Check for up to ten seconds of audio on the dial. A watched off-dial signal can save a waterfall alone.
3. Check the 30-minute cooldown for the same channel in one session. Try a zero audio limit with waterfall saves enabled. Verify the free-space reserve and optional expiry apply to new captures. With a disposable library, check that editing a Journal entry protects it from automatic expiry.
4. Repeat on a **Channels** plan with **Watched frequencies** and **Record audio on active channels**. Confirm that the waterfall opens in Signal Journal and the channel clip opens in **Transmission Inbox**. Use **View session** to return to the correct run.

## Short on-air check

On December 13, 2026, Bobby reported completing the suggested listening checks for broadcast FM, NOAA Weather Radio and FT8. Identifying an unfamiliar shortwave signal is deferred until a suitable antenna is available. This field report covers the earlier Signal ID build. Offline downloads have separate automated coverage.

1. With ordinary Desk audio playing, open Signal ID and search for FT8. Load its sample and star it. Confirm that the favorite, image and loaded sample remain available after reopening offline.
2. On a known signal, try Identify Signal and Stop & Compare. Play each example. Check zoom, shared mute, and continuity of live audio when closing the inspector.
3. Freeze, then right-click a trace. Confirm the frequency can be inspected without retuning. Resume and click normally to tune. Start an analysis and change receivers. Check that old measurements clear.
4. With the SDR Digital Modes window idle, open an FT8 candidate and check the mode and dial before starting. Check that opening another candidate leaves an active decoding session alone.
5. When an HF antenna is available, tune an analog AM broadcast from Shortwave Guide. Confirm Shortwave AM appears in Receiver Desk, narrow the channel filter, and try Identify Signal on the waterfall.

Use actual RTL-SDR and SDRplay reception to judge signal quality and CPU impact. Synthetic tests cannot establish recognition accuracy on a crowded band.

## Spectrum Explorer

The browser check also runs Explorer.swift. It isolates a weak group in the presence of more than 24 stronger out-of-range signals, checks a range outside an ordinary service, verifies raised local noise suppression and tests grouping with a protected watch. It checks HFCC coordinate parsing, alternate stations, distance, power, light conditions, channel hints, duration filtering and the saved confidence fields. The SongAudioCheck harness adds a generated on-dial signal with no watch and checks sampling, the unchanged tune epoch, deduplication and remote audio continuity.

With a selected but stopped SDR, open **Signal Discovery → Explorer**. Enter 5.920 to 5.950 MHz, choose **Shortwave AM** and click **Tune to 5.935 MHz**. Stay on Explorer as detections update. When the first live spectrum arrives, the start warning should clear, the capture limits should appear and **Use capture** should become available. Stop reception in Receiver Desk and verify the warning returns just once.

For a quick hardware check, start Shortwave AM at 6.050 MHz. Open **Signal Discovery → Explorer**, enter 5.800 to 6.200 MHz and click **Apply range & detect**. Verify the dial stays at 6.050 MHz and Live stays inside the specified range. Choose **Monitor this band** and check the receiver, dial and applied range in the draft. Desk playback should continue. Stop playback before enabling the plan on this SDR.

Back in Explorer, try 5.000 to 8.000 MHz and verify the app explains why that range cannot fit. Reset the range before switching bands. Try an active second band with Automatic and compare its hints. To check report search, confidence, captures and **Watch**, open an archived Signal Discovery session in **Combined report → Details** with the original SDR available. Use a full overnight run to assess unwanted detections.

## Multiple SDRs

The browser check covers shared frequency groups with separate observations, noon-to-noon grouping, older sessions and interrupted checkpoints. The SongAudioCheck native suite runs generated RTL and RSP streams through two receiver engines, switches the Desk during capture, checks both WAVs and receiver labels, stops one stream and verifies only its coverage drops. It checks independent deadlines, the combined text file and reopening the receivers in reverse order.

For a hardware check, set a watch on each SDR and create two **Overnight** plans on different stations with overlapping **Once** schedules. Enable both and switch between radios during monitoring. **Pause** one early and let the other finish. Compare **Background Monitoring → Morning** with **Signal Discovery → Combined report**. Filter by SDR and check both dials and durations. Repeat on the same station and confirm the shared frequency counts once and retains both rows. Check that **Copy report** includes rows hidden by search for the selected morning and receivers.

## Insights and profiles

The browser suite uses temporary per-receiver profiles, a temporary journal and generated spectrum samples. It checks persistence across a restart, time grouping, station recurrence on different dates, candidate noise, opt-in filtering, protection for watches, frequency and range exclusions, first-time alerts, strength and trail history, bookmark media, notes, local coordinates and normalized comparisons.

For a Mac check, save a named setup in **Insights → Profiles**. Inspect a fading trace, bookmark it and reopen it through **Bookmarks → Review → Open & Compare**. In **Live** ignore one peak and restore it under **Filters**. Check that **24 hours** shows UTC time and that the rightmost column matches the clock. Run another listening session using a second setup on the same band. **Compare** should show both labels and shared coverage. Leave **Hide likely interference** off until the learned candidates have been reviewed.

### Mac shortwave intelligence

The native browser suite runs Shortwave.swift with an isolated receiver fixture. It checks live priority, expired listings, earlier UTC days, per-receiver history, suppressed samples, saved arrival filters and the terminator in both solstices and near an equinox. Discovery.swift verifies confirmed DX metadata and the original audio and waterfall on edit, reopen and export.

For a field check, open Signal Discovery → Shortwave and update HFCC. Apply a position in Explorer and select a mapped listing. Check its path, zoom and other listings at the same site. With Shortwave AM and hunting active, compare Best bets → Live only with Live. Add one broadcaster to the arrival list, enable selected-only alerts and check Alerts & saves when its carrier appears. Confirm that the dial stays put. After several samples refresh History. Record a tuned carrier and use DX logbook → From journal to log it. Verify that Review → Open & Compare retains the clip and waterfall. A tentative entry must never increment a country count.

### Band patrol, shortwave refinements and local training samples

The native suite checks overnight windows crossing midnight, paused intervals excluded from coverage, saved band visits and historical highlights. Shortwave fixtures check upcoming listings across UTC midnight, near-match boundaries, retained carriers and confidence. The SongAudioCheck harness covers synthetic I/Q, WAV, classification review, deletion, bounded storage and the older Desk patrol’s retuning, dial restoration and manual takeover.

Run the full two-minute preset on generated radio streams with the following command.

```sh
SKYWAVE_LONG_PATROL=1 SKYWAVE_SONG_BUILD=.build/Hunt-Mac zsh Tests/SongAudioCheck/run.sh
```

The optional test keeps one simulated RSP fixed and polls a simulated RTL for 120 real seconds. It checks two visits, per-range reception, audio and I/Q associations, deadline cleanup and the original dial. No physical SDR or audio output is required.

1. With an earlier saved patrol, connect its SDR and open **Background Monitoring → Plans**. Confirm a compatible patrol appears once, paused, with its ranges, dials and daily windows intact. Reopen Skywave and check for duplicates. Compare the original settings under **New plan → Band Patrol**. Review the mode on older custom ranges before enabling them.
2. Choose **New plan → Shortwave presets**, select a free HF-capable SDR and choose **Two-minute test**. Use **Customize patrol visit → Dial MHz** to set 9.395 and 6.050 MHz for the two one-minute visits. Check **Preview** and adjust the start and end times if needed to allow a full two minutes. Choose **Enable once** before the start.
3. In **Live**, verify both Shortwave AM visits and check that Desk tuning stays protected. After the plan releases the receiver, expand **History → Band patrol** and compare the two ranges, visit counts, fresh reception and signal checks. Try **Five shortwave bands** for a longer run. Check any training options before enabling it and review the coverage and highlights the next morning.

For archive compatibility, open a completed Signal Discovery Broadcast AM session in **Combined report** and its **Details** sheet. In both views, choose **Reception history & station matches…** and compare the activity bars with the saved range totals. Inspect a frequency across visits, change the training sample and check the UTC match detail. Select a quiet band and verify the empty state. Recheck HFCC and confirm the original report remains unchanged. The offline fixtures check detection minutes on either side of an airtime boundary, hidden peaks, an adjacent frequency, a different receiver and session, and missing history or schedules.

### Phase 14.3 · Train & compare and overnight capacity

The browser suite runs storage and whole-night partition checks by default. Run `SKYWAVE_SIGNAL_BUILD=.build/Hunt-Mac SIGNAL_MODEL_TRAIN=1 zsh Tests/SignalIDCheck/browser.sh` after a Debug build to fit a candidate on isolated fixtures, reproduce the baseline matrices, compare on held-out examples and verify cancellation and saved results. The tests never use your reception library.

Use a test library and open **Signal Discovery → Saved → Training samples…**. Confirm the shared meter shows limits of 10,000 samples and 4 GiB. In a background plan, open **Automatic Captures…**, turn on **Collect training samples**, check the free-space reserve and choose **Apply to plan**. Save and enable it. With 500 earlier samples, collect another eligible signal and verify the count increases while the original entries remain. Check that collection stops at the end of the run and the saved plan keeps its options. Open the training count in **History** and **Morning** to verify the run filter.

1. Start with only unreviewed samples. Open **Train & compare** and verify the app points you to **Review samples** before training. Use **Family** to label an independently verified example, select **Confirmed** and click **Save review**.
2. With one night of eligible confirmations, run **Train & compare**. Both models should have results on the same two synthetic tests. No real comparison should appear for observations used for training.
3. Confirm a distinct example on a second night. Include observations from both receivers on either side of midnight. Verify that the newest eligible night stays together for testing, including both receivers. Confirm that unsupported labels, unreviewed captures and conflicting examples stay out of the comparison.
4. Check **Open model folder** in **Train & compare** for a new model and `Comparison.json`. Verify the previous run is still in its own folder. Reopen the panel and verify the latest result. **Model check** should still use bundled v2.0. Verify review decisions and receiver tuning are unchanged. Search the offline guide for **Train & compare**.

### Phase 14.2 · Synthetic signals and Core ML

Run `zsh Tools/SignalModel/train.sh --check .build/Hunt-Mac/Build/Products/Debug/SkywaveSDR.app` with the appropriate built app path. This replays the synthetic tests against the deployed model, verifies both confusion matrices and checks the example crops. The native Signal ID suite exercises abstentions, coarse resolution, label matching and unreviewed counts. SongAudioCheck tests signed off-dial and on-dial FFT placement, cancellation, incomplete windows, default opt-out and raw storage separation.

Open **Training samples → Model check → Synthetic tests**. Select AM and inspect the family breakdown. Change the session and check **Your captures**. Unreviewed data alone must show zero comparisons. For live collection, use **Receiver → Watchlist → Training samples… → Samples → Media options…**. Opt in to **Fine spectrum** with **Raw I/Q** off, then check a new sample for a narrow plot after collection. The Files button should show no Capture.cu8. Verify the dial stays fixed. Use a separately reviewed session to assess on-air performance.

### Phase 14.1 · Dataset quality

The native check uses a temporary local dataset to exercise resolution, gain normalization, invalid crops, missing media, label conflicts, queue selection, duplicate inputs and fresh exports after review or deletion. SongAudioCheck also exercises the earlier Desk patrol with two UHF ranges in GMRS FM, the shortwave switch off and restoration of the prior dial and range.

Open **Signal Discovery → Saved → Training samples… → Dataset quality**. Select an archived Signal Discovery patrol and check that even ranges with no samples are shown. Choose **Review samples** to inspect a representative trace and its resolution. Switch back to **All samples** to see every retained example. In a test library, confirm one known signal, export the dataset, then change that review to Rejected. Verify it disappears from Exportable and that rejected or unreviewed labels never appear in a new export.

### Phase 13.5 · Receiver Desk Explore

The native SwiftUI check includes synthetic spectrum tests for five listening modes, ambiguous carriers, adjacent signals, retunes, stale and overloaded frames, replay and viewport limits. It checks exact-frequency pin hints and the expiry and isolation of recent stereo and RDS evidence. SongAudioCheck drives the production FFT with noisy AM, NFM, WFM and suppressed-carrier USB and LSB samples, including a 105.300 MHz FM broadcast with 23 kHz peak deviation while listening in AM. It also verifies that high-resolution WFM detail runs only during Explore and preserves the audio generation and discovery data.

On a live SDR, tune a strong local FM station and choose **Mode → Explore**. Select **AM** under **Listen as** and leave the frequency alone. Look for **Suggested · WFM** and choose **Apply**. Confirm that WFM audio returns on the same frequency. If only **Pinned · WFM** appears, the saved preset is available but the live estimate was inconclusive. Try a quiet unpinned dial and verify that no old suggestion persists. Check that selecting a normal service restores the usual waterfall limits. Verify phone-owned receivers remain under phone control.

### Phase 14.4 · Training readiness

Run the browser suite with `SIGNAL_ID_LIVE_LAYOUT=1 SIGNAL_MODEL_TRAIN=1` for all checks, including offscreen dashboard snapshots, temporary training runs and matching test results. These tests use isolated files.

1. Open **Training samples… → Readiness**. With a fresh library, check that all ten bars show zero and that the suggestions cover all ten families. An unreviewed library can show priority reviews with zero progress.
2. Review a known trace. Use **Family**, select **Confirmed**, then **Save review**. Verify its credit and the receiver, antenna, band, margin and time counts. A family with 103 usable samples contributes 100 toward the goal. Its other three remain usable.
3. Check **Collection suggestions**. Adding examples in one search window favors a less represented alternative for the same family. At 100 examples that family leaves the suggestions. The dial and patrol settings stay unchanged.
4. Choose **Review priorities**. Check that repeated session groups and images are skipped, that multiple bands are represented near the top and that the form has no preselected label. Return to **All samples** to see repeats.
5. Confirm known interference via **Family → Noise / interference**. Check **View controls** and the separate **Model check → Your captures** control score. Verify rejecting an AM label, a flat trace or an unknown label does not add a control.
6. In **Training history**, compare two saved runs with identical test sets. Expect percentage-point changes for accuracy. Add a new test-night confirmation and train again. The local change should disappear while the two fixed synthetic comparisons remain available. A broken report must not hide valid results.
7. Choose an archived morning with Signal Discovery sessions from two receivers. Inspect **Training contribution** in **Combined report** and **Details**. Open **Review samples…** on one session, confirm or delete a disposable example and close. Verify the live totals and copied report change, while the original save count stays fixed. Confirm there are no collection switches on a sheet opened from a report.

### Saved discoveries without an SDR

The browser checks cover startup with zero devices, receiver changes while reviewing, captures outside a timer, per-receiver watchlists and activity, archives and location history. Run with `SIGNAL_ID_LIVE_LAYOUT=1` for the offscreen 900 × 600 Saved workspace.

1. Start Signal Discovery without an SDR. **Saved** opens automatically. Check **Training samples…** for the complete library including manual captures, all five review pages and no collection controls. Confirm that the tuning action is unavailable.
2. Open **Review** on one archived Signal Discovery session and check the receiver and date. **Morning report** opens that morning across receivers. Check **Journal…**, **Bookmarks…**, the 24-hour chart, saved watchlists and alerts. Check that changing the saved receiver leaves the Desk selection alone. Reopen a background run in **History** without its SDR and verify its saved waterfalls are still accessible.
3. Check the location selector in **Patterns** and the setup selector in **Shortwave history**. Verify **Compare** and **DX logbook** still open without hardware.
4. Reconnect an SDR, click **Check for SDRs** and verify that the current saved view stays open. Choose **Receiver → Watchlist → Training samples…** to configure live collection. With no radio running, type a disposable review note, unplug the SDR and refresh receiver discovery. Verify the sheet stays open and the note remains unsaved. Reconnect the same hardware to restore its controls.

### Waterfall Inspector

1. Choose a training sample with fine detail. Enter an unsaved note and open **Inspect waterfall**. Verify the note stays editable in Training Samples and the inspector opens in a resizable window. Compare the UTC time, receiver and frequency. Open a second sample, then reopen the first to bring its window forward.
2. Hover near a peak and place A and B at different frequencies and times. Zoom around a marker, pan, resize and choose **Fit**. Check that positions and spacing still agree. A drag at the pan limit must preserve both markers. Check **Clear** and a third click. A timed capture shows age from the top row. An untimed one shows row numbers even when the signal duration is known.
3. Toggle **Fine span**, switch to **Fine spectrum** and measure two peaks. Compare **Snap to peak** on and off. Return to **Waterfall** and verify its original pair. Confirm that a capture without a separate FFT only shows the waterfall.
4. Open the same saved waterfall from monitoring history and Signal Journal. Verify that matching training detail is available while its sample exists. Inspect an imported recording and check its audio scale. Check Studio light, Studio dark and Classic. Verify playback, tuning, saved reviews and source media remain unchanged.

### Phase 14.5 · Guided signal review

The native browser checks use isolated samples to verify evidence ranking, deduplication, HFCC airtimes, conflicting clues, actual Core ML scores, reference image filtering and fallback, explicit review decisions, reversible skips, receiver checks and AM/NFM previews with a stronger mirror signal. With `SIGNAL_ID_LIVE_LAYOUT=1`, the suite also renders the training sheet. The SongAudioCheck suite feeds an off-dial AM signal through the production radio, verifies the saved preview and checks that the tune generation and phone relay remain undisturbed.

1. Open **Signal Discovery → Saved → Training samples… → Samples → Show → Guided review**. Check the availability line on each row. A usable clip should appear before comparable waterfall-only rows. Select a session and verify that its rows are the only candidates.
2. Select a shortwave trace. Check the UTC time, band, width, waterfall description and HFCC hint or schedule status. Turn off **Show hints**, move to another row and verify that the model stays hidden. Turn it back on and check for a score or a reason for declining. The classification and decision must stay unchanged.
3. Choose **Compare & learn** and switch between AM and SSB. Verify the different visual and listening cues. Check **Enlarge**, browse cached wiki images and try a family without a local image. Check that a synthetic fallback is labeled. Leave the classification field blank.
4. Choose **Skip**. Confirm that the next row appears without a saved decision. Select **Restore skipped** and verify that the previous sample is still unreviewed. Try again with unsaved notes and cancel the discard prompt.
5. Reopen **Training samples… → Samples** from **Receiver → Watchlist** with an available SDR. Enable **Collect while detecting**, **Media options… → Dial audio**, **Off-dial audio** and **Fine spectrum**. Leave **Raw I/Q** off. Keep an off-dial analog station inside the live span and turn on detection. For an eligible save check **Play audio**, its listening mode and preview frequency, **Fine spectrum**, unchanged tuning and the absence of a raw capture file. Existing waterfall-only samples stay unchanged.
6. Choose **Tune…**. Check the original receiver and listening mode before tuning. Try a sample from the other SDR and verify a disabled action until you select that receiver in Desk. A running patrol must remain protected. Tuning must leave the verdict untouched.
7. Use **Review samples…** on an archived Signal Discovery session in **Combined report** and **Details**. Repeat with the training sample count on a background session. Check that the session is selected and the collection controls are absent. Choose **Review help** and find **Guided signal review** in the exported offline guide.

### Correct historical profile

The browser suite creates two simultaneous receiver sessions, an older run and manual captures with matching labels and frequencies. It checks strict session selection, profile-only changes, individual and combined text reports, both receiver archive layouts, original backups and stale-editor handling. It also checks saved media, training verdicts, location-only changes, in-memory history, and the original report ordering.

For a manual test with disposable data, open **Combined report** on a finished Signal Discovery timer. Choose **Correct historical profile…**, select an existing antenna name, leave location blank and inspect **Review changes**. Cancel and check the preview was read-only. Repeat and choose **Apply correction**. Use **Open backup** to compare the old files. Check **Readiness → Dataset diversity → Antenna** and **Insights → Compare**. Verify the other receiver and both live profiles still have their original labels.
