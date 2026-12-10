# APRS-IS conversations

After building the Mac Debug target, run:

```sh
SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSISConversationsCheck/run.sh
```

This links the actual production projection/read-marker models and inbox/outbox value types. Cases cover exact local and peer SSID boundaries, mixed incoming/outgoing ordering, authoritative ACK/delivery state, no false unread status from duplicate receptions or delivery updates, identical-timestamp new messages, persistent namespace-scoped read IDs, unread/search filters, recent recipient ordering, corrupt-read-data preservation/reset, and record/byte bounds.

Only isolated in-memory fixture messages and a temporary preferences suite are used. No transport, network, location, Keychain, notification permission, radio or actual send is opened.

For isolated native UI checks and 320-point snapshots, run:

```sh
SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSISConversationsCheck/run-ui.sh
```

This uses a fake verified Internet transport and one explicitly reviewed fixture submission; it cannot reach a server or radio. It renders light/dark and accessibility-sized thread lists and opened conversations, exercises the actual native thread row to mark it read, and renders Receive Only and Passcode Rejected states. The inline message page uses the common Connection → Conversations → Compose → collapsed settings layout and shared Contacts/Quick Message fields. Validation checks preserve alphabetic APRS-IS SSIDs, group/query restrictions, the 67-byte limit and Receive Only gating without creating sends. The frozen common review is rendered at its native Mac width, and closing it must invalidate only that unused review. Browsing does not add sends, write the isolated contacts library or enable automatic acknowledgements. PNGs are written under `.build/aprs-is-conversations-check/`.

Native Reply/Cancel gesture dispatch in the prohibited offscreen host is not asserted; reviewed composer and outbox cancellation remain covered by their controller suites. Physical iPhone Reply/Recent Recipient reveal, gestures, keyboard and VoiceOver require manual device checks.
