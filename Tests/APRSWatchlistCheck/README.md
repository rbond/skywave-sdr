# Station Watchlist Alerts validation

From the repository root:

```sh
zsh Tests/APRSWatchlistCheck/run.sh
```

The Swift 6 executable runs 73 assertions against the shared production watchlist model and Bluetooth packet service. It checks defaults/no implicit permission request, callsign/SSID normalization and exclusions, exact outer-source matching rather than path/object/wrapped origin, first sighting and quiet thresholds, baseline extension on every RF packet, exclusion of explicit Internet-origin receptions from RF freshness/alerts, same-device cross-source suppression, clock rollback, interval changes, restart/off/on behavior, denied and stale asynchronous permission approval, settings persistence, protected malformed/future/wrong-type data and explicit reset, 100-station/50-attempt bounds, notification content privacy and station-versus-inbox navigation. It uses the actual bridge and native Bluetooth decode paths with fake transports, including packets delivered while backgrounded and ignored after Stop. Notification content is constructed but never posted to the OS. No hardware, permission prompt or RF.

After a Mac Debug build in `.build/DerivedData`:

```sh
zsh Tests/APRSLocalToolsCheck/run.sh
zsh Tests/KenwoodBluetoothMacCheck/run.sh
zsh Tests/APRSDirectFeaturesCheck/run.sh
zsh Tests/BBLinkCheck/run.sh
```

The 66 local tools assertions include simulated USB packets and real native AFSK decoding of fake RTL-SDR/SDRplay samples, shared observer identity across all Mac inputs, source-aware first/return alerts, duplicate copies, stopped/late packet guards, and no radio writes while browsing with USB transmit enabled. Enabled/off/unreadable watchlist sheets render at native Mac sizes alongside existing station/history/messages/health/map layouts. PNGs: `.build/aprs-local-tools-check/watchlist-*.png`. Captures have native control/toolbar limitations and do not establish interactive notification behavior. Existing Bluetooth/Receiver Desk layout checks pass (53), as do direct-feature (33) and B.B. Link background/session regressions (75). Both Mac and iOS Simulator app targets build.

Manual checks: notification allow/deny and system-level revocation, first heard/quiet return with a real peer, local banner/sound and notification tap into each input's station details, a station evicted from retained history, phone lock-screen/background delivery, force-quit/restart, add/remove via station details and Contacts, search/keyboard/VoiceOver/Dynamic Type, and real simultaneous USB/SDR reception. No automatic radio connection is expected on notification tap. No source list/alert synchronization to Through Mac is implemented; the Mac alerts locally and the phone's direct B.B. Link list stays independent. Quiet is time since a received packet and can include disconnection, never proof of station offline/online or direct RF reach. No TestFlight or installer upload is performed by these checks.
