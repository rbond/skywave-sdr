# Ranked passes and field tracking checks

Run `sh Tests/SatelliteOperatingCheck/run.sh` from the repository root. It uses Vallado's verification orbit and isolated in-memory fixtures, without network access, user-library changes, notifications or radios.

Checks cover Louisiana/site-versus-device evening boundaries, after-midnight behavior, both DST changes, exact clipped planning windows, ranking order and freshness penalty, generic receive profiles, whole-pass Doppler band coverage, interior passband overlap, mode filters, missing radios, tracking-only results, isolated orbit failures, expired elements and task cancellation. Live snapshots are checked at acquisition, peak, loss and outside the selected pass, including exact/rounded downlink frequencies and the first later sampled change from the actual current setting.

Also run the existing satellite planner and pass-alert suites. Build both `SkywaveSDR` for macOS and `SkywaveRemote` for iOS Simulator. Build-only validation cannot verify speech, haptics, screen wake behavior or iPhone navigation with touch.

After building the macOS Debug target into `.build/Xcode`, run `sh Tests/SatelliteOperatingCheck/run-live.sh`. It links the production dashboard into an isolated hidden hosting window, uses a reference orbit shifted to the current epoch, and refreshes the parent view five times per second. Separate countdown and offline-map image comparisons verify that both keep advancing in active, inactive and background Mac scene environments. Before/after images are saved in `.build/satellite-operating`. It uses a temporary planner store, without network access, radios or changes to the user's library. This also exercises the shared timer lifetime used by iPhone; foreground/background guidance still requires an iPhone check.

Manual acceptance on both apps:

1. Open **What Can I Work Tonight?** with a Louisiana site and a device in another time zone. Confirm site-local 18:00–06:00 boundaries, including after midnight. Try manual site time zones and a custom window.
2. Expand filters. Choose either starter handheld, create a new profile, change mode/cutoff/favorites and compare rankings. Check that changing filters during calculation never publishes results from the old settings. Open a passband result and choose an actual signal frequency.
3. Open an in-progress result with **Follow time** enabled, then launch **Work This Pass** on iPhone or **Live Tracking Dashboard** on Mac. Leave it open for at least ten seconds and confirm the countdown decreases and satellite marker moves. On Mac, also switch focus to another window and back. Check start direction/countdown, rehearsal, return to current time and ended-pass labels. Save the pass and repeat from Saved Passes. Confirm radio/downlink choices survive entering/leaving the display.
4. On iPhone, disconnect from the Mac, enable airplane mode and reopen a saved pass. Confirm tracking, maps, tuning, rankings and tonight calculations work from downloaded data. Try a different saved planning location and verify the original pass warns without silently moving.
5. During a real pass, compare the predicted bearings and receive step changes to reception. On iPhone enable speech, haptics and screen wake; confirm backgrounding/closing stops speech, rehearsal stays silent, and screen-idle behavior is restored. Existing one-hour local reminders remain independent.

No installed iOS simulator runtime was available during development; iPhone speech, haptics, screen behavior and live field operation require owner validation on a device. Mac production views can be rendered with an isolated hidden hosting window without launching a separate preview app.
