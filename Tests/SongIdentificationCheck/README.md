# Song identification coordinator checks

Run from the repository root:

```sh
sh Tests/SongIdentificationCheck/run.sh
```

This harness compiles the production `SongIdentificationStore` and shared Codable
models with small injected receiver/provider substitutes. It opens no radio,
does not access Keychain, and makes no Shazam or OpenAI network request.

The checks exercise:

- Explicit capture, routing only PCM from the selected tune/program, and tap
  detachment on cancellation, source closure, service error, no-match or timeout.
- A provider callback that arrives after retuning but before the periodic source
  monitor runs, plus same-frequency generation, engine and physical-receiver
  changes that could otherwise display the wrong song.
- Shared Mac/phone capture on the same receiver, independent receivers,
  cancellation isolation, and rejection of excess queries without disturbing
  the admitted requests.
- Recognition with no OpenAI key, without making a details request or discarding
  the Shazam match.
- Out-of-order details replies from a cancelled song request, preserving the
  newer song and summary even when the old operation ignores cancellation.
- Codable round trips of receiver context, catalog fields, optional artwork and
  URLs, request identity and timestamp for the Remote boundary.

These are coordinator regression checks, not a service or hardware qualification.
The separate [provider checks](../SongProviderCheck/README.md) exercise the
production HTTP request/response path with intercepted URLSession traffic and
the Shazam adapter's invalid-audio/cancellation handling without catalog calls.
The [native audio checks](../SongAudioCheck/README.md) feed generated FM/AM I/Q
through the built app's real DSP to check muted capture, filters and remote audio.
Signed Shazam catalog matching, actual SDR PCM quality and continuity, audio/mute
and remote-relay coexistence, Keychain access, live OpenAI access and visual
layout need their separate integration/device checks. The phone sheet and its
negotiated wire capability are covered by the remote lifecycle checks; real
phone rendering, audio interruptions and live service matching need a device.

The [Mac relay checks](../RemoteSongServiceCheck/README.md) cover per-phone
ownership, pacing and sleep, and the [production router checks](../RemoteSongRoutingCheck/README.md)
verify that the selected phone SDR stays independent of Receiver Desk without
changing any receiver assignment or tuning.
