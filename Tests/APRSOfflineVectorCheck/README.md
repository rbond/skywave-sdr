# Offline APRS vector tile checks

Run `zsh Tests/APRSOfflineVectorCheck/run.sh`. This compiles the production bounded protobuf reader and CoreGraphics/CoreText renderer using Apple's native frameworks and system zlib. Tests use synthetic tiles and three attributed real tiles; no network or radio connection occurs during the suite.

The 61 assertions cover opaque 512×512 PNG output, geographic water/road placement, actual place-label glyphs, parent-tile overzoom cropping, raw/gzip equivalence, corrupt/truncated gzip and gzip bombs, malformed protobuf lengths/integers/UTF-8, property indexes, invalid geometry, and bounded aggregate fields/features/layers. A valid dictionary with 66,001 values verifies that indexes above 65,535 preserve the exact rendered names/classes. Invalid large indexes and excessive empty/nonempty dictionary entries still fail. Limits include 2 MB encoded, 16 MB expanded, 250,000 protobuf fields, 30,000 features, 500,000 coordinate points and 64 layers per tile. Sample render PNGs are written beneath `.build/aprs-offline-vector-check/` for inspection. Swift 6 macOS 14 and iOS 17 Simulator SDK typechecks passed.

The Mac download error `Invalid offline map tile: too many property values` was reproduced with the North Atlantic z2 fixture below: its `place` layer has 39,818 values for 1,326 features, including translated names. The former separate 30,000-value limit incorrectly rejected it. Value entries now use the existing shared 250,000-field budget, including each entry's nested fields. Byte, text, layer, feature and geometry limits are unchanged. Both download validation and cached rendering use this decoder on Mac and iPhone.

The renderer deliberately uses a small native street-map style: roads, water, land cover, building footprints and road/place names. It adds no MapLibre runtime, downloaded font or sprite dependency. It is a reference basemap, not navigation or routing software.

The real fixtures were retrieved on December 8, 2026 with an identifying Skywave User-Agent from OpenFreeMap's published TileJSON template:

- `https://tiles.openfreemap.org/planet/20261122_124456_pt/9/106/194.pbf` — 203,218 bytes; SHA-256 `1c292cda57d354d9c8ab555079aee8b39516e4947878f59f1e6ce62164adf61d`.
- `https://tiles.openfreemap.org/planet/20261122_124456_pt/13/1706/3108.pbf` — 151,249 bytes; SHA-256 `8a3cded39f8e0edba9fa68d0f9cc72efcb32a8bc4bc3f386a4895105e0640695`.
- `https://tiles.openfreemap.org/planet/20261122_124456_pt/2/1/1.pbf` — 1,307,834 bytes; SHA-256 `3a88f40006055f118916caf59f0fe13d7f8f2ccc66fa7ae07e64232b9aaeebeb`. This regional tile is part of the zoom pyramid downloaded for a New York area; it reproduced the reported property-table error before the fix.

Attribution: [OpenFreeMap](https://openfreemap.org/), [© OpenMapTiles](https://openmaptiles.org/), [OpenStreetMap contributors](https://www.openstreetmap.org/copyright). OpenStreetMap data is available under the Open Database License; these vector-tile test extracts retain that source attribution. OpenMapTiles schema documentation is at https://openmaptiles.org/docs/schema/. Provider offline limits are described at https://openfreemap.org/tos/; each request used an identifying Skywave User-Agent. The three committed fixtures total 1,662,301 bytes.

Native renderer tests do not establish the iPhone's MapKit gestures, VoiceOver behavior, real device memory use, or download lifecycle behavior. Those are validated separately from this decoder.
