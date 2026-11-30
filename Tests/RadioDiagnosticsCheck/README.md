# Diagnostics & Support validation

Run `zsh Tests/RadioDiagnosticsCheck/run.sh` from the repository. The Swift 6 check uses a simulated B.B. Link radio; it does not connect to hardware or transmit RF.

Coverage includes all supported connection/concern combinations, quiet channels, current versus restored/stopped packet history, old/future timestamps, settings failure versus earlier verification, persistent TN timeout reporting, KISS recovery, USB control restoration after D-STAR data, missing runtime files, unsupported Bluetooth audio and iPhone NMEA, fresh/stale GPS, bounded/scoped events, payload/identifier exclusion and a frozen support report. Capturing checks/report state must not increase radio commands, KISS Exit or packet submissions.

`Tests/KenwoodBluetoothMacCheck/run.sh` also renders Diagnostics, its report preview, Receiver Setup and existing Desk/Map/tools layouts. It verifies opening/closing these views does not start another connection or alter ownership, USB preferences or RF submission. `Tests/KenwoodBluetoothGPSCheck/run.sh`, `Tests/BBLinkPacketSetupCheck/run.sh` and `Tests/BBLinkCheck/run.sh` cover GPS/session cleanup and settings/background regressions.

Build both SkywaveSDR and SkywaveRemote. Manual follow-up: actual iPhone navigation, Dynamic Type/VoiceOver, Preview → Files export/cancel/error, the Mac Help/Setup/APRS/GNSS routing and export panel, denied permissions, unplugged hardware, multiple radios, quiet/live channels and actual receiver/service failures. Builds and simulated checks cannot validate physical Bluetooth reliability, RF reception or USB hardware/API health. Radtel is not enabled until its transport protocols/capabilities are verified.
