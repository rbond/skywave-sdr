# Satellite planner dependencies

The Mac and iPhone compile the same prediction, profile, persistence and display code in `Shared`.

## SatelliteKit

- Upstream: https://github.com/gavineadie/SatelliteKit
- Source snapshot: commit `9a87cdb` (downloaded November 25, 2026).
- Downloaded source archive SHA-256: `a1d6164fe65b990753ee40b0819bbc007c1b06fa740893c1c0a21a0050d2234e`.
- License: MIT; full notice is bundled in `Shared/SatelliteKit-LICENSE.txt`.
- The fifteen upstream Swift files are copied into `Shared` with an `OrbitVendor` filename prefix, retaining their contents and notices. No package download is needed to build either app.
- Skywave uses the validated numerical Elements initializer and SGP4/SDP4 propagators. It does not use the vendor's legacy unvalidated TLE/JSON string parsers or its observer geometry helpers.
- Observer geometry uses WGS-84 geodetic coordinates, TEME-to-Earth rotation, true-north azimuth, range rate including Earth's rotation, and first-order one-way receive Doppler. This is a receive planning worksheet, not a transmitter or radio programmer.
- The same predictions power ranked receive passes, site-local tonight windows, the iPhone Work This Pass screen and Mac live tracking dashboard. Rankings combine geometry, useful duration and editable receive-profile coverage; they do not establish transmit compatibility or repeater activity. iPhone foreground speech/haptics use Apple frameworks; no new third-party runtime or remote data schema is required.

## Natural Earth

- Upstream: https://www.naturalearthdata.com/
- Data source: https://github.com/nvkelso/natural-earth-vector/blob/master/geojson/ne_110m_land.geojson
- Public-domain 1:110m land outlines in `Shared/SatelliteOfflineLand.geojson` are bundled in both apps.
- Bundled GeoJSON SHA-256: `9e0729ee253ca7d7a5c4ae9395fb1902264c5377c52e224d13dd85010e2835d9`.
- These outlines are available without internet. Optional detailed Apple maps may require network access. There is no dependency on previously cached map tiles.
- The same GeoJSON resource is bundled explicitly in the iPhone widget extension for its large next-pass ground-track map. Widgets use at most 64 sampled track coordinates per saved pass plus its observing site, with no orbit propagation, map-tile request or new dependency.

## Catalog services

- SatNOGS DB TLE and transmitter APIs: https://db.satnogs.org/api/
- AMSAT status API: https://status.amsat.org/api/v1/overview.php
- Refresh is explicit on the Mac. SatNOGS orbital/transmitter feeds and the AMSAT identity catalog must import successfully before replacing the cached catalog; optional AMSAT reception reports do not block updates.
- Catalog inclusion requires a confirmed, catalog-active transmitter and valid checksummed orbital elements. Amateur classification uses either the SatNOGS service or membership in the AMSAT satellite catalog, joined by NORAD ID; an Unknown service field alone must not exclude a known amateur satellite. Weather classification uses the SatNOGS Meteorological service. This is not proof of current reception. Source, orbit epoch, download time and mode-specific report time are shown. AMSAT names are preserved as searchable aliases, including in downloaded iPhone libraries; older records without aliases remain readable.
- The phone downloads a capability-negotiated frozen snapshot from the paired Mac in bounded, ordered chunks. Saved tracks are regenerated locally from lightweight bookmarks. The existing offline library is retained until the whole download validates and commits atomically.

Run `sh Tests/SatellitePlannerCheck/run.sh` for numerical and offline-library regression checks.

## Planning weather and Emcom briefing

- Native Apple WeatherKit: https://developer.apple.com/weatherkit/. Both apps use the observing coordinates and absolute pass time to choose an hourly forecast; the large iPhone widget may refresh weather independently with its own WeatherKit entitlement. Apple’s official combined mark for dark appearance and returned legal-attribution link accompany forecasts. Temperature, rain probability, cloud cover, wind and gusts provide ground-weather context; they do not change pass rankings or geometric visibility/reception predictions.
- Forecast caching is bounded to eight locations and expires at the earlier of provider expiry or 15 minutes after fetching. It is a temporary performance cache, separate from saved-pass storage and remote downloads. Missing/expired weather does not prevent offline tracking or maps. The widget advances its saved schedule offline; network weather refresh timing belongs to WidgetKit.
- Mac **Emcom → NWS Location Weather** uses https://www.weather.gov/documentation/services-web-api directly for U.S. point forecasts, nearby station observations and official alerts. It uses native URLSession with an identifying User-Agent, preserves official alert wording and links, distinguishes unavailable alert checks from successful no-alert results, and retains timestamps when showing a previous in-memory briefing after a failed refresh. Site selection does not change satellite planning. No weather notifications or background alert monitor are added.
- Emcom uses NWS rather than WeatherKit because Apple’s WeatherKit terms exclude emergency/life-saving application uses. No new third-party code or radio runtime is introduced. Both sources are inventoried in Behind the Signal.

## Illumination and visual geometry

Skywave uses the existing SatelliteKit solar direction, a seasonally varying Earth–Sun distance, and the apparent Earth/Sun disk geometry described by T.S. Kelso at https://celestrak.org/columns/v03n01/ to distinguish sunlight, penumbra and umbra. Observer solar elevation is computed in the same Earth-fixed frame as the pass. Visual opportunities require an illuminated satellite above the geometric horizon and solar elevation ≤ −6°. The spherical-Earth/approximate-Sun model omits atmospheric/refraction corrections, terrain, brightness and weather. No extra package, network request, archive field or remote protocol change is needed.
