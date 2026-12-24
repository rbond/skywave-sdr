# Skywave Live station sharing

Skywave SDR owns the radios and decoders. Only the Mac can approve a station source or recording. The paired iPhone and Apple TV apps continue using the same Remote protocol.

## Try the publisher on this Mac

1. Start the local accounts relay from the private Skywave Live checkout with `source deployment/env.sh` and `npm run accounts -- --publisher`. Use temporary account credentials and a separate local publisher token. The original `npm run publisher` command only serves spectrum and live dial audio.
2. Quit any other copy of Skywave SDR before opening this build. Choose **Settings → Skywave Live → This Mac** and save the local publisher token. Open [the dashboard](http://127.0.0.1:3001/live) and sign in.
3. Select the receiver in Settings and open **Station sharing → Manage**. Confirm the receiver listed under **Publish as**. Everything starts off. Spectrum sharing is independent of station sharing.
4. Grant the second viewer access to the matching receiver and only the modules you intend to show. Compare the operator and viewer in different browser profiles. Revoke the grants while the viewer is connected.

## What to check

- **Decoders**. Start Live Aircraft Map, Local APRS Map with an SDR input, or FT8, FT4 or WSPR reception on the selected SDR. Enable one source. Switch the Mac tool off and confirm its website view clears. APRS-IS, messages, raw packets and station comments must stay private. The optional digital home grid is blank by default.
- **Calendar**. Select up to six channels and enter a public profile label. Compare the last 72 hours with Activity Calendar. The web view receives seconds for measured coverage or checks for band discovery. No monitoring yields no coverage.
- **Recordings**. Choose a test WAV or short raw I/Q file, up to 32 MiB. Confirm the original date, frequency and sample rate, review the full I/Q span and approve the upload. Check permissions for clips and I/Q separately. Uploaded files expire after the selected period or can be deleted in Recordings. Existing downloads cannot be recalled.
- **Discoveries**. Select saved RF waterfalls and confirm the public classification. When a measured peak differs from the monitored channel, the preview identifies the channel used to link the calendar hour. Optionally link files uploaded to the same receiver in this session. A viewer with no recording grants should still be able to inspect an authorized waterfall. Private notes, training data, receiver IDs and profile names stay on this Mac.
- **Stop Sharing**. Confirm station and spectrum updates stop. A disconnected relay expires stale decoder snapshots within 15 seconds and stale archive snapshots within two minutes. Uploaded files retain their own expiration. The local preview uses disposable storage.

## Synthetic check

Build the Debug Mac app with the [publisher checklist](../SkywaveLiveCheck/README.md), then run `zsh Tests/LiveModulesCheck/run.sh` from the Mac checkout. The script links the built Swift objects, opens an isolated account relay on a random loopback port and tests the sanitized payloads and authenticated readback. It does not contact a staging service or use the operator’s recordings.
