# Independent iPhone receivers

Skywave Remote build 6 adds receiver selection in **Radio** and a named-phone status in the Mac’s Receiver Desk. Install the matching Mac build and keep Skywave running with iPhone Remote enabled.

Released November 22, 2026 as **0.1.0 (6)**. App Store Connect confirms **Testing** in the **Personal Testing** internal group. The matching Mac build was launched through Xcode and iPhone Remote re-enabled.

## Pick a receiver on iPhone

1. Open **Radio → Receiver**.
2. Choose an available RTL-SDR, SDRplay or Kenwood TH-D74 USB receiver.
3. Set frequency/mode, tap **Start Receiver**, then enable **Live Audio**.
4. Use **Stop Selected Receiver** to stop that physical receiver. Turning off Live Audio only silences the phone.

The picker includes busy receivers with a reason. A decoder or scan keeps its receiver allocation. Kenwood APRS/KISS, GPS, setup or another Kenwood feature blocks phone voice reception on that same USB port. Stop the owner explicitly before using the radio for voice. Kenwood voice defaults to Band B and uses the native 48 kHz USB AF audio adapter, requires the correct Kenwood USB audio input (configure it in Mac Receiver Desk if needed), and restores temporary settings on Stop/disconnect. Initial Mac microphone permission may be required. No PTT or voice transmission is added.

## Kenwood listening bands — build 0.1.0 (12)

Matching Mac/iPhone builds add **Listening band A / B** in Radio while the Kenwood is stopped. Selecting a band sends no radio configuration or tuning command. **Start Current Tuning** reads that band's current frequency and listens in its existing VFO/memory/Call source. **Start & Tune** explicitly applies the entered frequency/mode and selects VFO without programming saved channels. During reception the band is fixed; Stop waits for restoration before another band can start. Stop/disconnect restores affected settings and source selection.

Band A offers FM/NFM within its supported VHF/UHF ranges; Band B retains wider coverage and modes. Status, mode choices and compatible pins follow the actual listening band. Incompatible frequencies/modes are rejected rather than silently moving reception. Mac Receiver Desk/Setup identify the band owned by iPhone audio. Packet-band status stays separate, and simultaneous A/B packet/audio (Priority 5) is deferred; existing session ownership is retained.

The new commands are sent only when the Mac advertises `kenwood-listening-band-v1`; the optional `listeningBand` status field is bounded to A/B. Older app pairs retain Band B behavior. Default/legacy Band B tune requests cannot move an active Band A session. No new third-party runtime is added.

Mac and iOS Simulator builds and native client TLS/lifecycle tests pass. Router tests cover Band A NFM tuning, untuned Call reception, other-band isolation and full restoration. The connected TH-D74 firmware 1.10 passed Band A USB AF sample flow with independently verified restoration. Physical iPhone UI/audio and actual voice listening remain owner checks; see [manual tests](Tests/KenwoodDeskCheck/README.md). Build **0.1.0 (12)** is available in the **Personal Testing** TestFlight group, with **Testing** confirmed in App Store Connect on November 23, 2026. Use the matching current Mac app.

## iPhone-owned Kenwood activity and compatible pins

Build **0.1.0 (13)** is available in **Personal Testing**, with Complete/Testing confirmed on November 23, 2026. Rebuild/relaunch the matching Mac app before retesting.

The matching Mac update publishes iPhone-owned Kenwood audio in Receiver Desk’s top activity pane even while RTL-SDR or SDRplay is selected. The row shows the verified listening band, frequency/mode, connected/receiving/restoring state and phone audience, with Stop Kenwood routed to the existing owner. It remains visible with Live Audio off while the phone still owns radio reception, and disappears after restoration. Viewing the row opens no extra serial connection.

The phone keeps only compatible pins for the selected receiver/band. Build 13 adds a count such as **Compatible pins: 1 of 4. 3 hidden for Kenwood Band A (frequency and mode).** An empty compatible list distinguishes hidden pins from an empty profile. Band B/SDR selection recomputes the list; pins remain saved on the Mac. Optional filter metadata preserves older app compatibility. Both updates require the matching Mac build; physical phone verification remains an owner check.

Quick retest: stop Local APRS, choose Kenwood Band A in iPhone Radio, tune 145.520 MHz, then inspect the Mac activity pane while RTL-SDR and SDRplay are selected. Check the band/frequency, retune, and Stop; the row should show restoration then disappear without stopping either SDR. On the phone compare compatible/hidden pin counts for A, B and RTL-SDR.

## RTL-SDR on phone, SDRplay on Mac

1. Select RTL-SDR in the phone’s Radio tab and start reception/audio.
2. In Mac Receiver Desk, choose SDRplay/RSP2pro and tune/start it.
3. Each receiver now keeps its own frequency, mode, audio relay and RF spectrum. Kenwood APRS can continue on its independent USB connection.

Either receiver can be started first. If the phone is sharing the desk’s active engine, switching the Mac to another SDR transfers that existing stream to phone ownership; USB acquisition is not stopped and reopened. The desk receives a separate engine. Selecting a phone’s receiver back into an idle/phone-shared desk adopts the same stream instead of opening the same device twice.

Phones choosing the same physical SDR share its tuning and Stop action. They cannot tune one physical tuner to different frequencies. Switching the phone’s receiver turns off its Live Audio and clears old audio/spectrum/waterfall data; start/enable audio on the new choice. Disconnecting releases a phone-only stream after its last phone leaves. A stream shared with an open SDR desk remains available to the desk. Closing the desk while a phone is attached keeps reception until the last phone disconnects.

SDR spectrum/waterfall data follows the phone’s selected SDR. Kenwood USB supplies demodulated AF audio rather than an RF spectrum; the Spectrum tab explains this rather than showing audio bins as RF.

## Identify the phone in Receiver Desk

Every actively streaming SDR also has a persistent **iPhone Remote · [receiver name]** activity row alongside APRS and decoder rows, showing the iPhone name, frequency, mode and receiving state. It stays visible when Receiver Desk is showing another receiver—for example, Blog V4 on the iPhone while SDRplay is selected on the Mac. It disappears when streaming stops or the phone disconnects.

Ordinary Mac playback has independent **Mac Audio · [receiver name]** rows for RTL-SDR, SDRplay and Kenwood. The **Receiver activity** pane above the tuning controls uses a compact idle message, grows with active sessions up to three visible rows, and scrolls for additional activity. The receiver selector header stays fixed in height. Each SDR row shows its own frequency, mode, receiving/error state, mute and Stop action. Selecting another Desk receiver preserves each stream and restores its independent controls when selected again. For example, SDRplay playing on the Mac stays listed alongside the phone's RTL-SDR stream and Kenwood APRS when you view RTL-SDR. It reports local mute/zero volume and disappears when Mac playback stops; scans and external decoders retain their existing owner-specific rows. This is a Mac-only status display change compatible with the current iPhone app.

The Mac’s top bar for the viewed receiver shows **Streaming to Bob’s iPhone** when that phone receives live audio or RF spectrum. With multiple streaming phones, it lists their names. **Selected on …** identifies a connected phone that has chosen the receiver without active streaming. Selecting a different receiver or disconnecting updates the label; remote access off clears it.

On iPhone build 7, the **top-right connection button → This iPhone → Name shown on Mac** lets you choose a recognizable name (build 6 uses the Connect tab). Reconnect once after editing it. This avoids ambiguity when iOS reports the generic name “iPhone.” Pairing keys remain in Keychain; names do not grant access.

## Implementation and checks

The Mac owns physical receiver routing. Phones reuse retained Desk SDR engines instead of opening duplicate USB streams. Disconnecting the last phone preserves requested Mac playback; closing the Desk preserves phone reception. The existing decoder/scan allocation remains protected. Phone session references and per-receiver bounded audio relays let the desk change its listening engine without moving or restarting a phone’s stream. Receiver selection is capability-negotiated; older apps retain their existing controls without receiving unknown command cases.

Local checks cover both phone/Mac start orders, shared-stream handoff/adoption, independent tuning, two phones sharing one SDR, desk close/disconnect behavior, decoder rejection, all three receiver types, APRS-busy Kenwood rejection, fake Kenwood USB audio/control/restoration, and phone-name formatting. The existing 728 independent receiver combinations, external-decoder isolation, native audio tap/mute/scan checks, encrypted loopback transport and jitter checks also pass. These tests use simulated hardware and do not open the owner’s physical receivers.

The persistent stream activity rows are a Mac-only display correction compatible with iPhone build 6. No remote protocol change or new TestFlight installation is required. The exact SDRplay + RTL-to-iPhone + Kenwood APRS combination is covered by a focused regression and an offscreen rendering of the production Receiver Desk view.

## Live throughput and tuning readout

The iPhone receiver activity row shows an upward-arrow rate in decimal kb/s or Mb/s, refreshed with the existing status updates and averaged over about two seconds. It counts successfully processed, framed Skywave application data sent to that phone, including audio, spectrum and control/APRS on the same connection. It excludes TLS, TCP/IP, Wi-Fi overhead and retransmissions; it is not the Wi-Fi link speed or a delivery acknowledgement. With multiple phones, the row sums their rates and its hover text lists each phone separately. Measurement adds no network messages or timers.

The viewed receiver's top bar shows its actual tuned frequency. When the desk adopts an iPhone stream, its editable frequency, mode and HD program follow that engine's current settings. A frequency being typed is preserved while editing; external changes appear when editing ends. Viewing a different receiver reads its own snapshot without retuning either radio.

New independent receiver engines inherit the known USB inventory before asynchronous refresh. Adopting a phone engine also refreshes discovery, so switching streams does not replace the Mac/iPhone receiver choices with an empty engine-local list. Explicit refresh still reflects genuine device removal. A production-engine regression covers the list handoff, rather than relying only on fake engines preloaded with devices.

These changes remain compatible with internal TestFlight build 6; the iPhone needs no new installation.

## Locked iPhone and background listening

Build **0.1.0 (8)** enables iOS background audio. Start a receiver and enable **Live Audio** before locking the phone or switching apps. Playback keeps the same encrypted connection, receiver and frequency. Bonjour discovery and hidden spectrum/waterfall/APRS subscriptions pause; foreground return restores the subscriptions without reconnecting or restarting Radio. The Mac must stay awake and the phone must retain network access.

With Live Audio off, entering the background disconnects and releases phone-owned receivers, as before. On return, the phone reconnects using its saved pairing key; Live Audio stays off. APRS is a separate Mac service: it continues receiving while the phone is asleep and refreshes its snapshot when you reopen APRS. This does not restart the Kenwood service or send a beacon. Phone calls, disconnected headphones, network loss, Mac sleep, or force-quitting can stop audio; start Live Audio again after resolving the interruption.

This is an iPhone-only change, compatible with both Mac **0.6.0 (53)** installers. No shared protocol, Mac receiver routing, third-party software, or APRS transmission behavior changes. `Tests/RemoteLifecycleCheck/run.sh` exercises the production client and encrypted transport on macOS, substituting iOS audio-session/device APIs and the audio output sink. It checks background playback beyond the heartbeat timeout, unchanged connection/tuning, hidden subscriptions, silent background release, saved-key reconnection and explicit Disconnect. Actual iOS screen-lock playback and audio routing require a physical-iPhone TestFlight check; the host test cannot establish iOS background scheduling.

Build **0.1.0 (10)** adds a custom Radio Live Activity with frequency, mode, receiver, Mac name and phone-audio Pause. See [IPHONE_LIVE_ACTIVITY.md](IPHONE_LIVE_ACTIVITY.md). The owner confirmed build 8 background audio works on a physical iPhone.
