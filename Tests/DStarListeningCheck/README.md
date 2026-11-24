# D-STAR speaker-audio checks

Build the Mac Debug target into `.build/Xcode`, then run:

```sh
zsh Tests/DStarListeningCheck/run.sh
```

The injected inputs check ownership and ordinary analog-phone unavailability/release, USB-connected versus sample-driven listening status, unknown band/frequency/modulation, stable connection publications under repeated audio updates, mute independence from captured audio, replay-only signal updates, Stop and queued late callbacks, denied/cancelled permission, input-start failure, initial sample timeout and later sample loss. Fake SDRs must retain their running state without writes during these lifecycle checks. No physical devices are opened by default.

`--render` adds production-view bounds checks and bitmap snapshots of the D-STAR window at 760 × 820 and its 600 × 500 minimum, plus Receiver Desk with the D-STAR owner. Artifacts are under `.build/dstar-listening`. AppKit bitmap capture can omit native control content; these images alone do not establish visual correctness of every control. The window uses a scrollable vertical layout, wrapping status text, reserved status space and an isolated playback observer; existing Receiver Desk dimensions and activity-row sizing are retained.

The Mac and iPhone Simulator targets must build together. Existing ScanCheck `--kenwood-digital` and `--iphone-receivers` exercise the shared Kenwood activity and phone routing paths. The ordinary analog source must name D-STAR as the blocker while capture is active; only clients advertising the new D-STAR capability are offered the separate shared-audio source.

The phone step checks production source discovery/status and capture-to-PCM relay with one input/lease, no phone tuning/receiver Stop, unmodified live samples despite Mac mute/volume/replay, pause/disconnect without stopping Mac, relay detach and a new capture UUID without old delivery resuming. The phone never starts this Mac-owned capture. [RemoteLifecycleCheck](../RemoteLifecycleCheck/README.md) separately exercises the production iPhone client's D-STAR status/audio/restart behavior over encrypted loopback transport, with iOS platform output stubbed. Native iPhone audio, background scheduling, route changes and audible on-air voice still require the physical apps.

The later receive-control step adds [focused CAT checks](../DStarReceiveCheck/README.md). The audio harness now also verifies timestamped historical frequency/mode after Read Radio and Stop during a pending receive-control write: the audio owner stays reserved until cancellation, rollback and serial cleanup finish. Audio Start itself still sends no CAT commands. Successful explicit tuning changes persist after Stop.

## Live USB check

The harness's `--live-usb` mode uses the production D-STAR model with actual serial/audio **discovery** and USB audio capture. It requires exactly one connected TH-D74 identity and one 48 kHz Kenwood input, refuses an input already running elsewhere, and captures sample counts/levels for ten seconds with Mac playback disabled. It opens no serial connection and sends no tuning, routing, PTT or packet commands. It writes no audio recording. Use a development-signed application bundle with microphone usage text and the owner's approval for audio-input permission. Check separately that no other running app owns the Kenwood's serial connection before starting this cross-process test.

Sample delivery establishes USB compatibility only. The owner must still verify audible on-air D-STAR voice, Mac volume/mute, Replay/Go Live, and close/Stop in the actual app. Keep the radio's DV/DR channel, AF routing and single-band selection set on the handheld. A quiet channel is not evidence of a decoder failure.

November 24, 2026: with the owner's explicit audio-input approval and the handheld reported in DV/DR, the development-signed probe received **491,904 mono samples** in about ten seconds and verified the input was no longer running afterward. Peak RMS was **−120 dBFS** (silence). This confirms the production capture/lifecycle path on the connected radio; it does not establish audible D-STAR decoding. Mac Debug, iPhone Simulator, focused lifecycle checks, existing phone routing checks and all 24 existing Kenwood digital/two-SDR combinations passed.
