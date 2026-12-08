# Map feed drafts and Internet notification routing

Run `zsh Tests/APRSISMapFeedCheck/run.sh`. It compiles the production viewport-to-subscription helper, callsign validation and notification-route model using Swift 6 and native MapKit. No network, GPS, radio or notification service is used.

Checks cover a known equatorial covering radius, both sides of the date line, full-longitude polar bands, the pole, tiny regions, malformed/oversized areas, preserving exact source subscriptions, replacing an invalid old draft area, callsign limits/injection, and alphanumeric-SSID notification routes. UI actions only stage these subscriptions; production service tests separately verify explicit Apply Feed and source isolation.

December 8, 2026: **30 assertions passed**, logged in `.build/aprs-is-map-feed-check.log`. Final Mac and iOS Simulator SDK app/widget builds passed (`.build/aprs-is-activity-{mac,ios}.log`). Notification taps are wired through a dedicated Internet route; the main iPhone Internet page is its sole consumer, while radio-map management sheets leave it pending for that page. Native iPhone routing/touch/notification delivery still need device testing; no Simulator runtime is installed.
