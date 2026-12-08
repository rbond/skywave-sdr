# APRS-IS watchlist checks

Run `zsh Tests/APRSISWatchlistCheck/run.sh`. It compiles the production Internet watchlist, shared Mac/iPhone controls and existing RF watchlist with Swift 6 on macOS 14. Tests use isolated preferences, an injected clock and notification/permission callbacks; no notification request, network connection or physical radio is used.

Coverage includes exact source/suffix normalization, Internet-only input evidence, path/object/wrapped-origin exclusion, live last seen with alerts disabled, explicit first-sighting and return-after-quiet alerts, repeated-packet suppression, clock rollback/nonfinite dates, permission denial and late approval, persistent preferences without replayed observations, corrupt/future archive preservation/reset, independent RF lists and notification content, and bounded station/alert storage.

December 8, 2026: **67 assertions passed**, including compilation of the actual shared SwiftUI controls on macOS 14 with Swift 6. The same model, actual controls and test sources also passed an iOS 17 Simulator SDK Swift 6 typecheck. Logs: `.build/aprs-is-watchlist-check.log` and `.build/aprs-is-watchlist-ios-typecheck.log`.

Only app services call the receive observer at their accepted live APRS-IS boundary. A tagged historical packet is not intrinsically distinguishable from a live packet in this model; archive/sample/snapshot exclusion is therefore also verified at the production service integration boundary. Internet alerts require the listener to be running; the iPhone retains foreground-only reception. Native iPhone gestures, VoiceOver/Dynamic Type, notification appearance and OS lifecycle remain physical-device checks.
