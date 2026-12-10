# Automatic APRS-IS beacon sessions

Run `zsh Tests/APRSISAutomaticBeaconCheck/run.sh`. Current result: **70 assertions passed**; log `.build/aprs-is-automatic-check.log`.

The standalone Swift 6 suite uses the production automatic scheduler and APRS-IS session/packet writer with a fake verified TCP transport and device-position provider. It performs no public APRS-IS connections, location requests, Keychain access or RF operations.

Coverage includes explicit review/confirmation, expiry, saved manual-draft migration and draft-only restoration, fixed intervals without catch-up bursts, live GPS accuracy/age/future timestamps and monotonic duplicate-fix expiry, pause/resume with fresh fixes, movement-aware turns, bounded session expiry, station/socket and foreground authorization changes, transient writer blocking, uncertain writes without replay and no fabricated receive counts. Clocks and timer ticks are injected; intervals do not require wall-clock sleeps.

Mac/iOS target builds and native UI checks validate the shared panel separately. Physical-device GPS permissions, touch/VoiceOver, background interruption and real network delivery remain device/service checks. Automatic permission and live GPS fixes are never restored on relaunch.
