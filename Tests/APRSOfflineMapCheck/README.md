# Downloadable APRS map validation

`zsh Tests/APRSOfflineMapCheck/run.sh` compiles the production plan, HTTP downloader, local package store and vector validator with Swift 6. Tests use an isolated directory/preferences and a fake map service; they open no radio or APRS connection. Coverage includes finite/date-line bounds, complete zoom pyramids, tile-count/provider restrictions, concurrent request and total in-flight byte bounds, atomic publication and reload without network requests, local rename/delete, foreground refusal, cancellation/staging cleanup, failed transfers and explicit damaged-map removal.

`zsh Tests/APRSOfflineMapCheck/run.sh --live` additionally downloads one tiny public Denver area through the exact production transport. This is an explicit developer check, not part of normal offline tests. OpenFreeMap permits each user-started download up to 3,000 tiles/50 MB and four concurrent requests; production uses three and identifies Skywave with its User-Agent. The actual limit is enforced while downloading rather than trusting the approximate preflight size estimate. Source: [OpenFreeMap offline policy](https://openfreemap.org/tos/).

Related suites: `Tests/APRSOfflineVectorCheck/run.sh` validates actual/malformed/gzip vector tiles and native raster semantics. `Tests/APRSOfflineMapViewCheck/run.sh` links the built Mac module for native cached-tile/camera/selection checks. `Tests/APRSOfflineUIViewsCheck/run.sh` renders actual shared management controls and checks that simply browsing makes no explicit map-provider download.

The property-table regression adds a complete fake-provider download using a real 39,818-value tile. To verify the corresponding real regional tile through the production HTTP transport, run `zsh Tests/APRSOfflineMapCheck/run.sh --live-new-york`; it explicitly downloads one tiny New York overview area into `.build/offline-map-live-new-york`, independently of the app's saved maps. This is optional network validation; normal tests remain offline.

The December 8 property-table fix passed 36 store/download assertions, 61 vector assertions, both app SDK builds and the live New York download: 13 tiles / 4,260,655 bytes. Fix-specific logs are `.build/offline-map-value-regression/{store-live,vector,mac-build,ios-build}.log`. The broader native camera/management checks below passed during initial integration; their code is unchanged by this decoder-only fix.

December 8, 2026 validation passed:

- Mac Debug arm64 and iOS Simulator SDK arm64 app/widget builds: `.build/aprs-offline-maps-mac.log` and `.build/aprs-offline-maps-ios.log`.
- 34 planning/download/store assertions, including actual delivered bytes within the 50 MB cap across concurrent requests: `.build/offline-map-store-check.log`.
- 52 vector assertions, including two real attributed tiles, gzip integrity, malformed inputs, roads/water/labels and overzoom: `.build/offline-map-vector-check.log`.
- 35 native map assertions for tile resolution/coverage, camera writeback, following, gesture cancellation, selection and visible station annotation: `.build/offline-map-view/run.log`.
- 12 native UI assertions for empty/saved/damaged management, narrow navigation and no automatic downloads or mode changes: `.build/offline-map-ui-check/native.log`.
- Live production download: 13 overview tiles, 3,219,791 bytes; `.build/offline-map-live-check.log`. Completed maps were reloaded without another provider request.
- Existing phone regressions: 36 overlay coordinator/source-isolation assertions and 39 direct APRS-IS service/lifecycle assertions passed with fake transports: `.build/offline-map-phone-overlay-regression.log` and `.build/offline-map-phone-aprs-is-regression.log`.

App SDK builds validate native macOS 14/iOS 17 integration. Mac basemap/annotation and light/dark management controls were rendered and inspected. Mac native rendering does not establish iPhone gestures, VoiceOver, Dynamic Type or OS suspension; no iOS Simulator runtime is installed. The disk-only loader never makes HTTP requests, but Apple's `canReplaceMapContent` is a drawing hint rather than a guarantee that MapKit itself makes no service requests. No physical radio, RF transmission or public APRS feed is used for these checks. The phone source is included in TestFlight 49; signed archive/distribution checks are recorded separately in `TESTFLIGHT_SETUP.md`. No new Mac installer was produced.
