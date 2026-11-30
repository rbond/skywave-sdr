# Dedicated telemetry and bulletin views

Run pure Swift 6 checks:

```sh
zsh Tests/APRSDataViewsCheck/run.sh
```

69 assertions cover classic/extended finite T# values, MIC sequence with/without comma, decimal/missing/digital-only reports, comments, malformed fields, exact source/SSID metadata, complete coefficient triplets and bit sense, stable receive ordering and non-retroactive scaling, metadata-only stations, one bounded wrapper, duplicate record IDs, 400-packet/120-report/20-issue bounds, BLN general/group/announcement addresses, source/line replacements and copy counts, literal ACK-like/braced content, empty lines and malformed receive times. No radio, notifications or RF.

After building Mac Debug with `.build/DerivedData`:

```sh
zsh Tests/APRSDataViewsCheck/run-native.sh
zsh Tests/APRSLocalToolsCheck/run.sh
zsh Tests/KenwoodBluetoothMacCheck/run.sh
zsh Tests/APRSReceptionCheck/run-wire.sh
zsh Tests/KenwoodPacketCheck/run.sh
zsh Tests/RemoteLifecycleCheck/run.sh
```

The linked native executable injects fake Bluetooth packets into the actual production session and renders telemetry list/detail/raw chart, bulletins, both empty states and Through Mac data. Its 18 assertions check layout size, no added radio commands/ACK/RF, production Codable relay fidelity, stable IDs/timestamps, no truncated-line/header fallback, original wrapper/header association, oversized fields, old-client decoding and optional-body total-frame overflow that preserves the exact core frame size. PNGs: `.build/aprs-data-check/`. Visual review caught analog/digital row identity reuse; digital rows now use distinct IDs. Captures have native control/toolbar limitations and do not establish click/scroll behavior.

Related checks: 74 local USB/RTL-SDR/SDRplay assertions include actual native AFSK decoding of telemetry/bulletins from fake audio, dedicated data views and complete optional USB relay packets without RF. Bluetooth/Receiver Desk layouts pass (53), as do reception-wire/legacy/budget checks (15), existing USB packet/control/ACK/beacon tests and production encrypted remote lifecycle/legacy compatibility tests. Mac and iOS Simulator builds pass. No physical hardware or distribution upload.

Manual gaps: phone search/keyboard/type filters, chart channel selection/scrolling, independent Inspect/Hide actions, new-copy unhide, nested sheets, accessibility/Dynamic Type, actual received definitions and real mixed-version relay. Telemetry detail is a frozen retained snapshot, not live measurement time. Definitions before/outside the retained window are unavailable; old readings are not retroactively relabeled/rescaled. T# numeric/MIC sequence forms are supported; embedded base-91/Mic-E telemetry and NWS polygon/advisory decoding are outside these views. Through Mac uses only complete relevant bodies and validated matching headers from the last 60 relayed entries; missing optional fields never fall back to previews. No cross-input metadata caching or new persistence is introduced.

References: [APRS101 chapters 13/14](https://www.aprs.org/doc/APRS101.PDF) and [APRS 1.2 proposal notes](https://www.aprs.org/aprs12.html). Finite decimal telemetry is accepted as an interoperability extension; values are not clamped to classic 8-bit ranges. Scaling and bit interpretation are shown only when corresponding received definitions are known.
