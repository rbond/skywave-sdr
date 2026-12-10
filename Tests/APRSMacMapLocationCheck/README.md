# Mac APRS map location checks

Run `zsh Tests/APRSMacMapLocationCheck/run.sh` with Xcode installed. The Swift 6 harness compiles the production map-location model and existing position provider interfaces against injected fake providers and clocks. It performs no real location request, radio operation, APRS connection or transmission.

The 33 assertions cover no observation on construction, explicit one-shot acquisition, stopping before the center callback, coarse-location acceptance for map browsing, independent map windows, wall-clock and monotonic cache expiry, old fix replay, cancelled/replaced/late callbacks, provider failure, denied permission, retry, timeout and model release.

The new model is macOS-only because the requested controls are for the Mac APRS maps. It shares the existing device-position interface without changing beacon, feed, remote command or iPhone behavior. SDK builds and native control tests are separate. Actual macOS Location Services permissions and physical-device behavior remain manual checks.
