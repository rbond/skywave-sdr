# Mac RF message review

Run `zsh Tests/APRSMacMessageReviewCheck/run.sh`.

The 28 passing assertions use fake closures and a controlled wall/monotonic clock. Creating or opening a review cannot enqueue or write; its source, station, path, recipient, text, connection and original sender stay frozen. Send consumes the review once. Changed fields/access/source, cancelled reviews, reconnects, clock rollback and sixty-second wall/monotonic expiry prevent stale sends. The existing inbox remains responsible for the real identifier, retries and acknowledgements.

The fixture never starts a transport, writes a message archive, or accesses location, Keychain or the network. Native scrolling, review dismissal, settings disclosure, focus and physical iPhone behavior need UI/device validation.
