# Shared digital reception check

`main.swift` links against the Debug Mac app's object list, using entry point `_digital_remote_check_main`, like `Tests/ReceiverDeskPhoneCheck`. It opens no physical radio or visible window.

Build `SkywaveSDR` into `.build/Xcode`, then run:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
  -I .build/Xcode/Build/Products/Debug \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/DigitalRemoteCheck/main.swift \
  -Xlinker -filelist \
  -Xlinker .build/Xcode/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList \
  -Xlinker -e -Xlinker _digital_remote_check_main \
  -lsqlite3 -lz -o .build/digital-remote-check
.build/digital-remote-check
```

The check uses the existing Apple Silicon `jt9` and `wsprd` helpers under `.build/tools/wsjt-x` and their upstream sample WAV files in `source/samples`. It checks fake-radio ownership/capture and injected delayed decoder results, then executes the real helpers on FT8, FT4 and WSPR samples. The existing `Tests/RemoteCheck` covers shared message round trips, bounds, presets and authenticated transport/audio regressions.

The Mac-started runs opt into decoder training with a temporary journal. They verify the captured mode, receiver and UTC slot, a usable waterfall without stored audio or I/Q, export provenance and a manual override after reload. The phone-started checks keep the journal empty.

For a real-time replay, compile the check with `swiftc -O` and run `SKYWAVE_DIGITAL_BAND=1 .build/digital-remote-check`. This adds about 16 seconds. The check places the existing FT8 recording into a simulated 40 m receiver span and runs the three background channels together. It requires the FT8 decoder to produce a usable training crop through the live demodulator. Run on an idle Mac to avoid dropping blocks.
