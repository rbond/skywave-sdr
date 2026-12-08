# Downloaded-map UI checks

After rebuilding the Mac app, run `SKYWAVE_DERIVED_DATA=<build-folder> zsh Tests/APRSOfflineUIViewsCheck/run.sh`. The default build folder is `.build/APRSOfflineMaps-Mac`.

The harness links the production Mac module and renders the real download manager with isolated empty, ready and unreadable area stores, plus the shared navigation controls at 320 points in light/dark appearances and a larger accessibility-size environment. It checks that opening/rendering the controls starts no map-provider requests, does not enable offline display and does not modify saved packages. Its fake transport rejects any download request; no radio is connected and no RF is sent.

Snapshots are written to `.build/aprs-offline-ui-check/`. These native Mac checks do not establish iPhone gestures, VoiceOver, Dynamic Type presentation or OS lifecycle behavior. The map-selection preview uses Apple's standard MapKit view; the fake transport assertion concerns the explicit offline tile downloader.
