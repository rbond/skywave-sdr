# Song provider checks

Run `zsh Tests/SongProviderCheck/run.sh` on macOS with Xcode installed.

The check compiles the production shared song models, ShazamKit adapter, OpenAI
client, and key validation. An intercepted URLSession exercises the actual
Responses request and decoder without internet traffic, API credits, or a real
key. It checks title/artist-only input, `store: false`, bounded text generation,
nested output parsing, explicit connection testing, sanitized HTTP errors,
no application retries, invalid/oversized responses, and invalid key rejection.
It also verifies model Codable round trips and cancellation/invalid-PCM handling
in the production Shazam adapter without issuing a catalog match.

This does not read or modify Keychain. Signed Shazam catalog access, real music
matching, network failure behavior on a device, and an authorized OpenAI request
still require explicit manual verification.
