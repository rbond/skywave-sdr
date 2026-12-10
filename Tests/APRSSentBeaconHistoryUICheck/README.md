# Native RF sent-beacon history UI

After rebuilding the Mac Debug target, run `SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSSentBeaconHistoryUICheck/run.sh`.

The fixture links production history/store views, uses isolated preferences and typed synthetic beacon records, and leaves the optional trail off. Its 24 passing native assertions check actual grouped scrolling, CSV/TNC2/GPX Save panel filenames/types, cancellation/reopening, and unchanged source records. The Through Mac records initializer is rendered separately, including larger text, and its visible read-only guidance and lack of Clear/Replace controls are checked. Export buttons are located using local Vision text recognition of the rendered view. No public network, radio, location or Keychain access is used, and no exported files are written.

Screenshots live under `.build/aprs-rf-beacon-history-ui/`. The real Mac sheet has a 620-point minimum width; these captures do not establish a native narrow iPhone sheet layout. Check physical iPhone scrolling, larger text, keyboard, touch and VoiceOver separately. Native Save completion/feedback, Clear/Replace gestures and optional trail interaction also remain device checks. The pure `APRSSentBeaconHistoryCheck` covers export contents, archive isolation and explicit clear/reset outcomes without a transport.
