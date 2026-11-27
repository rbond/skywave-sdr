# Satellite planner checks

Grid-square checks cover Marietta (EM73), London (IO91), cell boundaries, global coordinate endpoints, invalid coordinates and locator round trips. Both apps derive the display from the pass observer without changing saved data or remote frames.

Run from the repository root:

```sh
sh Tests/SatellitePlannerCheck/run.sh
zsh Tests/RemoteLifecycleCheck/run.sh
```

The numerical suite uses Vallado satellite 00005 reference position/velocity vectors at epoch and +360 minutes. It checks checksummed/Alpha-5 orbital input, observer geometry, range-rate finite differences including Earth's rotation, Doppler sign/scaling, refined elevation crossings, ongoing-pass clipping, observer relocation, stale-element rejection, Maidenhead locators, configurable tuning grids/modes/memory limits, and UTC CSV worksheets.

Solar geometry checks cover day-side sunlight, anti-solar umbra, finite-Sun penumbra at Earth's limb, geosynchronous eclipses, invalid vectors, equinox/solstice solar direction, subsolar/anti-solar observer elevation, and the distinction between daylight, below-horizon, eclipsed and potential optical viewing. Existing offline pass files reproduce the same visibility without a schema migration. These are geometric model checks, not validation against measured eclipse transitions or apparent satellite brightness.

Temporary libraries verify atomic persistence, cold reopen, empty-catalog rejection, interrupted/out-of-order downloads, frame bounds and reconstruction of identical Mac/iPhone tracks. Optional downloaded feeds in `.build/satellite-planner` additionally verify actual SatNOGS schemas; tests do not download data themselves.

The lifecycle suite uses the production iPhone client and TLS transport against an isolated local test server, with platform/audio stubs. It checks offline startup without discovery, older-Mac capability compatibility, a 201-satellite chunked download, receiver independence, cold reopen and preservation of saved data after disconnection. Existing audio, receiver-selection and background/reconnection regressions run too. It uses a temporary satellite library and does not modify the user's saved passes or radios.

Both app targets build using the shared source. The simulator target was built for arm64 and x86_64. This machine had no installed iOS simulator runtime during initial validation (November 25, 2026), so interactive iPhone and physical field checks remain necessary.

Manual checks:

1. On the Mac, open Positioning → Satellite Pass Planner, refresh, choose a location and favorite a satellite. Calculate a pass and inspect its track, sky plot, tuning table and CSV.
2. Connect the iPhone, download from Mac and save selected passes. Confirm a completed download before disconnecting.
3. Force-close the phone app, switch to airplane mode, reopen it, and browse Saved Passes. Check that the outline map, sky plot and radio worksheets load without a connection sheet.
4. Select a different observing location and recalculate the satellite's passes; verify saved original passes retain their original location.
5. During an actual pass, enable Follow time and compare antenna direction, downlink Doppler sign and rounded radio settings against reception. The dot is an orbital prediction, not measured satellite telemetry.
6. Edit/duplicate/import/export a radio profile. Confirm changing tuning step, grid origin or memory capacity changes the worksheet without another download.
7. Drop the Mac connection during a download and verify previously saved passes still open.

Time-zone checks cover Louisiana winter/summer offsets, site-local date rollover, explicit UTC for unresolved legacy observers, invalid identifiers, persisted current/saved site zones, late-lookup protection for manual overrides, and unchanged orbital/Doppler values when only the display time zone changes. Live Apple reverse geocoding and interactive iPhone timezone-picker behavior still require on-device checks.

Named-location checks cover CRUD, future-site independence, selected-site invariants, deleting without altering saved passes, cold reopen with altitude/time zone, older-library decoding, automatic zone enrichment of inactive sites, protection of manual zones, capability-gated location frames, duplicate-frame rejection, and timestamp-based merge conflicts without silently relocating the active plan. The TLS lifecycle test downloads passes from an older satellite-capable Mac, then downloads named locations from a new Mac and verifies interruption safety. Live GPS acquisition and Apple time-zone lookup still require on-device validation.

Downlink-limit regression checks include 40 engineering entries followed by an amateur voice repeater, independent feed ordering, validation before truncation, and the cached real ISS 437.800 MHz FM voice-repeater record. Classified amateur services take priority within the existing 24-downlink protocol bound, so existing iPhone builds can receive the corrected catalog without an update.
