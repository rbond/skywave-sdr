# D-STAR receive controls

The post-text/data regression also exercises the two independent `KenwoodSetupModel` readers used by Receiver Setup and Local APRS Map. The persistent data-mode guard must reject both without serial traffic, direct the user to Review Radio Control Recovery, refuse acknowledgement while a data connection is active, display available controls after acknowledgement instead of a stale blocker, and allow both injected readers after explicit manual-control confirmation. No real radio is opened by this check.

Build Mac Debug into `.build/Xcode`, then run `zsh Tests/DStarReceiveCheck/run.sh`. The harness links the production module and uses a simulated TH-D74; it never opens physical hardware. Run `zsh Tests/DStarListeningCheck/run.sh` as well for audio/ownership integration, including Stop while a control write is awaiting a reply.

Coverage includes both bands, single-band activation before tuning, DV frequency/mode read-back, squelch, Call/memory-to-VFO behavior without saved-channel writes, rollback of hidden VFO and source on rejected writes/cancellation, stale preview rejection, TNC/automatic-beacon/range/source refusal, DR source read/squelch, port ownership and audio-owner reuse, local verified DV selection persistence/removal without radio writes, and audio Stop holding ownership until serial cancellation/recovery finishes. Existing optional iPhone band snapshots already support DV/DR; phone control/audio and APRS startup remain protected by the same whole-radio lease.

## Live findings — November 24, 2026

The connected TH-D74 firmware 1.10 answered read-only PC commands in DV: Band A, Call, 144.000 MHz, normal AF, single-band display, TNC Off. This establishes that DV demodulation itself does not prevent PC control; a digital **data-interface** session can still make PC control unavailable.

Receive-only probes established:

- In single-band mode, setting mode/source on the inactive band is rejected. The production adapter activates the chosen band first.
- Band B accepted DV (`MD 1,1`), 145.670 MHz (`FQ`), squelch level 2 and active-band selection (`BC`).
- Direct DR mode (`MD 1,7`) and alternate digital source (`VM 1,3`) were rejected even after band activation. No DR-switch button is exposed. Select DR and its repeater on the handheld, then Read Radio; source 3 is not converted to VFO because its repeater selection cannot be safely captured/restored through the supported fields.
- After the probes, all queried fields for both bands, including raw VFO blocks, matched the captured baseline. No PTT, packet, beacon or RF-transmit commands were sent. The original Band A Call selection and Band B FM VFO were restored.

Evidence is under `.build/dstar-controls/`: `live-controls.log`, `live-dr.log`, `live-baseline.json`, `live-final.json`, and `after-rejection.json`. The experimental probes remain local build artifacts; the production adapter contains only the verified DV/squelch actions and queries. Successful explicit controls retain their settings; only failed/cancelled transactions roll back.

The harness also supports `--live-read` for the production controller's query-only path. Check that no other process owns the serial port first. The final live check passed through this path and captured both bands in `production-read.json`, released the port, and printed `production-live-read.log` without setting writes. Mac Debug/signature, iPhone Simulator, both focused harnesses and the existing Kenwood Desk harness passed after the final code changes.

With the owner subsequently selecting a local repeater on the handheld, the production Read Radio path reported **Band A, 145.350 MHz, DR (mode 7), source 3, squelch 1**. A receive-only squelch check accepted level 2 and restored level 1; all queried fields, including both VFO blocks, matched before/after. The production USB capture path then delivered **489,472 mono samples** in about ten seconds and closed the input cleanly. Audio was silent (−120 dBFS), matching the owner's report of no traffic. No repeater/source/frequency changes, playback, recording or transmit commands were used for this DR check. Evidence: `manual-dr-read.log/json`, `manual-dr-squelch.log`, `manual-dr-before.json`, `manual-dr-after.json`, and `manual-dr-audio.log` under `.build/dstar-controls/`.

Audible on-air voice still requires an active D-STAR signal. Native control bitmap capture is incomplete on this system, so automated window bounds alone are not a complete visual verification. The new controls use the existing scrolling column below playback and do not redesign Receiver Desk. No new decoder, codec, driver, helper or Windows runtime was introduced.

Protocol references: [Kenwood operating tips](https://www.kenwood.com/i/products/info/amateur/pdf/TH-D74AE_IDM.pdf), [LA3QMA mode commands](https://github.com/LA3QMA/TH-D74-Kenwood/blob/master/commands/MD.md), [source commands](https://github.com/LA3QMA/TH-D74-Kenwood/blob/master/commands/VM.md).
