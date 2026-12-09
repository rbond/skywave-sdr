# APRS-IS transmit native UI checks

Current result: **46 native assertions passed**; log `.build/aprs-test-logs/beacon-fixes-native-ui.log`.

After rebuilding the Mac module, run `SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSISTransmitUICheck/run.sh`.

The harness packages the real Assets.car, symbol descriptions and license resources into its own app bundle, checks all three sheets resolve and car/person artwork differs, then renders production shared beacon/editor, message composer, full symbol picker and message history views. It checks receive-only/verified state, no connection or packets from merely opening editors, and no implicit automatic acknowledgements. Explicit fixture confirmation writes one message to a fake transport, allowing separate submitted and recipient-acknowledged outbox renders. Every preference suite is isolated and removed. No current-location action is invoked; no real location request, Keychain, network, notification permission or RF is used.

Inspect `.build/aprs-is-transmit-ui-check/*.png`. The editor/symbol windows use their native Mac minimum widths, while message content is additionally rendered at 320 points. These Mac snapshots do not establish iPhone presentation, Dynamic Type, keyboard, VoiceOver or native sheet interactions. Those remain device checks.

The Beacon panel is also rendered at 320 points in receive-only and verified states. Opening either panel must not connect, send or enable acknowledgements. The signed build53 archive additionally checks that Mac Activity and iPhone Show expose Beacon, with no connection-header shortcut.

Saved Internet drafts are seeded in an isolated controller preference namespace. The native editors verify restored coordinates, reopening and separation from another draft namespace; the full symbol/comment preferences remain intact. Reopening does not restore a device fix, login, transmit permission or send. Actual edits on a physical iPhone remain device checks.
