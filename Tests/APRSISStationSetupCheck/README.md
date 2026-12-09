# APRS-IS station setup integration checks

Current result: **76 assertions passed** against the production Mac module and exact phone service; final log `.build/aprs-station-setup-integration.log`.

After rebuilding the Mac module, run `SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSISStationSetupCheck/run.sh`.

The harness links the production Mac service and compiles the unchanged phone service against production shared types. Fake transports supply server responses, memory credential storage replaces Keychain, and every preference suite is isolated and removed. It checks legacy Receive Only migration, stored-code omission from Receive Only logins, verified/rejected/mismatched identity handling, live-feed and preset isolation, secret-free settings/remote snapshots, stale credential metadata, storage errors, stop/background readiness reset and explicit-only foreground reconnection. It inspects pure Keychain query attributes for per-device scopes, base-call normalization and synchronization policy without calling Security storage APIs.

No public APRS server, real Keychain, physical radio or notification permission is used. Native credential field interaction and device Keychain lock/unlock behavior remain manual Mac/iPhone checks. These checks cover station/login boundaries. Beacons and new messages require separate reviewed actions, covered by the transmit suites. Automatic acknowledgements start off; receiving a numbered message does not produce an ACK by default.
