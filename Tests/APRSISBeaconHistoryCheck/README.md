# Sent APRS-IS beacon history

Run `zsh Tests/APRSISBeaconHistoryCheck/run.sh`.

The checks use isolated preferences and typed synthetic packets, with no network, location, radio or packet writer. They cover exact encoded public coordinates/packet retention, successful/failed/cancelled/uncertain attempts, interrupted-write restoration without replay, legacy latest-marker import without invented data, in-flight clear protection, corruption preservation and explicit replacement, bounded storage, exact successful TNC2 exports, spreadsheet-safe CSV, well-formed GPX and separate station/trip segments.

Native Mac/iPhone history presentation, save pickers and shared offline-map interaction are validated separately; this suite does not claim a device or public APRS-IS send.
