# Priority 4: Kenwood Band A/B listening

Run the receiver/control/audio check with the compile command in the repository README. Default checks use simulated serial/audio inputs, do not play sound and do not open a physical radio. They cover unedited VFO/memory/Call reception, explicit VFO tuning, source and hidden-VFO restoration, squelch, failures/cancellation, frequency/mode limits, band drift and Band B decoder regressions.

ScanCheck `--iphone-receivers` additionally checks actual Mac routing with a simulated Kenwood: Band A NFM, untuned Call listening, whole-radio ownership, default/legacy Band B isolation and restoration. `--kenwood-digital` keeps existing decoders on Band B. RemoteCheck and RemoteLifecycleCheck cover optional status fields, capability negotiation, band commands and existing phone audio/TLS/background behavior. Mac and iOS Simulator targets must build together.

## Quick manual checks

1. **Save a baseline.** Stop Kenwood sessions and save a named setup in Receiver Setup → Radio Configurations. Note both bands, frequency sources, power and TNC/data-band selection.
2. **Select without tuning.** In Receiver Desk select Kenwood, then **Listening band A** beneath its name. Selecting the band must not change the handheld. The packet data band must stay unchanged.
3. **Start without edits.** Leave frequency/mode untouched and Start. Expect Band A's current frequency and Call/memory/VFO source to remain. The label says Band A · USB audio. Open squelch or choose a known local FM signal to confirm audio, volume/mute, audio spectrum and replay. The spectrum is audio, not RF I/Q.
4. **Tune and restore.** With Band A on Call/memory, explicitly Tune a valid local frequency in FM/NFM. Expect a VFO switch and the requested dial, with saved channel contents and Band B tuning/power intact. Stop must restore the original source, hidden VFO, frequency, squelch, display/audio routing and TNC setup.
5. **Check limits.** Band A offers FM/NFM only. Incompatible HF/aviation/broadcast pins remain unavailable. A manually entered out-of-range/gap frequency must report a Band A error. Stop and choose Band B to use its wider ranges/modes. No automatic fallback should retune another band.
6. **Check switching and ownership.** The band selector is disabled while receiving or restoring. Stop → choose B → Start should use Band B. An active APRS/KISS or decoder owner blocks Desk reception until stopped. Decoder features retain Band B regardless of the Desk preference; SDR sessions keep their assignments.
7. **Check iPhone.** With matching builds, select Kenwood in Radio. Choose A while stopped. **Start Current Tuning** preserves the handheld's tuning/source; **Start & Tune** uses the entered frequency/mode and selects VFO. Active band, modes and compatible pins should agree with the Mac. Stop restores the baseline. A second phone's default Band B command must not move an active Band A session.
8. **Finish.** Verify the original setup or restore the named baseline. Reopen the Mac app to confirm the stopped listening-band preference persists. Merely reopening or changing the picker must not start reception.

## Receive-only hardware probe

Run `.build/kenwood-desk-check --live-band-a-audio` only from a local app bundle with the audio-input usage description and permission, with the USB port free. It saves `.build/priority4-hardware-baseline.json`, captures no audio file, opens squelch temporarily, counts samples without playing sound and independently verifies restoration. The connected firmware 1.10 radio passed on November 23, 2026. A physical iPhone and actual voice reception still require the owner's check. No new third-party radio package is used; simultaneous Band A packets plus Band B listening (Priority 5) is deferred by the owner on November 23, 2026. RTL-SDR/SDRplay already provide independent listening alongside Kenwood packets, so the shared-control complexity has limited benefit for this setup. Existing Kenwood session ownership is retained; no Priority 5 physical probe was run.

## Independent Receiver Desk regression

Automated ScanCheck `--desk-independence` covers both SDR start orders, retained frequency/mute/volume, starting Kenwood alongside both SDRs, failure statuses, isolated Stop, phone sharing/disconnect, decoder ownership and window-close cleanup. KenwoodDeskCheck also simulates firmware rejecting redundant TNC Off writes and verifies cancelling an audio-permission wait cannot later open the radio.

1. Start RTL-SDR at 100.000 MHz FM; mute it and note its controls/status.
2. Select SDRplay. Expect editable tuning controls, then tune/start 101.100 MHz FM. RTL must remain Receiving in Receiver activity.
3. Select Kenwood, Start on the chosen band and explicitly Tune a supported local FM frequency. Both SDRs must remain Receiving. Receiver activity stays above the tuning controls. The activity area grows with active rows, with no overlap into the spectrum/waterfall at the minimum window size or with Signal Controls open.
4. Return to each SDR. Its frequency/mode/mute/volume and Stop control must match its own session. Switch back to Kenwood and check its actual band/frequency.
5. Stop one SDR from its activity row. Only that row/session should stop; the other SDR and Kenwood keep receiving.
6. Stop Kenwood. Expect restoration progress followed by Stopped and verified original settings; stop the remaining SDR. The activity pane should say No active receiver sessions.

On TH-D74 firmware 1.10, a redundant `TN 0,0` can return a rejection. A fresh TNC readback skips only an already-matching Off mode/data-band request; explicit data-band changes still require write/readback verification.

Live Mac validation on November 23, 2026 passed with RTL-SDR Blog V4 at 100.000 MHz, SDRplay RSP2pro at 101.100 MHz and TH-D74 firmware 1.10 Band B at 146.520 MHz receiving together with muted Mac playback. Returning to RTL restored editable controls and its original dial; its individual Stop left the other two receiving. Kenwood Stop restored the saved supported-settings baseline, confirmed by an independent serial read, and all test sessions were then stopped. No RF transmission was performed. Physical iPhone validation remains outstanding; simulator builds and routing checks cover the shared-engine changes.

### Desk audio + Digital Modes + Band A layout

Start RTL-SDR in Receiver Desk at 94.9 MHz, then start SDRplay in Digital Modes at 14.074 MHz. Select Kenwood Band A in Receiver Desk and note the top selector position. Start, wait for Receiving, then Stop Kenwood twice. The selector header must retain its compact, fixed height through permission/start/receive/restore states. The activity pane must grow to show all three rows (RTL Desk playback, SDRplay Digital Modes and Kenwood Band A) without scrolling; RTL remains receiving throughout. Kenwood Stop must remove only its own activity row and shrink the activity area, with the SDR frequencies and reception unchanged. Check both wide and narrow windows, and Signal Controls open/closed.

With all three sessions running, briefly open Kenwood squelch on a quiet FM channel. Its audio level and spectrum should update steadily, with the waterfall advancing about ten rows per second rather than pausing between occasional frames. Close squelch again: silent audio should fall to -120 dBFS, and new dark rows should continue to advance. Verify mute affects playback without freezing the graphs. Keep the SDR frequencies and statuses unchanged throughout.

After building the macOS target into `.build/Xcode`, run `zsh Tests/KenwoodSpectrumCheck/run.sh` for the production-view refresh regression. It hosts the actual ReceiverView/KenwoodDeskView with simulated USB AF and continuous 20 ms receiver-status notifications. It checks regular audio/FFT publications and silent-frame updates without playing audio or opening hardware. Before the timer-lifetime fix this scenario produced only one update in three seconds.

The production Host render check on November 23, 2026 used simulated RTL playback, SDRplay Digital Modes and Kenwood Band A audio. The selector-header divider remained at pixel 168 (84 pt at 2× scale) before reception, while receiving and after Stop. All three receiving rows remained visible in the top pane, and independent receiver assignments and RTL 94.9 MHz tuning were unchanged.

Live verification of that exact sequence also passed in the rebuilt app: RTL-SDR Blog V4 at 94.9 MHz, SDRplay FT8 at 14.074 MHz and Kenwood Band A at its current 144.390 MHz all reported Receiving in the top pane. The selector and Location Profile stayed in place through Kenwood start/receive/Stop. Kenwood reported original settings restored afterward; RTL playback and SDRplay Digital Modes were left running. No RF transmission was performed.

**Compact idle activity:** Relaunch with no active sessions. Receiver activity and No active receiver sessions appear on one line with no reserved empty rows. Starting one, two and three sessions grows the pane by the active row count; stopping sessions shrinks it again. The radio selector header keeps its fixed height throughout.

## iPhone-owned Kenwood status regression

With Local APRS stopped, choose Kenwood Band A in iPhone Radio and Start & Tune 145.520 MHz. Keep RTL-SDR and SDRplay receiving. Receiver Desk must show an **iPhone Radio · Kenwood · Band A** row at the top regardless of its receiver picker selection. Verify frequency/mode updates after retuning, presence while Live Audio is off, and **Restoring settings** after Stop Kenwood from the Mac row. Only that Kenwood session should stop; the SDRs continue and the row disappears after restoration.

The phone keeps compatible pins only and reports compatible/total/hidden counts for the selected band. Compare A, B and RTL-SDR; zero compatible pins must explain that pins are hidden rather than ask to create new ones. Mac/phone versions without the optional filter field remain compatible.

`zsh Tests/KenwoodDeskActivityCheck/run.sh` renders the actual activity view with simulated iPhone Kenwood ownership while inspecting either SDR, including Stop/restoring state. ScanCheck `--iphone-receivers` checks read-back metadata, retuning and restoration through the real phone router, plus A/B/SDR pin filtering. These tests do not open physical radios.
