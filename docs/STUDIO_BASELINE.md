# Receiver Desk · Phase 0 baseline

The annotated tag `pre-studio` identifies Classic at `5ca52f15a746a7953c6c588d7f5f9e465be6db74`. Branch `codex/studio-redesign` started from this commit on `main`. Use the tag for comparisons as the branches advance. The Mac includes Signal Discovery through Phase 14.5. Both Mac and iPhone support adaptive squelch. Classic has no layout switch yet.

## What Classic provides

| Area | Behavior to preserve |
| --- | --- |
| [Apps](../SkywaveSDR/ReceiverSidebar.swift) | The 192 pt scrolling sidebar has 12 collapsible groups, a selected Receiver Desk label and 62 window shortcuts (61 without Broadcast TV under `SKYWAVE_WITHOUT_ATSC`). Keep window IDs, separate APRS maps, Receiver Setup, iPhone Remote, Signal Discovery, Signal ID, help and credits reachable. |
| [Desk](../SkywaveSDR/SkywaveApp.swift) | Listening receiver pickers, activity rows with owner, status and applicable Open/Stop actions, location profiles, pinned station Tune/Edit/confirmed removal, receiver details and status bars. Inspecting a busy receiver preserves its assigned service. |
| SDR listening | MHz entry, Tune, Start/Stop, mode, Explore and Listen as, station metadata, Force Mono, HD program, Replay/Go Live, Song Identification, mute and volume. Preserve mode, hardware and ownership restrictions. |
| Spectrum | Live spectrum and waterfall, level range, smoothing, telemetry, zoom/Fit, Freeze/Resume, detection, signal identification, pinning and Full FM snapshot refresh. Right-click inspects a trace without retuning. |
| [Signal Controls](../SkywaveSDR/ReceiverDeskControlsView.swift) | RTL gain and tuner bandwidth. SDRplay input, LNA, automatic/manual IF gain, IF width, broadcast notch and DC/IQ corrections. Keep overload and error feedback, channel width and defaults, Off/Manual/Adaptive squelch, noise reduction, blanker, automatic/manual notch, passband, presets, help and Reset Filters. Reset preserves squelch. |
| [Kenwood TH-D74](../SkywaveSDR/KenwoodDeskView.swift) | USB radio and audio selectors, stopped-only A/B selection, mode, step, VFO, radio squelch, battery and last-read status, 48 kHz mono audio plots and replay. Bluetooth APRS shows packet activity. Honor other owners, including D-STAR and GPS. |
| [Radtel RT-950 Pro](../SkywaveSDR/RadtelCableAudioView.swift) | Physical radio identity, Link freshness, battery, GPS, APRS, A/B/C controls, reviewed tuning and squelch. The radio chooses the audio slot. USB Link supports 12 kHz mono audio, plots and recording. Bluetooth Link provides state and tuning. |

The mock illustrates layout. Instant transport changes, Kenwood noise reduction and starting Radtel audio by pressing Record would require separate behavior changes.

## Boundaries for a layout change

Keep `ReceiverDeskHostView` and `ReceiverView` mounted once. Their disappearance handlers stop Kenwood, finalize Radtel audio, unbind song identification, close Desk routes and stop exploration and Discovery. Switch the layout below these handlers. Reuse [receiver selection](../SkywaveSDR/ReceiverDeskSelection.swift), the existing timers, per-radio settings and review lifetimes. Keep high-rate samples out of sidebar updates.

Protect session ownership in `SkywaveSDR/FMScan.swift`, radio acquisition, DSP and audio, Kenwood and Ferrite transports, decoder helpers and stored profiles. Keep `Shared/`, `SkywaveRemote/`, `LiveActivityShared/`, `SkywaveLiveActivity/`, the Mac remote server/router and their wire formats compatible. A Mac-only layout needs no new radio runtime or iPhone feature.

## Manual Classic and Studio comparison

The installed copy in `/Applications/Skywave SDR.app`, the signed `~/Applications/Skywave Classic.app` and the archive under `~/projects/skywave_sdr/Deliverables/Baselines/pre-studio` are reserved for the owner. Leave them untouched during development. The installed and saved builds share preferences and application data. Use separate build products under `.build/Studio` and isolated test data. Never start two copies against the same radios.

Run each case first on the tagged build, then on the candidate with matching hardware, settings, data and window size. Once both layouts exist, also switch Classic → Studio → Classic **in one live window**. Record build, OS, radio, result and evidence per case. Leave unavailable hardware cases open.

- [ ] **Layout.** Compare 900 × 680 pt minimum, 900 × 750 with expanded live controls, 1100 × 800 default and 1320 × 900 wide. Cross the 820 pt available plot-area breakpoint. Classic moves its 255 pt side controls below the plots when narrow. Check empty, busy, disconnected and multiple activity rows. Scroll to the last control.
- [ ] **Access.** With keyboard navigation and VoiceOver, check focus order, visible focus, group expanded/collapsed values, selected receiver, read-only frequency, named icon buttons and empty plots. Verify Return to tune, Return/Escape to save/cancel a pin edit, ⌥⌘I for Identify Song and ⌘? for Help. Exercise every sidebar shortcut in the applicable edition.
- [ ] **Two SDRs and phone.** Run RTL-SDR and SDRplay at different dials, levels and squelch settings. Inspect a decoder-owned radio. Share a stream with Skywave Remote. Toggle layouts, resize and hide controls. Verify audio, ownership, tuning drafts, replay, frozen waterfall, pins and running Discovery remain intact. Check phone tuning updates and disconnect.
- [ ] **Kenwood.** Separately test USB listening and Bluetooth APRS. Confirm busy controls stay locked, opening the map reuses its connection and layout changes send no commands. Explicitly stop USB listening and verify restoration.
- [ ] **Radtel.** Compare Bluetooth-only and USB Link. Record on USB, mute Mac playback, select a different control slot, inspect another receiver and return. Verify recording continues, audio follows the radio and Review sends no tune. Cancel the review and check invalidation after link loss. Stop & Save and inspect the recording.
- [ ] **Lifecycle and performance.** Compare idle and live CPU, memory, waterfall responsiveness and audio gaps over equal intervals. Capture matching screenshots. Separately close the Desk and verify cleanup, including uninterrupted phone-owned streams. Test sleep, wake and quit with receive-only sessions.

## Evidence and gaps

The source was clean at the tagged commit for the baseline Mac build. Xcode 27.3 (27C47) on macOS 27.2.1 produced a Debug arm64 Mac build under `.build/Studio/baseline` and an unsigned generic iOS Simulator build of SkywaveRemote and its extension under `.build/Studio/remote`. The audio buffer checks passed for replay, stereo, recovery and retuning. The native Signal Controls check passed for receiver settings, phone command routing, gain, squelch, filters and stale requests.

The isolated 1320 × 940 pt reference run used a simulated SDRplay at 146.520 MHz, independent iPhone RTL-SDR at 101.100 MHz, USB APRS status, Discovery and a third receiver scanning FM. Removing the Desk stopped its own playback and Discovery exactly once and preserved the independent phone, APRS and scanner activity. The local capture is `.build/Studio/tests/receiver-desk/baseline.png`. A 5.39 s sample used 30.7% of one CPU core, with 134.4 MiB peak process RSS. This short offscreen sample ran during compilation. Use repeated runs under comparable load before judging performance.

[December 1 development notes](../PROGRESS.md#radtel-usb-cable-audio-recording-and-receiver-desk-controls--december-1-2026) record 299 cable-audio checks and a short physical receive test. Offscreen rendering had native-control compositing limitations. These historical results predate this checkpoint.

Useful regression suites include [ScanCheck](../Tests/ScanCheck/), [ReceiverDeskPhoneCheck](../Tests/ReceiverDeskPhoneCheck/), [KenwoodDeskActivityCheck](../Tests/KenwoodDeskActivityCheck/), [KenwoodBluetoothMacCheck](../Tests/KenwoodBluetoothMacCheck/), [RadtelAudioCheck](../Tests/RadtelAudioCheck/) and [SignalControlsCheck](../Tests/SignalControlsCheck/). On-screen interaction, assistive technology, physical radios, real audio continuity and a paired phone still need a hands-on comparison.

## First Studio comparison (Phase 1)

The first milestone changes the selector position, sidebar and tuning area while keeping a single desk mounted. New installations and unrecognized preference values use Classic. The segmented Settings control and the View menu both write the Mac-only `ReceiverDeskLayout` preference. The host, live radio panels and timer remain in the same SwiftUI hierarchy. The same signals, pins, replay controls and hardware restrictions apply to both layouts.

Both Mac Debug editions passed the [simulated desk comparison](../Tests/ReceiverDeskLayoutCheck/) with 100 switches per edition, including 20 during replay. The check verifies that the listener, phone, scan and Discovery keep their assignments and the actual close path still runs. The simulated Kenwood input continued across layout changes. A Radtel cable recording retained all 9,216 frames in a single WAV and the pending tuning review survived both changes. All 301 standard Radtel checks passed. Signal Controls, audio, Discovery and the encrypted remote loopback checks also passed.

For a visual A/B comparison, open `baseline.png`, `classic.png`, `studio.png` and `classic-return.png` from the same isolated output directory. These diagnostic screenshots use simulated signals and a stand-in receiver selector. That first pass retained the dark theme and original signal controls. The [Studio A/B guide](STUDIO_AB.md) covers the subsequent app library, inspector and receiver designs. Peak process memory includes previous captures and a second Settings window in the Studio sample. Repeat profiling on hardware before drawing release conclusions.
