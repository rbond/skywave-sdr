# FAA aircraft registration index

AircraftRegistry.sqlite maps Mode S addresses to U.S. N-numbers and, when supplied, manufacturer, model and manufacture year. It joins the Aircraft Registration Master file to the FAA Aircraft Reference file. The index includes FAA registration status V or T and omits ambiguous address records. Registrant names, addresses, serial numbers, kit manufacturer names and other registration fields are excluded.

Source: [FAA Releasable Aircraft Database](https://www.faa.gov/licenses_certificates/aircraft_certification/aircraft_registry/releasable_aircraft_download) and its [file layout](https://registry.faa.gov/database/ardata.pdf). This build used the FAA files captured on November 7, 2026 at 06:11 UTC by [Simon Willison’s public mirror](https://github.com/simonw/scrape-faa-releasable-aircraft/tree/47c2ecc25fa4e47a01c9d281ccf969f78e001b59) after the FAA download returned HTTP 403. The mirror separates the Master file by the first digit of the N-number.

To refresh, download the FAA release ZIP and run from the project root, replacing DATE with the snapshot date:

```sh
python3 Tools/build_aircraft_registry.py /path/to/ReleasableAircraft.zip Data/FAA/AircraftRegistry.sqlite --snapshot DATE
```

The app bundles only the derived SQLite file. Registration details come from the dated U.S. snapshot and may be unavailable or stale for a given received address.
