# HD Weather/Traffic native checks

Build the Debug macOS app, then run from the repository root:

```sh
zsh Tests/HDWeatherMapCheck/run.sh
```

Set `SKYWAVE_DERIVED_DATA` to use another Debug build directory. The runner links the production app module and object files; it does not substitute a map overlay or image renderer. It denies outbound IP networking while running the fixture.

Checks cover geographic bounds and dateline image splitting, camera preservation, traffic mosaics, basemap overlay ordering, real downloaded-vector rendering and loader cancellation, offline placeholders, online/offline transitions, and northern PNG row orientation. Bundled Denver vector data supplies a temporary local map package. The native map stays detached from windows during coordinator checks.

Production Image Only and station controls render together using fully transparent and sparse synthetic PNGs at 950×650 and 1000×800. The complete production window also renders at both sizes with an injected temporary map store; local native control activation selects Image Only (accessibility press, segmented-control target/action, or local mouse events, depending on AppKit's presentation). Pixel checks verify visible checkerboards and retained sparse image pixels; PNG captures are saved in `.build/hd-weather-map-check/`. Receiver Desk's real location/profile pin APIs are checked against an isolated temporary SQLite database and separate preferences, including reload and removal. The fixture uses synthetic SDR and Bluetooth transports and starts no hardware route, location request or tile download. It never interacts with the running Skywave app.

Live broadcast reception, actual saved-area download, full-window keyboard/VoiceOver and physical iPhone behavior remain separate checks. HD Weather/Traffic is Mac-only.

The full-window fixtures use dark appearance and sample four production 250ms refresh cycles at each size, changing weather/traffic counts through single and double digits and alternating digital-lock status. Native Weather/Traffic and Map/Image Only actions exercise both pickers. Segment heights and vertical positions must remain compact, aligned and stable relative to the initial frame; refreshed dark map/image screenshots allow visual inspection of the explicit horizontal labels. The separate image-component captures retain light appearance.

December 10, 2026: all **82 native assertions passed** against the rebuilt Debug macOS app, including the Display-label refresh regression. Light component and refreshed dark full-window captures at both supported sizes were inspected; the minimum-height window keeps lower image details accessible by scrolling.
