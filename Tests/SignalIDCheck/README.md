# Signal ID checks

## Skywave Help

The suite also reruns all 51 AM depths and seven held-out samples in the classifier help experiment through the built Core ML model. It compares the top two scores and the decision against `ClassifierExamples.json`. When updating the model, refresh the recorded examples and review the version, thresholds and benchmark figures in the article together.

Use `zsh Tools/Help/export.sh .build/Hunt-Mac/Build/Products/Debug/SkywaveSDR.app/Contents/Resources "Skywave Help - Offline.html"` to export the built guide. Open the file offline and search for **Core ML**. Try 0%, 48% and 50% AM depth. Expect Carrier, Unknown and AM respectively. Choose Other and check that the result stays Unknown even with a high score.

The browser suite checks the actual Debug app bundle for readable, current help files, validates every topic and related link, and exercises searches such as “Why is Live only empty?” and “Where is Watch?”. To add a topic, register its ID and sidebar group in `SkywaveHelpCatalog.swift`, add a section to the corresponding `Help*.md` file in the Mac target and place a `SkywaveHelpButton` on the screen. Pass a read-only status expression when an action can be blocked. Skywave evaluates it when the button is clicked.

For an offline check, disconnect the SDR and open **Help → Skywave Help**. Press **⌘F**, search for “Load Recording” and press Return. Expand the topic, follow a related link and go back. Check a popover inside a sheet and open the full guide without losing the draft. During a live session, open Help on a frozen observation and a busy receiver. Confirm that the picture, selection, tuning and timer stay intact.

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

## Overnight sessions

The native Signal ID suite simulates nine hours of reception across midnight, including quiet time, simultaneous peaks, a return after a fade, a ten-minute disconnection, a stale frame, retuning, free-space changes, save limits, report persistence and checkpoint recovery. The native SongAudioCheck suite runs a short real timer against a generated shortwave stream while recording a watch. It checks that timer expiry releases the sleep hold and preserves listening.

For a field check choose **Signal Discovery → Overnight → Duration**, set two minutes and start on a live SDR. Check that the countdown moves and that coverage grows even on a quiet band. Verify **Morning report** appears at expiry, detection is off, the receiver stays on frequency and **Reports** contains a readable text file. A full unattended hardware run remains a separate field test.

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

For a quick hardware check, start Shortwave AM at 6.050 MHz. Open Signal Discovery → Explorer, enter 5.800 to 6.200 MHz, and click Apply range & detect. Verify the dial stays at 6.050 MHz and Live stays inside the specified range. Try 5.000 to 8.000 MHz and verify the app explains why that range cannot fit. Reset the range before switching bands. Try an active second band with Automatic and compare its hints. A timed two-minute run can validate report search, confidence, captures and Watch. A clip requires an eligible signal on the dial. An actual overnight run is needed to measure the change in unwanted detections.

## Multiple SDRs

The browser check covers shared frequency groups with separate observations, noon-to-noon grouping, older sessions and interrupted checkpoints. The SongAudioCheck native suite runs generated RTL and RSP streams through two receiver engines, switches the Desk during capture, checks both WAVs and receiver labels, stops one stream and verifies only its coverage drops. It checks independent deadlines, the combined text file and reopening the receivers in reverse order.

For a hardware check, start both radios on different stations. Set one watch per radio and choose **All receivers → Start all eligible** with an end time a few minutes away. Switch between radios during monitoring. End one early with **End & save** and leave the other until its timer expires. Check **Combined report** for both sessions, filter each SDR and compare their dials and durations. With both receivers tuned to the same station, check that a shared frequency group counts once and retains both rows.

## Insights and profiles

The browser suite uses temporary per-receiver profiles, a temporary journal and generated spectrum samples. It checks persistence across a restart, time grouping, station recurrence on different dates, candidate noise, opt-in filtering, protection for watches, frequency and range exclusions, first-time alerts, strength and trail history, bookmark media, notes, local coordinates and normalized comparisons.

For a Mac check, save a named setup in **Insights → Profiles**. Inspect a fading trace, bookmark it and reopen it through **Bookmarks → Review → Open & Compare**. In **Live** ignore one peak and restore it under **Filters**. Check that **24 hours** shows UTC time and that the rightmost column matches the clock. Run another listening session using a second setup on the same band. **Compare** should show both labels and shared coverage. Leave **Hide likely interference** off until the learned candidates have been reviewed.

### Mac shortwave intelligence

The native browser suite runs Shortwave.swift with an isolated receiver fixture. It checks live priority, expired listings, earlier UTC days, per-receiver history, suppressed samples, saved arrival filters and the terminator in both solstices and near an equinox. Discovery.swift verifies confirmed DX metadata and the original audio and waterfall on edit, reopen and export.

For a field check, open Signal Discovery → Shortwave and update HFCC. Apply a position in Explorer and select a mapped listing. Check its path, zoom and other listings at the same site. With Shortwave AM and hunting active, compare Best bets → Live only with Live. Add one broadcaster to the arrival list, enable selected-only alerts and check Alerts & saves when its carrier appears. Confirm that the dial stays put. After several samples refresh History. Record a tuned carrier and use DX logbook → From journal to log it. Verify that Review → Open & Compare retains the clip and waterfall. A tentative entry must never increment a country count.

### Band patrol, shortwave refinements and local training samples

The native suite checks overnight windows crossing midnight, paused intervals excluded from coverage, saved band visits and historical highlights. Shortwave fixtures check upcoming listings across UTC midnight, near-match boundaries, retained carriers and confidence. Use the Mac Debug build with the SongAudioCheck harness for synthetic I/Q, WAV, classification review, deletion, bounded storage, background retuning, dial restoration and manual takeover.

Run the full two-minute preset on generated radio streams with the following command.

```sh
SKYWAVE_LONG_PATROL=1 SKYWAVE_SONG_BUILD=.build/Hunt-Mac zsh Tests/SongAudioCheck/run.sh
```

The optional test keeps one simulated RSP fixed and polls a simulated RTL for 120 real seconds. It checks two visits, per-range reception, audio and I/Q associations, deadline cleanup and the original dial. No physical SDR or audio output is required.

For a field check start in Broadcast AM at 9.395 MHz. Select Overnight → Edit plan… → Two-minute test → Use 2-minute test. Confirm that Start patrol & retune switches to Shortwave AM with hunting on 9.395 MHz, visits 6.050 MHz, then returns to Broadcast AM on 9.395 MHz. Verify both rows in the saved report. Select Five shortwave bands before the overnight run and re-enable optional training collection after the test ends. Review the per-band coverage and highlights the next morning. Check manual override separately by changing the dial in Desk. The session should finish without undoing that change.

Open a completed Broadcast AM session in the individual and combined morning reports. Choose **Reception history & station matches…** and compare the activity bars with the saved range totals. Inspect a frequency across visits, change the training sample and check the UTC match detail. Select a quiet band and verify the empty state. Recheck HFCC and confirm the original report remains unchanged. The offline fixtures check detection minutes on either side of an airtime boundary, hidden peaks, an adjacent frequency, a different receiver and session, and missing history or schedules.

### Phase 14.2 · Synthetic signals and Core ML

Run `zsh Tools/SignalModel/train.sh --check .build/Hunt-Mac/Build/Products/Debug/SkywaveSDR.app` with the appropriate built app path. This replays the synthetic tests against the deployed model, verifies both confusion matrices and checks the example crops. The native Signal ID suite exercises abstentions, coarse resolution, label matching and unreviewed counts. SongAudioCheck tests signed off-dial and on-dial FFT placement, cancellation, incomplete windows, default opt-out and raw storage separation.

Open **Training samples → Model check → Synthetic tests**. Select AM and inspect the family breakdown. Change the session and check **Your captures**. Unreviewed data alone must show zero comparisons. On the Samples tab opt in to **Fine spectrum** with **Raw I/Q** off, then check a new sample for a narrow plot after collection. The Files button should show no Capture.cu8. Verify the dial stays fixed. Use a separately reviewed session to assess on-air performance.

### Phase 14.1 · Dataset quality

The native check uses a temporary local dataset to exercise resolution, gain normalization, invalid crops, missing media, label conflicts, queue selection, duplicate inputs and fresh exports after review or deletion. The SongAudioCheck suite also simulates a two-range UHF patrol using GMRS FM with the shortwave switch off, including restoration of the prior dial and range.

Open **Signal Discovery → Overnight → Training samples… → Dataset quality** with collection off. Select a completed patrol and check that even ranges with no samples are shown. Choose **Review samples** to inspect a representative trace and its resolution. Switch back to **All samples** to see every retained example. In a test library, confirm one known signal, export the dataset, then change that review to Rejected. Verify it disappears from Exportable and that rejected or unreviewed labels never appear in a new export.

### Phase 13.5 · Receiver Desk Explore

The native SwiftUI check includes synthetic spectrum tests for five listening modes, ambiguous carriers, adjacent signals, retunes, stale and overloaded frames, replay and viewport limits. It checks exact-frequency pin hints and the expiry and isolation of recent stereo and RDS evidence. SongAudioCheck drives the production FFT with noisy AM, NFM, WFM and suppressed-carrier USB and LSB samples, including a 105.300 MHz FM broadcast with 23 kHz peak deviation while listening in AM. It also verifies that high-resolution WFM detail runs only during Explore and preserves the audio generation and discovery data.

On a live SDR, tune a strong local FM station and choose **Mode → Explore**. Select **AM** under **Listen as** and leave the frequency alone. Look for **Suggested · WFM** and choose **Apply**. Confirm that WFM audio returns on the same frequency. If only **Pinned · WFM** appears, the saved preset is available but the live estimate was inconclusive. Try a quiet unpinned dial and verify that no old suggestion persists. Check that selecting a normal service restores the usual waterfall limits. Verify phone-owned receivers remain under phone control.
