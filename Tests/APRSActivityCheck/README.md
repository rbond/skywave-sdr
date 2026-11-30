# APRS Live Activity layout checks

Run `zsh Tests/APRSActivityCheck/run.sh` with Xcode installed. This renders the production SwiftUI card and compact components on a macOS host into `.build/aprs-background/renders`. It covers 320/430-point cards and 28/52/62-point compact regions, monitoring/background/checking/stale states, empty sessions, long callsigns and large counters. These are layout previews with sample data, not system iPhone screenshots or evidence of RF reception.

`zsh Tests/BBLinkCheck/run.sh` checks packet reception across a long simulated suspension, no background polling/transmission, fresh status after returning, bounded display state and the existing transmit guards. `Tests/RemoteLifecycleCheck/run.sh` retains the Mac audio/TLS/Radio Live Activity behavior. Before upload, run `Tests/LiveActivityCheck/verify-archive.py ARCHIVE --require-satellite-widget --require-widget-map --require-weather --require-aprs` and verify deep strict signatures.

Owner checks on the TestFlight iPhone:

1. Connect B.B. Link in receive-only mode and confirm the adapter and paired radio. Hear packets before locking.
2. Lock for several minutes, use another app, and return. Reception should retain its connection and accumulate packets/stations. The app briefly checks fresh radio status on return.
3. Inspect compact/expanded Island and Lock Screen. Compare actual counts and last-heard source with the app. Tap the card to open direct APRS.
4. Turn off Show APRS Live Activity or dismiss the card. Reception should continue. Stop should disconnect and remove the activity.
5. Confirm Radio audio's separate card and Pause still work if used. iOS chooses how concurrent activities appear.
6. A quiet snapshot can become LAST STATUS without stopping reception. No unverified band/frequency, position, messages or pairing data should appear.
7. A real lost Bluetooth connection or process termination still needs explicit reconnect. Normal lock/app switching should not. Unfinished beacon reviews are cancelled; an unfinished Bluetooth beacon submission stops with uncertain delivery and is never retried.

Bluetooth background scheduling and real ActivityKit system presentation require these device checks; a Mac-host test cannot establish them.
