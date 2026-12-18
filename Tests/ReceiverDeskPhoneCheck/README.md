# Receiver Desk phone display check

Runs the production SwiftUI Receiver Desk in an offscreen window with simulated receivers. It checks simultaneous Mac SDRplay, phone RTL-SDR and Kenwood APRS status, including all three activity rows while viewing RTL-SDR; renders the throughput column; verifies Mac mute and stopped-playback status; and asserts that adopting the phone engine changes the editable frequency from 146.520 to 101.100 MHz and that a later shared retune updates it to 99.500 MHz. It does not open physical radios or create a visible preview window.

After building the arm64 Debug Mac app in `.build/Studio/derived`, run both checks from the project root.

```sh
zsh Tests/ReceiverDeskPhoneCheck/run.sh
zsh Tests/ReceiverDeskPhoneCheck/run.sh --aircraft-desk
```

The runner links the app’s object files and uses an isolated home and preferences. Set `SKYWAVE_DERIVED_DATA` to test a different Debug build and `SKYWAVE_DESK_PHONE_OUTPUT` to change the output directory. Phone captures appear in `.build/phone-banner-layout` inside that output directory. Native controls can draw incompletely offscreen. The assertions inspect the actual editable AppKit fields.

## Live Aircraft Map and the Receiver Desk

The aircraft test uses Vision to find the rendered **Automatic IF gain** checkbox and **IF gain reduction** slider, then sends mouse events only to its own invisible window. Run it from a Mac login session where Vision can use its local caches. The runner saves `aircraft-gain-studio.png` in the output directory.

The aircraft check starts 1090 MHz ADS-B on the selected SDRplay before choosing the RTL-SDR. It verifies that Studio and Classic enable the RTL-SDR frequency field and allow gain changes on the SDRplay while its dial stays locked. It checks separate aircraft and listening presets, a spare tuner, invalid settings and cleanup. Aircraft frequency, ownership, tune epoch and start/stop counts must remain stable. Cases cover an initially idle SDRplay, resuming prior playback, closing the Desk with the map still active, switching before the first ADS-B sample, and sharing the RTL-SDR with an iPhone through disconnect.

For a physical check, start Live Aircraft Map on SDRplay, select the RTL-SDR in Receiver Desk, start a local FM station, then change frequency. Open **Signal Controls** next to **Fit Aircraft**, change LNA and switch to manual IF gain. Check that the map still receives aircraft and that returning to SDRplay shows the same gain. Adjust IF reduction in the Desk and confirm the map reflects the new value. Reset gain, stop tracking and confirm the RTL-SDR station stays on. Repeat with the layouts reversed.

The picker regression simulates USB discovery omitting a busy SDRplay. The test delays the fresh inventory after **Stop Tracking**, verifies the SDRplay remains selectable and tunes it while RTL-SDR playback continues. A separate case confirms the picker drops a physically disconnected receiver after discovery completes.

Receiver inventory preservation and independent per-receiver snapshots are separately exercised by `Tests/ScanCheck/main.swift` with `--iphone-receivers`. Throughput smoothing and exact byte totals over authenticated TLS are checked by `Tests/RemoteCheck/main.swift`.
