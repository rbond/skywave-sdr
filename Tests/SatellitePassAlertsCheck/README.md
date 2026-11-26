# Saved satellite pass reminders

Run `sh Tests/SatellitePassAlertsCheck/run.sh`.

The suite runs the production scheduler with an injected notification client and temporary satellite stores/preferences. It never asks permission or posts a real system notification. Checks cover exact one-hour lead time, UTC calendar requests independent of device/site clock settings, site-specific message content, permission approval/denial/recovery, per-pass choices, automatic reminders with individual exceptions, persistence across app reopen, Mac/iPhone preference isolation, existing-pass identity, changes/deletions, failed replacements, bounded nearest-pass queues, preservation of Space Weather/NOAA requests, five-second tests and cold/repeated/deleted-pass routes. A suspended native-add simulation verifies deletion cannot resurrect a stale request. The actual UNNotificationRequest content/trigger builder is exercised without accessing a native notification center.

Also run `sh Tests/SatellitePlannerCheck/run.sh` and `zsh Tests/RemoteLifecycleCheck/run.sh` after changing shared persistence or lifecycle behavior. Both production targets must compile.

Physical device checks, using signed current apps:

1. On iPhone, open Satellites → Saved Passes → a pass more than one hour away. Turn on **Remind me 1 hour before** and allow notifications. Check its scheduled state. The equivalent control is in the Mac pass detail.
2. Open **Pass Notifications** from the main Satellites screen. Use **Send Test in 5 Seconds**, then leave/close the app or lock the phone. Verify the banner/sound according to device settings. Tap it to open the sample saved pass (or the planner if none are saved). The test prefers an upcoming pass you selected for reminders. Verify cold launch, repeated taps, back navigation and a tap when Connection/location/settings sheets were open.
3. Enable automatic reminders for all saved passes, mute one pass and download additional Mac passes on iPhone. Confirm the phone’s own choices govern the new reminders. Delete a queued pass and confirm its request disappears.
4. Verify a real one-hour reminder while the app is closed, offline and without a Mac connection. Confirm site time in its body while the phone uses a different time zone. With Focus/notification restrictions, system policy can delay or silence presentation.
5. On Mac, check that satellite banners and taps coexist with Space Weather banners/test taps and NOAA alerts. Confirm foreground presentation, quit/relaunch and notification settings changes. A sleeping or powered-off computer is not guaranteed to alert at the intended time.

Native delivery, OS permission prompts and notification-tap UI require real signed app/device checks. Host fake-client tests and iOS compilation do not establish locked-screen delivery. No APNs server, new background mode, radio runtime or shared remote protocol field is required. Existing offline pass/cache formats remain readable. Older iPhone builds can still download passes but do not schedule reminders. The service conservatively bounds its own queue and refills on app activity, saved-library changes and minute checks while execution is available; it cannot refill beyond that queued coverage while the process is stopped/suspended.
