# Receiver Desk layout check

On an Apple silicon Mac, build the Debug Mac app and link the check against its object files.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveSDR -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/Studio/derived build
zsh Tests/ReceiverDeskLayoutCheck/run.sh
```

Run the two companion checks against the same build to exercise Kenwood USB audio and Radtel recording with a pending tuning review.

```sh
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

For every switch, the test checks sidebar pixels, the receiver selector’s position and the native frequency field. It verifies that the first Studio sidebar has a distinct blue tint at x = 6 and y = 140, then compares later renders with that sample to account for display profiles. The selector must move to the bottom in Studio and return to the top in Classic.

Each switch checks local and phone ownership, tuning, signal settings, a saved station, an APRS status fixture, a live FM scan on a third simulated radio and Signal Discovery. Twenty switches occur during simulated replay. Removing the view from its window must stop desk playback and discovery while the independent streams stay active.

Screenshots and logs are under `.build/Studio/tests/receiver-desk`. CPU is measured during five seconds of steady reception. Peak resident memory covers the process up to each reading, so the Studio reading also includes the earlier Classic phase. These figures are diagnostic. Native AppKit controls can draw incompletely offscreen. The check does not exercise a physical receiver, a paired phone, the layout menu or Bluetooth and USB discovery.
