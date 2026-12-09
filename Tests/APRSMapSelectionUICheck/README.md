# APRS annotation selection UI regression

After rebuilding the Mac target, run:

```sh
SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSMapSelectionUICheck/run.sh
```

The 19 assertions link the production Mac module and render `APRSMapSelectionButton` in a fixed native window. The harness sends real local mouse events to the rendered icon and callsign-label bounds, checks exactly one selection transition per click, and verifies that the fixture's station-action card appears, collapses on another click, and switches to a different station. Selected/deselected screenshots are saved under `.build/aprs-map-selection-ui-check/`.

An isolated receive store supplies one synthetic packet so the test can verify that selection preserves its history, reception count/time, source and inbox. No MapKit map, Internet connection, location request, radio or transmitter is opened. This checks the shared button, not native map event routing or the seven full screen layouts; offline MapKit repeated-click handling, physical iPhone gestures and VoiceOver need separate validation.
