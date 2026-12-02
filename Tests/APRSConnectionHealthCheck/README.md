# APRS connection health

Run `zsh Tests/APRSConnectionHealthCheck/run.sh`. The focused Swift 6 checks use synthetic clock and inbox events only. They do not create a radio transport, send RF, request permissions or open the installed app.

The focused suite passes 24 assertions. The initial health feature passed 543 combined assertions plus the encrypted remote lifecycle checks. The later ten-minute window and packet setup summary changes passed 567 assertions across Health, Diagnostics, shared features, Radtel, local APRS and Mac Bluetooth, plus encrypted remote checks. Mac and both iOS Simulator SDK architecture builds passed; no iOS Simulator runtime is installed.

Coverage separates transport opening/bytes, actual decoded packets and matching peer replies. It checks stale/clock-changed timestamps, independent B.B. Link hop freshness, wrong callsign/SSID/ID rejection, duplicate ACKs, pending messages alongside earlier delivery, explicit rejection, late ACK history after a new connection, history restoration, bounded metadata and Codable round trips. Current evidence is ephemeral and resets on a new connection; delivery history remains persistent.

Production adapter and UI coverage is in `Tests/APRSDirectFeaturesCheck`, `Tests/BBLinkCheck`, `Tests/RadtelAPRSCheck`, `Tests/APRSLocalToolsCheck` and `Tests/KenwoodBluetoothMacCheck`. `Tests/RemoteLifecycleCheck` covers optional health metadata, old-peer compatibility and the authenticated loopback relay. The Mac/iOS app targets also build the shared Health UI.

The UI uses ten-minute reception and five-minute peer-response freshness windows. It does not probe either radio, estimate signal strength, or promise continuous RF reachability. Actual native iPhone layout/accessibility and real radio observations remain device checks; between-machine RF testing is deferred at the owner's request.
