# Receiver Desk phone display check

Runs the production SwiftUI Receiver Desk in an offscreen window with simulated receivers. It checks simultaneous Mac SDRplay, phone RTL-SDR and Kenwood APRS status, including all three activity rows while viewing RTL-SDR; renders the throughput column; verifies Mac mute and stopped-playback status; and asserts that adopting the phone engine changes the editable frequency from 146.520 to 101.100 MHz and that a later shared retune updates it to 99.500 MHz. It does not open physical radios or create a visible preview window.

Run from the project root on macOS, after building the Debug Mac app:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveSDR -configuration Debug -derivedDataPath .build/Xcode build
mkdir -p .build/phone-banner-layout
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
  -I .build/Xcode/Build/Products/Debug \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/ReceiverDeskPhoneCheck/main.swift \
  -Xlinker -filelist \
  -Xlinker .build/Xcode/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList \
  -Xlinker -e -Xlinker _receiver_desk_phone_check_main \
  -lsqlite3 -lz -o .build/phone-banner-layout/check
.build/phone-banner-layout/check
```

The command uses the arm64 object list from the local Mac build. Images are written to `.build/phone-banner-layout/desk.png`, `inspecting-phone.png` and `adopted.png`. Native controls can render incompletely in offscreen captures; the editable-field assertions inspect the actual AppKit text fields.

Receiver inventory preservation and independent per-receiver snapshots are separately exercised by `Tests/ScanCheck/main.swift` with `--iphone-receivers`. Throughput smoothing and exact byte totals over authenticated TLS are checked by `Tests/RemoteCheck/main.swift`.
