# Receiver Desk layout check

On an Apple silicon Mac, build the Debug Mac app and link the check against its object files.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveSDR -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/Studio/derived build
zsh Tests/ReceiverDeskLayoutCheck/run.sh
```

The navigation check runs independently for both Mac editions. Run the Kenwood and Radtel checks against the same Debug build to exercise USB audio and recording with a pending tuning review.

```sh
zsh Tests/StudioNavigationCheck/run.sh
zsh Tests/ReceiverDeskMenuCheck/run.sh
SKYWAVE_DERIVED_DATA=.build/Studio/derived SKYWAVE_CHECK_OUTPUT=.build/Studio/tests/kenwood \
  zsh Tests/KenwoodSpectrumCheck/run.sh
zsh Tests/RadtelAudioCheck/run.sh --layout
```

To repeat the desk check for the Mac edition without Broadcast TV, use separate build and capture directories.

```sh
xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveSDR -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/Studio/no-atsc \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG SKYWAVE_WITHOUT_ATSC' build
SKYWAVE_DERIVED_DATA=.build/Studio/no-atsc SKYWAVE_DESK_CHECK_OUTPUT=.build/Studio/tests/receiver-desk-no-atsc \
  zsh Tests/ReceiverDeskLayoutCheck/run.sh
```

Use `SKYWAVE_DERIVED_DATA` to select another Debug build directory. Use `SKYWAVE_DESK_CHECK_OUTPUT` to keep artifacts separate across editions. An optional `--baseline` run links against pre-layout objects in `.build/Studio/baseline`. It records one reference image and the same five-second measurement, then checks window teardown. The normal run works independently.

The check hosts the production SwiftUI `ReceiverView` in a hidden 1320 × 940 window. It supplies simulated radios, a temporary home, isolated preferences and a local discovery index. Missing and invalid preferences must use Classic. A second hidden window hosts the Settings layout picker. Its segmented control performs the first two switches. For the remaining 98, the check writes `ReceiverDeskLayout` directly and checks that the picker follows.

For every switch, the receiver selector must move between the top 125 points in Classic and the bottom 125 points in Studio. The native editable frequency field must stay in the window and show 146.520 MHz.

The same open desk then changes size and Studio preferences. The selector reports its SwiftUI color scheme. The check locates app search and measures the scroll views for Signal Controls and receiver activity, then returns to Classic.

| Screenshot | Window size in points | Studio appearance and controls |
| --- | --- | --- |
| `studio-wide-dark.png` and `studio-wide-light.png` | 1440 × 960 | Dark and Light with Signal Controls on the right |
| `studio-default.png` | 1100 × 800 | Dark with Signal Controls below the spectrum |
| `studio-narrow.png` | 900 × 680 | Light with the right inspector moved below to fit |
| `studio-hidden.png` | 900 × 680 | Dark with apps, Signal Controls and activity collapsed |
| `studio-restored.png` | 1440 × 960 | Dark with apps and activity restored and automatic docking on the right |
| `studio-pinned-fm.png` | 1320 × 940 | Manually tuned FM with an edited saved name, decoded station identification and the pins list collapsed |

The FM check covers matching by frequency, mode precedence, profile changes and pin removal during playback. Viewport checks cover the full FM and HD overview, band edges, receiver limits, custom ranges, Explore, zoom limits and click mapping inside and outside the captured range.

The test also hosts the compact Signal ID inspector separately and captures `studio-signal-id.png`. It supplies one simulated signal in the temporary reference library and checks that inspecting 146.540 MHz leaves the dial at 146.520 MHz. This exercises local matching and display without downloading a catalog or selecting the waterfall menu.

Each switch checks local and phone ownership, tuning, signal settings, a saved station, an APRS status fixture, a live FM scan on a third simulated radio and Signal Discovery. Twenty switches occur during simulated replay. Removing the view from its window must stop desk playback and discovery while the independent streams stay active.

Screenshots and logs are under `.build/Studio/tests/receiver-desk`. CPU is measured during five seconds of steady reception. Peak resident memory covers the process up to each reading, so the Studio reading also includes the earlier Classic phase. These figures are diagnostic. Native AppKit controls can draw incompletely offscreen. The check does not exercise a physical receiver, a paired phone, the layout menu or Bluetooth and USB discovery.

Set `SKYWAVE_DESK_COMPARE_CONTROLS=1` to add a five-second sample with Signal Controls open and another with them closed for each layout. These four samples use the same two windows at unchanged sizes. The runner saves the additional `classic-controls-open.png` and `studio-controls-closed.png` captures. The separate menu check hosts the production View commands in an isolated AppKit process.
