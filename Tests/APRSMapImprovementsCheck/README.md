# APRS map improvements validation

Run `zsh Tests/APRSMapImprovementsCheck/run.sh` for the shared Foundation checks. The suite compiles the production packet parser, position history, map filter and map-only overlay directly with Swift 6. It uses no network, radio, notifications or persisted application store.

The **70 assertions** cover primary/alternate tables, alpha and numeric overlays, compressed numeric overlay normalization, timestamped reports, Mic-E byte order, objects, variable-length items and item withdrawal, malformed symbol fallback, RF/Internet symbol isolation, additive station-type filtering, unknown legacy observations, same-time symbol enrichment and conflicting-symbol tie stability, migration without duplicate observations or reception replay, and bounded history after the original RF packet has been evicted by 405 Internet reports.

After building the Mac app, run `SKYWAVE_DERIVED_DATA=<build-folder> zsh Tests/APRSMapImprovementsCheck/run-wire.sh`. It links the real Mac module and tests optional symbol metadata in the production remote models, source/type projection, new/old Codable compatibility, invalid Unicode/oversized symbol rejection and the real 256 KiB transport budget. Optional symbol metadata must be shed with position provenance before core history or radio/control context changes. The default build folder is `.build/DerivedData`.

The Activity icon addition also carries an optional per-packet `reportedSymbol`, derived at the Mac's packet boundary. Older archives/peers omit it; existing Codable consumers remain compatible. The wire suite now passes **20 assertions**, including shedding these packet symbols when optional metadata exceeds the frame budget (`.build/aprs-feed-actions-wire.log`).

Existing coverage remains relevant: `Tests/APRSPositionCheck/run.sh` checks actual Mic-E/AX.25/AFSK and archive migration; `Tests/APRSMapFilterCheck/run.sh` checks freshness and retained input categories; `Tests/APRSMapOverlayCheck/run.sh` checks independent radio and Internet histories. SDK builds and native view tests validate platform integration separately. These tests do not establish physical iPhone layout, VoiceOver/Dynamic Type, live services, Bluetooth background behavior or on-air transmission.

Validated December 8, 2026 on `codex/aprs-map-improvements`:

- Mac Debug arm64 build and iOS Simulator SDK arm64 app/widget build passed. Build logs: `.build/aprs-map-improvements-mac.log` and `.build/aprs-map-improvements-ios.log`.
- The 70 model checks, 23 camera checks, 19 new native symbol-wire checks and 41 existing native reception-wire checks passed. Existing 30 map-filter, 34 overlay, 45 origin and 52 reception checks also passed.
- Production phone regression checks passed: 36 overlay/source-isolation assertions and 39 direct APRS-IS lifecycle assertions, using fake transports and isolated stores.
- Both app bundles contain the three original 1024 × 384 symbol sprites, plus description JSON and full attribution matching the shared source resources. The 452 native [symbol/layout checks](../APRSSymbolCheck/README.md) passed, with settled light/dark contact sheets, reference rendering and 320-point control captures. Mac rendering with an accessibility-size environment does not establish native iPhone Dynamic Type behavior.
- No iOS Simulator runtime is installed; the successful SDK build does not establish native iPhone gestures, accessibility or OS lifecycle behavior. No physical radio, RF transmission or public APRS feed was used. These feature checks preceded the subsequent internal TestFlight **0.1.0 (48)** upload; see [distribution notes](../../TESTFLIGHT_SETUP.md). No new Mac installer was produced.

Protocol references: [APRS101 chapters 9–11 and 20](https://www.aprs.org/doc/APRS101.PDF). Compressed numeric overlays use `a`–`j` on the wire and are normalized to `0`–`9` before storage and display. Unknown position symbols stay unknown rather than being inferred from a later status packet, a weather cache or a callsign SSID.
