# Priority 3: Band A/B APRS and KISS

Run the simulated checks from the repository root:

```sh
zsh Tests/KenwoodPacketCheck/run.sh
```

The checks cover both bands in APRS output and KISS mode, verification on the retained packet transport, no tuning/power writes at Start, no PC polling during reception, failed/cancelled verification restoration, changed-band reconnect rejection, old-sender invalidation, received messages, simulated ACKs and exact reviewed iPhone beacons. The default run does not open a physical radio.

The optional connected TH-D74 check requires the radio's USB port to be free:

```sh
zsh Tests/KenwoodPacketCheck/run.sh --live-band-a-receive
```

It saves a complete supported-settings baseline to `.build/priority3-hardware-baseline.json` and SQLite, prints the setup preview, temporarily configures Band A at 144.390 MHz/FM and KISS/1200 through the same draft/apply path as the app, then starts receive-only reception for eight seconds. It switches A to VFO if needed; in single-band display it also activates A after saving recovery. It preserves display mode, Band B and both power settings. It stops, restores the full baseline and independently rereads both bands, frequency sources, hidden VFOs and TNC/routing settings. No packet sender, ACK, beacon or PTT is enabled. A zero packet count validates the verified connection and restore path, but does not establish on-air packet reception. Configuration coverage is limited to the fields listed in Radio Configurations.

Validated November 23, 2026 on the connected TH-D74, firmware 1.10: Band A verification succeeded and one packet arrived during the eight-second receive-only observation. The independent final read matched the baseline: Band A Call at 146.520 MHz, Band B VFO at 144.390 MHz, High power on both and KISS/1200 on Band B. The run sent no packet or PTT. Mac and iOS Simulator builds, packet/control regressions, phone TLS/lifecycle tests and Receiver Desk ownership/render checks passed.

## Quick manual screen checks

1. **Save first.** Stop Kenwood sessions, open Receiver Setup → Radio Configurations, capture and name the current setup. Note both bands' frequencies, VFO/memory/Call selection and power.
2. **Preview Band A.** Open Local APRS Map → KISS TNC → Configure radio. Choose Packet data band A. Expect a Band A/144.390/1200/FM preview; the handheld stays unchanged until Apply. If A is on a different memory/Call frequency, expect an explicit Call/memory → VFO entry in Changes to apply. The radio must stay on its existing source until Apply.
3. **Apply and receive.** Apply with TX off. Expect A to switch to VFO and the previewed frequency/FM, with saved Call/memory contents intact and a recovery snapshot saved. Then Start Listening. Expect the verified Band A/frequency/speed/power/time on APRS Map, Messages and Beacon. Start sends no packet. Band B's saved settings stay unchanged. With local traffic, packet counts should increase.
4. **Inspect existing screens.** Select Kenwood in Receiver Desk and open Receiver Setup. Expect the same verified Band A context and Open APRS Map. USB audio/tuning controls remain unavailable during packet ownership. Opening these screens does not restart reception or interrupt SDRs.
5. **Change to Band B.** Stop, configure/apply Band B, then Start. Expect Band B throughout. A preview alone never moves packet reception. Repeat using Kenwood APRS output; it stays receive-only.
6. **Check iPhone.** With the matching iPhone build paired, inspect APRS and Radio. Expect the same verified context. Receive-only startup stays receive-only. If a beacon is reviewed with explicit TX enabled, stop/restart on the Mac before confirming: the old review must disappear and cannot transmit. Actual beacon transmission is a separate intentional on-air test.
7. **Restore.** Stop reception and restore the saved Radio Configuration after reviewing its changes. Reread and compare both bands, tuned frequencies, memory/Call/VFO selection and power. Stop alone leaves deliberately applied packet settings in place.

Mac/iOS builds and simulated phone lifecycle/TLS tests complement these checks. A physical iPhone and real RF transmission still require owner validation. This priority supports packet reception on either band; concurrent Band B USB audio plus Band A packets (Priority 5) is deferred by the owner. Existing packet/audio ownership is retained. Radtel support is unchanged pending firmware/protocol confirmation.

## Single-band handoff regression

Run the KenwoodControlCheck command in the main README for the simulated setup/recovery checks. It tests both A → B and B → A, Off/APRS/KISS baselines, APRS/KISS targets, single/dual display, preview-only behavior, recovery saved before BC writes, unchanged other-band settings, restoring a saved baseline, failed BC/TN/USB verification and cancellation after a Call/memory → VFO transition. The transport simulates rejecting packet mode on an inactive single band; that prerequisite has not yet been isolated on physical firmware 1.10.

At the next planned stop of Kenwood reception:

1. Save the supported settings in Radio Configurations. Keep KISS transmit and automatic ACKs off for the check. Leave RTL-SDR/SDRplay running to check their independence.
2. Start from single-band display on B. Read configuration, choose KISS on A and inspect Changes to apply. Expect **Active band: Band B → Band A (keep single-band display)**. Preview alone must leave the handheld unchanged.
3. Apply. Expect A active, single-band display retained and KISS/1200 on A. Start receive-only, then inspect the verified A context in APRS, Messages, Receiver Desk and the paired iPhone. Compare B's frequency/source/power/squelch with the saved baseline. Packet counts require local traffic; silence alone does not establish failure.
4. Stop and repeat A → B. Then repeat with dual-band display: Apply should not move the active band or change display mode. Repeat APRS output if used.
5. Stop and restore the saved baseline. Read again and compare both bands, active band, display mode and original TNC. SDR reception should continue throughout.

Do not run physical probes while the current APRS session owns the port. The single-band fix was developed without opening the connected radio; the earlier live validation above covered a dual-band baseline.
