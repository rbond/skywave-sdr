# RF conversations

After building the Mac Debug target, run:

```sh
zsh Tests/APRSRadioConversationsCheck/run.sh
```

The checker links production models. It covers exact local/peer SSIDs, radio/source boundaries, stable known and unknown-radio read keys across offline/reconnect identity discovery, mixed incoming/outgoing records, queued versus acknowledged delivery and original/ACK provenance, unread persistence, duplicate reception and equal timestamps, search/recents, groups and overheard traffic separation, and corrupt/bounded read-marker archives. It uses isolated fixture values and temporary preferences. No network, radios, location, notifications, Keychain or actual sends are opened.

For native 320-point snapshots and production per-inbox read-key checks:

```sh
zsh Tests/APRSRadioConversationsCheck/run-ui.sh
```

This renders light/dark/accessibility-sized lists and selected threads, Receive Only and unset-station states. Fixture records include a queued first write with zero attempts; browsing must not call composer/cancel closures or enable ACKs. PNGs are written under `.build/aprs-radio-conversations-check/`.

The offscreen native host does not replace physical iPhone keyboard, gesture and VoiceOver checks. Existing radio review, ACK, retry and cancellation suites cover the retained send engines; public RF transmissions are never part of these tests.
