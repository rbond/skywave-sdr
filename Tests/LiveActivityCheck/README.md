# Live Activity layout and state checks

Run `Tests/LiveActivityCheck/run.sh` with Xcode installed. It renders the production
card/details/badge views at 320 and 430 points using a macOS SwiftUI host. Fixtures
cover normal, stale, GHz and long receiver/Mac labels, as well as Codable size and
frequency formatting. Images are saved under `.build/live-activity-layout`.

This is not an iOS simulator or a screenshot of the system Dynamic Island. Build
the iOS app and embedded WidgetKit extension too, then use a physical iPhone to
check ActivityKit authorization, island/Lock Screen placement and Pause delivery.
See `Tests/RemoteLifecycleCheck` for real-client transport and intent regressions.

Before upload, run `python3 Tests/LiveActivityCheck/verify-archive.py PATH.xcarchive`.
It verifies embedded host/widget metadata and catches the 90626 Siri description
rejection that prevented build 9 from becoming available in TestFlight.

Use `--require-open-control` to check the authenticated foreground launcher in
both bundles and its iOS 18 availability while retaining the app's iOS 17 minimum.
The control uses the system `antenna.radiowaves.left.and.right` symbol. Archive
metadata and a Mac-hosted render do not verify actual control appearance: build
29's custom symbol passed those checks but appeared blank on the owner's phone.
On a physical iPhone, check that the tower is visible both in the controls gallery
and after placement, and that holding it still opens Skywave after authentication.


The production `RemoteLiveActivity` owner also runs with only ActivityKit delivery replaced by a test store and an injected clock. Checks cover real-proof timestamps, no freshness from missing/stale cached data, 30-second coalescing, immediate tuning updates, a two-minute evidence-based display lease, foreground refresh, serialized/coalesced updates and immediate end on playback termination. Boundary/legacy decoding checks and the actual fresh/delayed card renders accompany this. ActivityKit/iOS rendering cadence and delivery must still be tested on a locked physical phone; no simulator runtime is installed.
