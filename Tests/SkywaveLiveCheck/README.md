# Skywave Live · Mac publisher checks

This build shares an existing receiver from Skywave SDR to a browser on the same Mac. The owner controls sharing in **Settings → Skywave Live**. Nothing starts automatically, even with a saved publisher token.

For recordings, calendar, discoveries and decoder sharing, follow the [station sharing checklist](../LiveModulesCheck/README.md).

## Try the local spectrum relay

1. In Terminal, start the publisher relay from the **skywave_live** checkout. The local setup uses the same dependencies as the simulator.

   ```sh
   cd ~/projects/skywave_live
   npm run publisher
   ```

2. At the hidden prompt, enter a new random 32-character alphanumeric value from a password manager. Use it only for this local test. Leave the terminal running. Anyone on this Mac can view shared feeds. Keep port 3001 on loopback.
3. When it is safe to pause normal use, quit the installed Skywave SDR before opening the **Skywave Live Debug build**. Both copies use the same Mac preferences, station data and devices. Running two copies can interfere with reception.
4. Choose **Settings → Skywave Live → This Mac**. Expand the token section, enter the same value and click **Save Token**. Confirm that sharing remains off.
5. Use Receiver Desk or Background Monitoring to start reception. Choose one RTL-SDR, one SDRplay or both in Skywave Live. Click **Share Spectrum** for each one. **Waiting for reception** means the app has no eligible live samples yet.
6. Select **Open Dashboard** or open [the local dashboard](http://127.0.0.1:3001/live). Check the mode, frequency, spectrum, waterfall, upload rate and connected tab count. The [simulator](http://127.0.0.1:3000/live) is a separate service.
7. Turn on **Share live audio** for one active receiver, then click **Listen** in its browser panel. A silent monitoring plan can share spectrum only. The browser ends listening on retune, HD program change, pause, disconnection or loss of permission.
8. Click **Stop** for one receiver or **Stop Sharing** for both. Confirm that ordinary reception continues. Stop the relay with Ctrl-C. If you want to discard the local credential, use **Remove Token**. To revoke a credential at the relay, restart the relay with a new token.

Keep in mind that sharing follows a selected device across tuning changes, including changes requested by a paired device. Closing Settings keeps sharing active. Stopping the relay alone leaves the Mac retrying. Use **Stop Sharing** on the Mac to end the session. Sleep and quit also clear sharing.

## Audio diagnostics

Check the format beside **Share live audio**. On a compatible relay, **Broadcast FM** and **HD Radio / IBOC** use **Opus · 48 kHz stereo** at 96 kbps. HD audio is resampled from 44.1 kHz. The transport preserves the receiver's two channels, including when a weak FM pilot, Force Mono or a mono program makes them identical. Voice, shortwave and other modes use **μ-law · 8 kHz mono**. The publisher also uses mono when a relay lacks Opus support or the Mac cannot initialize the system encoder.

### Publisher Audio Gain

Choose a receiver to set its gain before sharing or adjust it during a broadcast. The slider runs from −24 to 0 dB in 1 dB steps. Start at **−6 dB** for roughly half the sample amplitude. At **0 dB** the publisher leaves the level unchanged. Both stereo channels use the same gain. Mono uses it on the combined signal. The Mac remembers the setting for each identifiable receiver. Receivers with temporary identities keep their setting for this session only. Sharing and audio still require explicit opt-in.

The bars show the sample peaks for each publisher update, normally about five times per second. They span −60 to 0 dBFS. The numbers show the current peak and a two-second hold, including positive peaks above the top of the bar. **Full scale** means a sample reached 0 dBFS and may already be clipped. **Clipped** means the Mac had to clamp a sample beyond full scale. Each channel keeps its warning for three seconds. Silence reads −∞. Stopping, changing sources or losing audio clears the meters.

The Mac measures after gain and before clamping, resampling and encoding. The browser measures decoded audio before listener EQ and volume, so the readings can differ. If you see frequent warnings, lower the gain and compare both displays on the same steady signal. Attenuation cannot repair distortion already present at the receiver. Check that moving the slider leaves the other receiver, Mac playback, recordings and native iPhone and Apple TV listening unchanged.

Under each sharing receiver, the Mac reports audio packets sent, discarded audio duration and busy writes for the current connection. Hover over the totals for collected, encoded and transmitted durations. Busy writes can recover on the next tick. A rising discard count indicates expired or excess audio at the publisher. Compare these counters with the relay and browser when a gap occurs. The diagnostics contain counts and durations only.

## Hardware checks still to run

- Use headphones with a strong FM stereo signal. Check that the stereo image follows native playback, then try Force Mono. Switch from HD1 to HD2 and confirm the browser requires **Listen** again. Retune to shortwave and check that the Mac reports mono. Test with a relay and browser build that both support stereo.
- Hold the RTL-SDR on GMRS and rotate the SDRplay through shortwave bands. Compare both dials and waterfall edges with the native displays. Check that the first feed continues during an SDRplay restart.
- Compare one steady signal with local playback in two 15-minute trials on staging. Leave Mac Safari connected throughout. Use iPhone Safari on Wi-Fi for the first trial and cellular for the second. Record unexpected gap counts and durations, affected devices and playback delay. Keep retunes, mutes and quiet source audio separate.
- Check the five bars next to Peak dBFS and verify stale, stopped and retuned feeds clear old readings. Each display measures its full span. A strong neighboring station may dominate the peak, and the website may cover a different span.
- With a compatible relay, check hold or rotation, range, detections and DC handling against a complete monitoring patrol. Check that a change of bounds clears the waterfall. Older relays continue to receive the original spectrum and audio fields.
- With two browser tabs connected, enable and mute each dial independently. Confirm that listener volume has no effect on Mac playback, the other tab or the other receiver. Check voice quality and gaps with a real received signal.
- Try a wrong token, replace it, and confirm Keychain persists the new token across relaunch. Sharing and audio must stay off after relaunch. Check stop, sleep and wake.
- Confirm paired iPhone and Apple TV listening and tuning still work. Neither has a command to start the publisher. Confirm that replay, training previews and saved recordings never enter a shared feed.

Staging and production use separate credentials and require a provisioned WSS relay. For a local repeat, compare Mac playback with Safari on the same Mac and keep the local relay on loopback.

## Reproduce the automated checks

On a Mac with Xcode, run `bash Tests/SkywaveLiveCheck/run.sh --audio` for an offline check using only this checkout. It compares synthetic stereo and mono output with independently scaled input, tests gain changes and overloads, checks meter timing and verifies the original PCM stays unchanged. It exits before the relay step.

Use an Apple silicon Mac with Xcode and both sibling checkouts. From the native checkout, run these commands. The receiver checks link the Debug target with test devices, temporary storage and a memory credential. Set `SKYWAVE_RENDER_LIVE_SETTINGS=1` for an offscreen preview.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveSDR -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/skywave-live/Derived build
zsh Tests/LiveInputsCheck/run.sh
SKYWAVE_DERIVED_DATA=.build/skywave-live/Derived zsh Tests/ReceiverDeskLayoutCheck/run.sh
bash Tests/SkywaveLiveCheck/run.sh
bash Tests/SkywaveLiveCheck/run.sh --impulses
cd ../skywave_live
npm test
npm run test:swift
```

The Swift sender uses a disposable token and an isolated local Go relay. It checks credentials, payload fields, silent mono audio, independent feeds, delayed writes, repeated spectra with fresh audio, mute, relay outage, reconnection, FM and HD stereo, HD program switching, shortwave mono and stop. To exercise mono fallback, set `SKYWAVE_TEST_LEGACY_RELAY` to the path of a Phase 2 relay binary before running the publisher check.

The optional `--impulses` check writes `.build/skywave-live/stereo/impulses.json` for cross-decoder tests. It uses synthetic PCM only. Each input rate produces a pair of 200 ms v1 messages, first with left-channel impulses and then with right-channel impulses. Run on a Mac with access to the system Opus encoder.
