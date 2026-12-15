# Signal ID checks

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
