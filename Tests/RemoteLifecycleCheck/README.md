# iPhone lifecycle regression

Run `Tests/RemoteLifecycleCheck/run.sh` from the project with Xcode installed.

The check compiles the production `RemoteClient`, shared protocol/TLS transport,
and display models against a temporary Bonjour-advertised encrypted test Mac.
UIKit device naming, AVAudioSession, actual audio output and ActivityKit presentation are substituted
with the explicit host stubs. Bonjour discovery is real; the test resolves that
unique service to the listener's loopback port for data transport, avoiding LAN
firewall/mDNS dependencies. It does not open a receiver or change system audio.
A unique pairing account is removed from Keychain at the end.

It checks that a playing client survives background/foreground transitions for
longer than the heartbeat timeout without receiver Stop, selection changes,
audio unsubscribe, or reconnect; hidden display subscriptions pause and resume.
Silent background sessions release their connection and use the saved key on
foreground return. Background network loss and explicit Disconnect are covered.

The iOS archive must also contain `audio` in `UIBackgroundModes` (direct APRS also declares `bluetooth-central`). A real iPhone
running the TestFlight update is required to verify locked-screen playback and
iOS audio interruptions; a macOS host cannot simulate iOS background scheduling.

Live Activity checks use the real AudioPlaybackIntent and production client to
verify current frequency, opt-out without stopping audio, per-session Pause identity
and absence of a shared receiver Stop command. ActivityKit rendering/authorization
requires the signed iOS app and extension on a physical iPhone.

D-STAR checks advertise the optional audio capability and feed waiting/listening,
replacement-session and failed statuses through the production client. They
verify PCM playback, Live Activity labels without a fabricated MHz value,
rejection of phone tune/band/start/receiver-Stop commands, and automatic pause
on failure or session replacement until a fresh explicit Listen. Legacy status
without the optional D-STAR field remains supported. These checks do not prove
physical TH-D74 voice decoding, the Mac server's full end-to-end hardware path,
or actual iOS audio/ActivityKit presentation.
