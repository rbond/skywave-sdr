# APRS History & Export native UI regression

After a Debug Mac build, run:

```sh
SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac Tests/APRSHistoryUIViewsCheck/run.sh
```

The harness links production Mac objects and displays the actual shared history view in the APRS-IS sheet's 660 × 620 viewport. It uses an isolated preferences suite and 120 synthetic received Internet packets, without opening a network connection, radio or installed app.

The 18 assertions cover an overflowing native vertical scroll view, actual scrolling to later packet rows, native mouse-triggered packet and station CSV Save panels, their selected filenames/content types, cancellation, reopening/switching formats, unchanged retained data and disabled export actions for empty history. Top/bottom/after-export/empty screenshots and the test binary are saved in `.build/aprs-history-ui-check/`. The unstyled macOS history Form fails the overflowing-scroll-view assertion before this fix.

No export files are written by this regression. Apple's remote Save panel does not support the test harness changing the selected destination after presentation; actual save completion and snapshot stability while new packets arrive remain manual checks. iPhone target compilation and physical-device Files/export interaction require separate validation.
