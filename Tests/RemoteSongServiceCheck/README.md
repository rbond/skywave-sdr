# Mac song-identification relay checks

Run `sh Tests/RemoteSongServiceCheck/run.sh` with Xcode installed.

The harness compiles the production Mac relay service, song coordinator, shared
wire models and audio broker with injected receiver/provider substitutes. It
uses no real radio, system audio, Keychain, Shazam catalog, OpenAI or network.

It verifies selected-phone-receiver routing independently of Receiver Desk,
per-owner cancellation and stale request-token suppression, duplicate request
suppression, retuning before polling, sleep invalidation without auto-restart,
optional details and ignored out-of-order replies, pacing that survives sheet
replacement, and malformed/unsupported requests that never start recognition.

The server separately negotiates `song-identification-v1` and sends this state
only to capable watching peers. End-to-end TLS/client negotiation is covered by
the remote lifecycle checks. Actual iPhone sheet rendering, signed service
access and live music accuracy still require a signed Mac and phone/device test.
