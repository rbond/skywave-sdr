# Skywave Live · Phase 1 local test

This build shares an existing receiver from Skywave SDR to a browser on the same Mac. The owner controls sharing in **Settings → Skywave Live**. Nothing starts automatically, even with a saved publisher token.

## Try the local relay

1. In Terminal, start the publisher relay from the **skywave_live** checkout. The local setup uses the same dependencies as the simulator.

   ```sh
   cd ~/projects/skywave_live
   npm run publisher
   ```

2. At the hidden prompt, enter a new random 32-character alphanumeric value from a password manager. Use it only for this local test. Leave the terminal running. Anyone on this Mac can view shared feeds. Keep port 3001 on loopback.
3. When it is safe to pause normal use, quit the installed Skywave SDR before opening the **Phase 1 Debug build**. Both copies use the same Mac preferences, station data and devices. Running two copies can interfere with reception.
4. Choose **Settings → Skywave Live → This Mac**. Expand the token section, enter the same value and click **Save Token**. Confirm that sharing remains off.
5. Use Receiver Desk or Background Monitoring to start reception. Choose one RTL-SDR, one SDRplay or both in Skywave Live. Click **Share Spectrum** for each one. **Waiting for reception** means the app has no eligible live samples yet.
6. Select **Open Dashboard** or open [the local dashboard](http://127.0.0.1:3001/live). Check the mode, frequency, spectrum, waterfall, upload rate and connected tab count. The [simulator](http://127.0.0.1:3000/live) is a separate service.
7. To test dial audio, turn on **Share live audio** for one active receiver, then click **Listen** in its browser panel. A silent monitoring plan can share spectrum only. The publisher encodes one mono 8 kHz G.711 μ-law stream per enabled receiver. The browser ends listening on retune, pause, disconnection or loss of permission.
8. Click **Stop** for one receiver or **Stop Sharing** for both. Confirm that ordinary reception continues. Stop the relay with Ctrl-C. If you want to discard the local credential, use **Remove Token**. To revoke a credential at the relay, restart the relay with a new token.

Keep in mind that sharing follows a selected device across tuning changes, including changes requested by a paired device. Closing Settings keeps sharing active. Stopping the relay alone leaves the Mac retrying. Use **Stop Sharing** on the Mac to end the session. Sleep and quit also clear sharing.

## Hardware checks still to run

- Hold the RTL-SDR on GMRS and rotate the SDRplay through shortwave bands. Compare both dials and waterfall edges with the native displays. Check that the first feed continues during an SDRplay restart.
- With two browser tabs connected, enable and mute each dial independently. Confirm that listener volume has no effect on Mac playback, the other tab or the other receiver. Check voice quality and gaps with a real received signal.
- Try a wrong token, replace it, and confirm Keychain persists the new token across relaunch. Sharing and audio must stay off after relaunch. Check stop, sleep and wake.
- Confirm paired iPhone and Apple TV listening and tuning still work. Neither has a command to start the publisher. Confirm that replay, training previews and saved recordings never enter a shared feed.

Staging and production use separate credentials and require a provisioned WSS relay. This phase includes local testing only.

## Reproduce the automated checks

Use an Apple silicon Mac with Xcode and both sibling checkouts. From the native checkout, run these commands. The receiver checks link the Debug target with test devices, temporary storage and a memory credential. Set `SKYWAVE_RENDER_LIVE_SETTINGS=1` for an offscreen preview.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveSDR -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/skywave-live/Derived build
zsh Tests/LiveInputsCheck/run.sh
bash Tests/SkywaveLiveCheck/run.sh
cd ../skywave_live
npm test
npm run test:swift
```

The Swift sender uses a disposable token and isolated local Go relay. It checks credentials, payload fields, silent 44.1 and 48 kHz input, independent feeds, mute across repeated frames, transient audio gaps, a forced relay outage, reconnection and stop. The browser checks use synthetic signals and silent packets. The five-viewer benchmark uses the simulator.
