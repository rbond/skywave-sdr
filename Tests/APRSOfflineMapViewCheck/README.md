# Downloaded APRS map rendering checks

After a successful Mac Debug arm64 build, run:

```sh
SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSOfflineMapViewCheck/run.sh
```

The native harness links the actual app module and uses bundled captured OpenFreeMap vector fixtures. It checks local exact and parent tile rendering, preference for higher downloaded detail, bounded-cache reuse, malformed/oversized tiles, missing coverage, cancellation/deletion, RF/Internet symbol evidence, missing legacy coordinates, native annotation selection, programmatic camera commands, viewport reporting, and explicit gesture cancellation. It starts no radio, APRS feed, location observation or tile-download session.

Validation on December 8, 2026: **35 native assertions passed** against the rebuilt Mac app module. Shared bridge, model and vector-renderer code also passed standalone Swift 6 typechecks for macOS and the iOS Simulator SDK. Cache checks allow ordinary NSCache eviction and verify valid saved-parent fallback after detailed backing data is removed; they do not assume a cache permanently retains deleted files.

`MKTileOverlay.canReplaceMapContent` is enabled and the tile loader has no URL template or network fallback. Apple's property is a drawing hint, not a documented promise that MKMapView itself makes zero network requests. Usability with networking unavailable and real iPhone gesture/VoiceOver/Dynamic Type behavior remain separate device checks. Rendering limits and source/type/age selection continue to be owned by the caller before it passes display items into the map.

The test application contains the real APRS symbol resources. Native output is saved to `.build/offline-map-view/native-map.png`. MapKit's bitmap map capture omits the annotation layer, so the actual selected annotation is captured separately in `native-annotation.png`; its visible bounds, complete car symbol and callsign were checked. Core Animation/MapKit capture completeness must be inspected rather than inferred from file creation.

December 9, 2026: 43 native assertions pass, including repeated annotation mouse dismissal, accessibility clear/reselect, native MapKit reselection, unchanged source/display history and stale selection callbacks after clear/dismantle. The keyless standalone native window cannot validate raw first-click/reselect behavior in an active Mac app; physical iPhone gestures and VoiceOver also remain manual checks. Log: `.build/aprs-test-logs/selection-offline-native.log`.
