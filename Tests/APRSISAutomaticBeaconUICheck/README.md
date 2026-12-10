# Automatic APRS-IS native UI checks

After the Mac Debug build, run:

```sh
SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSISAutomaticBeaconUICheck/run.sh
```

Current result: **30 native assertions passed**. Log: `.build/aprs-is-automatic-ui-check.log`; screenshots: `.build/aprs-is-automatic-ui-check/*.png`.

The harness links the production engine/models and compiles the exact production `Shared/APRSISAutomaticBeaconViews.swift` source into the test module. Test-only aliases and whole-module compilation let it render private configuration/review content without changing the app's default collapsed state or exposing a product testing API. A prebuilt-module private opaque-view access triggers a Swift compiler linkage error, so the harness avoids that path.

Coverage includes 320-point normal/accessibility configuration, horizontal-to-vertical GPS controls, armed/blocked/stale-GPS status and visible Stop controls, native Mac review sheets, receive-only state and explicit-only fixture submissions. Review sheets use their real Mac minimum width (560-point fixture); these snapshots do not claim native iPhone sheet sizing. Isolated preferences, fake verified transport and fake position provider avoid real GPS, Keychain, public APRS-IS or RF. The test asserts rendering cannot arm, request GPS, send or fabricate received packets.

Screenshots were inspected for complete labels and sensible vertical fallback rather than letter-by-letter wrapping. These are render checks, not an automated physical-phone interaction, permission, VoiceOver or background-delivery test; those remain device checks.
