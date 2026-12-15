# Mac Bluetooth reader checks

Run these from the project root.

- `zsh Tests/BluetoothValueDecoderCheck/run.sh` checks Bluetooth SIG characteristic decoding, optional fields, malformed data and the raw hex fallback.
- `zsh Tests/BluetoothReaderCheck/run.sh` checks merged advertisement fields and the production reader using an isolated radio registry and simulated Bluetooth links. It covers subscription confirmation, new and stale measurements, failed reads, invalid payloads, duplicate service instances, timeouts, old callbacks and radio session conflicts.
- After building the Mac Debug target, run `SKYWAVE_DERIVED_DATA=.build/SignalID-Mac zsh Tests/BluetoothReaderCheck/ui.sh` with the matching DerivedData folder. The native render check uses simulated values and writes PNGs to `.build/BluetoothReaderCheck`.

None of the checks start a Bluetooth scan or connect to a peripheral. For protocol details see the [Bluetooth SIG Heart Rate Service](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/HRS_v1.0/out/en/index-en.html) and [GATT Specification Supplement](https://www.bluetooth.com/specifications/gss/).

## Physical device check

1. Start broadcasting heart rate on the watch. On Mac, open **Bluetooth → Scan Nearby**, filter by `180D` and select the watch. Selection alone should show the advertisement without connecting.
2. Choose **Connect & Read Heart Rate**. Compare the displayed BPM and trend against the watch. Check that stopping the scan or letting it expire does not stop the stream.
3. Unsubscribe and subscribe again. The live number should require a new sample. Stop broadcasting on the watch. Expect a disconnect or a cleared live number after ten seconds without updates.
4. On a second device you own, inspect available advertisement bytes. If the device allows connections, expand a service and exercise **Read** and **Subscribe** where available. Confirm the raw value, timestamp and received count change as expected.
5. Close the Bluetooth window, then reopen it. There should be no retained readings or automatic reconnection. Existing radio sessions should remain unchanged.
