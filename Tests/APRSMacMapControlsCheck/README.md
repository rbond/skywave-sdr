# Mac APRS map controls

After rebuilding the macOS SkywaveSDR Debug arm64 target, run:

```sh
zsh Tests/APRSMacMapControlsCheck/run.sh
```

Set `SKYWAVE_DERIVED_DATA` if the build is outside `.build/Xcode`.

Current result: **51 native assertions passed**. Log: `.build/aprs-mac-map-controls-final.log`.

This native harness links the production controls, camera policy, location model and offline MapKit coordinator. It sends real local mouse events to the rendered SwiftUI buttons, checks rapid zoom commands against a lagging viewport, center/scale preservation, following state, two independent windows, explicit location success/failure, initial synchronous-denial popover presentation, cancellation and delayed callbacks, and sends the same camera commands through the offline coordinator. It also checks that a newer camera command wins over a fix arriving before SwiftUI redraw, and an offline pan cancels acquisition before viewport writeback. Light and dark 360-point control renders are saved under `.build/aprs-mac-map-controls/`.

The map-colored hosting fixture exercises the common camera bindings without an online basemap. The offline coordinator uses empty local sources and items. A fake location provider supplies every fix; the harness never requests CoreLocation, radio access, an APRS connection, tile downloads or the installed app. MapKit may perform operating-system activity independently of an application's tile loader; no claim of zero system network traffic is made.

The feature is intentionally macOS-only. Shared camera helpers and the existing iPhone map presentation are compiled by both app target builds. The standalone host's SwiftUI accessibility tree is unavailable even with local UI service access, so the harness uses measured control bounds and mouse events without changing global accessibility settings. Inactive-host geometry preferences can also be suppressed; the fallback measures the real production view's intrinsic fitting size at the declared map corner. Native popover retry clicks do not dispatch reliably in the host and remain a manual check. Physical Mac location authorization, VoiceOver, live radio reception and iPhone gesture/accessibility behavior remain device checks.
