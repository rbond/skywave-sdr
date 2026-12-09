# Downloaded-map UI checks

After rebuilding the Mac app, run `SKYWAVE_DERIVED_DATA=<build-folder> zsh Tests/APRSOfflineUIViewsCheck/run.sh`. The default build folder is `.build/APRSOfflineMaps-Mac`.

The harness links the production Mac module and renders the real download manager with isolated empty, ready and unreadable area stores, plus the shared navigation controls at 320 points in light/dark appearances and a larger accessibility-size environment. It checks that opening/rendering the controls starts no map-provider requests, does not enable offline display and does not modify saved packages. Its fake transport rejects any download request; no radio is connected and no RF is sent.

Snapshots are written to `.build/aprs-offline-ui-check/`. Inspect `navigation-320-plain.png` and `navigation-900-plain.png` for the desktop layout. `navigation-compact-320.png` renders the production compact layout also used on iPhone; `navigation-compact-list-320.png` checks it inside a native List, and `navigation-compact-accessibility-320.png` shows the one-column accessibility layout. The harness measures native fitting height with width constrained to 320 points, independently of the screenshot viewport: three 44-point rows at normal size and five at accessibility size must remain within bounded content heights. The forced screenshot frame and PNG size alone cannot detect a tall empty control row.

These native Mac checks do not establish iPhone gestures, VoiceOver, actual iOS font scaling or List presentation. Those still need physical-iPhone validation. The map-selection preview uses Apple's standard MapKit view; the fake transport assertion concerns the explicit offline tile downloader.
