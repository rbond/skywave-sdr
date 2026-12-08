# APRS-IS watchlists and live feed service checks

Build the current Mac Debug module, then run `SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSISActivityCheck/run.sh`.

December 8, 2026 validation passed **76 production activity assertions**, **57 preset assertions**, **36 phone overlay isolation assertions** and **39 direct-phone lifecycle assertions**. Logs: `.build/aprs-is-watch-live-services.log`, `.build/aprs-is-watch-live-presets.log`, `.build/aprs-is-watch-live-overlay.log` and `.build/aprs-is-watch-live-phone.log`. Both app SDK builds passed during the same feature integration.

The harness links the production Mac service and compiles the exact phone service against the same shared types. Both use fake Internet transports, isolated preferences, injected clocks and fake notification permission/delivery. It verifies draft-only editing/preset loads/watch inclusion, canonical source unions and overflow atomicity, fixed login/server identity during Apply, no-op filtering, one-socket live changes, queued filter serialization, failed-write/backoff recovery, last-requested reconnect intent, preserved history/counters, Internet-only live sightings, duplicate alerts, RF isolation, no stale/history replay, and foreground-only phone policy. Outbound traffic remains limited to receive-only login and filter controls.

Related tests: `Tests/APRSISWatchlistCheck` covers archive/notification/quiet-time boundaries; `Tests/APRSISFeedPresetCheck` retains persistence and preset isolation coverage; `Tests/PhoneAPRSISCheck` retains direct-phone lifecycle and radio-isolation coverage. No public APRS connection, physical radio or actual system notification is used. Native iPhone notification presentation, permissions and OS suspension remain device checks.
