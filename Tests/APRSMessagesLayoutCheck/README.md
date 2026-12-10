# Shared Messages layout

After the Mac Debug build, run `SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSMessagesLayoutCheck/run.sh`.

The native fixture renders the actual Mac USB, Kenwood Bluetooth, Radtel and APRS-IS adapters. OCR verifies the common Connection and station → Conversations → Compose → Connection-specific settings order, a Review action on the draft page and no direct Send. It also renders narrow/accessibility and receive-only states and the shared ready/expired review pages, asserting no send or ACK permission side effects. Fixtures use isolated preferences and fake transports; no radio, network, location or Keychain is used. Screenshots go under `.build/aprs-messages-layout-check/`.

This checks native Mac/shared presentation. Source-specific model/transport suites cover single-use review and route/permission/retry behavior. Physical iPhone layout, keyboard, VoiceOver and actual review/send gestures require device checks.
