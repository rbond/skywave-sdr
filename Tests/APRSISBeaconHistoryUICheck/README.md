# Native sent-beacon history UI

After rebuilding the Mac Debug target, run `SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSISBeaconHistoryUICheck/run.sh`.

The fixture uses production history/store views, isolated preferences and typed synthetic beacon records. The submitted trail starts off, so opening and exporting history creates no map view or map-tile request. The 18 native assertions exercise real grouped scrolling, CSV/TNC2/GPX Save panel names/types, cancelling and reopening, and preservation of every outgoing attempt. Screenshots and logs are under `.build/aprs-is-beacon-history-ui/`.

The standalone host cannot reliably dispatch the system Save action or destructive confirmation buttons; those unsupported gestures are excluded rather than reported as product failures. No export files are written. Raw export correctness, archive reset/clear isolation and GPX XML are covered by `APRSISBeaconHistoryCheck` (35 assertions).

Manual validation on both Mac and iPhone:

1. Save a CSV, TNC2 and GPX export; verify the chosen file and filename-specific success feedback.
2. Open Clear Sent Beacon History, cancel, and verify attempts remain. Confirm Clear and verify only outgoing beacons/markers disappear; messages and received station histories stay.
3. With an unreadable archive fixture, cancel Replace and verify bytes are preserved. Confirm replacement and verify temporary attempts remain and new attempts persist.
4. Enable Show Submitted Trail; inspect successful positions and separate callsign/gap segments. Check physical iPhone scrolling, touch targets, larger text, appearance and VoiceOver.
