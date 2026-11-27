# Saved satellite pass widget checks

Run `sh Tests/SatelliteWidgetCheck/run.sh` from the repository root. All storage is temporary; WidgetCenter reloads are injected, and no native widget container, user library, notification permission or radio is accessed.

Checks exercise current-time filtering, ongoing/future ordering across observing zones, exact end removal, all future start/end timeline dates, last-pass empty state, DST/site-local timestamps and explicit UTC fallback. They cover stable UUID deep links, malformed URLs, bounded snapshot schema, cold reads, missing/corrupt/oversized data, atomic invalid-write preservation, previously saved library publication, unchanged-library reload suppression, committed edits/deletion, foreground repair and shared-container failure recovery. The maximum 200 saved passes have at most 401 start/end timeline entries, plus up to 200 distinct forecast-expiry entries when weather is present. Small/large retain one pass per entry; medium retains two, with map geometry omitted from small/medium timelines.

Large-widget map checks cover endpoint-preserving sampling to at most 64 coordinates per pass, optional-field compatibility with build-20 snapshots, invalid/out-of-budget map rejection, date-line continuity versus map-seam splitting, finite polar projection, fitting the saved observer and complete sampled track, and a full 200-pass map snapshot within the 2 MB file bound. The shared snapshot now includes the saved site's latitude/longitude and sampled ground track for the requested map. Full orbital tracks/elements, radio profiles, pairing secrets and remote commands remain outside it.

Also run `sh Tests/SatellitePassAlertsCheck/run.sh` for saved-pass routing, including repeated and deleted widget links, and `zsh Tests/LiveActivityCheck/run.sh` for the existing radio card. Build `SkywaveRemote` for iOS Simulator and `SkywaveSDR` for macOS. For a signed device archive, run:

```sh
python3 Tests/LiveActivityCheck/verify-archive.py ARCHIVE --require-satellite-widget --require-widget-map
codesign --verify --deep --strict ARCHIVE/Products/Applications/SkywaveRemote.app
```

For weather-enabled builds also pass `--require-weather` to verify signed/provisioned WeatherKit in both targets. The optional archive flags verify both signed entitlements and embedded provisioning profiles authorize exactly `group.com.skywave.sdr.remote`, plus matching bundled offline land outlines in app and widget, in addition to existing host/widget versions, background audio and Siri metadata checks. They are optional so historical archives can still be checked for their original metadata.

Manual iPhone acceptance after installing the next build:

1. Open the app once with existing saved passes; no Mac connection is needed. Add **Skywave Remote → Saved Satellite Passes** from the Home Screen widget gallery. Check all three sizes, light/dark/tinted appearances and larger text. Large should feature the next pass with its offline ground track, saved site and start/end markers; small/medium retain their existing one/two-pass layouts.
2. Confirm an ongoing pass appears first, followed by future saved passes; past passes are omitted. Verify midnight/DST and a saved site whose time zone differs from the phone. Unresolved zones must explicitly say UTC.
3. Save, edit/download or delete a pass and confirm the widget updates when iOS reloads it. Delete the last pass and check the empty state. Force-close the app, leave the phone offline and let several scheduled start/end boundaries pass; check that the list advances without launching the app.
4. Tap different rows on medium/large and the small widget's single destination. Verify each opens the matching offline pass, including from a cold launch and while another tab/sheet is open. Repeat a tap after navigating elsewhere. Work This Pass must remain accessible without Mac discovery.
5. Delete a pass while an older widget render is visible, then tap that stale link. Confirm Saved Passes and an honest message, never another satellite's pass. Widget background/empty taps should open Saved Passes.
6. Check the existing radio Live Activity, its Pause action and saved-pass notification taps still work. Neither adding the widget nor tapping it should authorize notifications, tune radios or start audio.
7. With an existing build-20 widget, update and open Skywave once to export map geometry. Check the large map offline, tap anywhere to open the featured pass, and let it advance to the next saved pass. Verify map start/end against the app's selected pass, including a date-line or polar example. The map is a static full-pass overview, not a continuously moving satellite dot.

WidgetKit decides actual presentation/reload times; timeline scheduling is not a punctual alarm. Existing one-hour native reminders remain separate. Data protection permits shared snapshot reads after first device unlock; pre-unlock/unavailable reads show a refresh message. Native signed provisioning and headless content renders were validated, but no installed iOS simulator runtime was available; actual Home Screen behavior and refresh timing remain owner checks. The widget is iPhone/iPad-only; there is no new Mac widget or transfer protocol.

Weather checks also cover optional forecast/official-attribution round trips, old snapshots with no weather, exact expiry and a maximum 200-pass map/weather snapshot within 2 MB. Weather needs a live WeatherKit-enabled account and internet; it can expire while the offline map/pass timeline keeps working. Device acceptance should include the Apple attribution link, forecast disappearance at expiry and iOS-controlled weather refresh with the app closed.
