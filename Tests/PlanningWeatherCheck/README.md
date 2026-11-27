# Planning weather and NWS briefing checks

Run `sh Tests/PlanningWeatherCheck/run.sh`. Uses isolated temporary storage, an injected WeatherKit client and NWS response fixtures; no user library, radio, location permission or network request is used.

Checks cover absolute pass-hour selection and boundaries, missing/out-of-range hours, exact forecast expiry, clock rollback, short-lived disk-cache restore/pruning, per-coordinate isolation, concurrent request coalescing, fresh-cache reuse and offline failures. NWS checks cover independent observation/forecast/alert feeds, actual/unexpired/severity-ordered official alerts, exact agency text/instructions/source URLs, failed-check versus successful no-alert states, unit conversion and missing gusts, detected site time zones and manual overrides without changing satellite planning.

Also run `sh Tests/SatelliteWidgetCheck/run.sh` for optional weather/attribution fields, old snapshot compatibility, weather-expiry transitions and the full 200-pass map/weather file bound. For the signed iOS archive:

```sh
python3 Tests/LiveActivityCheck/verify-archive.py ARCHIVE --require-satellite-widget --require-widget-map --require-weather
```

Validate both app targets and the iOS widget. WeatherKit requires the capability in each app/extension's signed entitlements and Apple-issued profile, plus WeatherKit activation in the Developer account's App Services. Mac development profiles authorize registered test machines; Developer ID distribution uses an all-device distribution profile. `Tools/sign_macos.py` embeds a matching unexpired local Developer ID WeatherKit profile and preserves the application/team identifiers; verification rejects missing or development-only profiles.

Live and device acceptance remains distinct from fixture checks:

1. Fetch Apple forecasts from a correctly signed app at two saved locations; verify site/time-zone selection, forecast at pass start or the current hour of an ongoing pass, local units and the official Apple mark/source link.
2. Turn off networking, expire the short cache and reopen a downloaded pass: weather must become unavailable while map, prediction, Doppler, reminders and Work This Pass continue offline.
3. Test the large Home Screen widget with the app closed, expiry, different saved sites, next-pass changes and tapping both the pass and Apple attribution link. Small/medium keep their existing layouts. Actual refresh timing belongs to iOS.
4. Open Mac Emcom → NWS Location Weather. Select a saved site without changing the planning site; check observation age, hourly forecast, official alerts and source/radar links. Check outside-U.S. and offline failures, refresh failures with an older retained briefing, manual time-zone overrides and location changes during loading.
5. Confirm neither feature tunes radios, enables weather notifications or starts an alert monitor. NWS is Mac-only in this stage; the iPhone uses WeatherKit for pass planning.

November 27 development validation: fixture/widget checks, live NWS responses, Mac signed build, signed iOS archive/provisioning and headless production-view renders passed. After the owner authorized enabling WeatherKit App Services for the Mac, iPhone and widget App IDs, the signed Mac probe returned 235 live hourly forecasts and official attribution. The capability alone did not activate the service: both Capabilities and App Services must be enabled. Development and Developer ID signing/provisioning were refreshed after activation. Uploaded as TestFlight Internal Testing build 0.1.0 (22) on November 27, with Xcode confirming upload success and Apple processing. Physical iPhone/widget behavior remains untested. No iOS simulator runtime was installed.
