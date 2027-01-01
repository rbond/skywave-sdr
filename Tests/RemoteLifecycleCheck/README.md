# iPhone lifecycle regression

Run `Tests/RemoteLifecycleCheck/run.sh` from the project with Xcode installed.

The check compiles the production `RemoteClient`, shared protocol/TLS transport,
and display models against a temporary Bonjour-advertised encrypted test Mac.
UIKit device naming, AVAudioSession, actual audio output and ActivityKit presentation are substituted
with the explicit host stubs. Bonjour discovery is real; the test resolves that
unique service to the listener's loopback port for data transport, avoiding LAN
firewall/mDNS dependencies. It does not open a receiver or change system audio.
A unique pairing account is removed from Keychain at the end.
Set `SKYWAVE_LIFECYCLE_MEMORY_PAIRING=1` for isolated runs without Keychain access.

The Live layout check hands the same spectrum stream from the Radio preview
to the full Spectrum view. It verifies that history survives the switch, no
duplicate watch or tuning command is sent, and hiding both views clears the plot.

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


The final Radtel scenarios negotiate `radtel-aprs-relay-v1` over production TLS, verify old Mac command suppression, receive the bounded relay context/summary, exercise production phone message/beacon review commands, reject duplicate confirmations and invalidate reviews when the radio context changes even at the same revision. Leaving Through Mac clears reviews; the phone cannot start/stop or enable the Mac Radtel session. The Mac packet writer and ownership behavior are checked separately by RadtelAPRSCheck. Native phone menus, keyboard/accessibility and physical radio links are outside this loopback check.


`aprs-source-choice-v1` scenarios exercise the real phone client selecting stopped Kenwood and Radtel, dropping an in-flight snapshot from the previous choice, persisting/reapplying its source after reconnect, and withholding new commands from older servers. Source selection must emit no tune, Stop, Start-service or RF command. Test preferences are isolated from the user's saved choice.

`aprs-is-view-v1` is negotiated separately before sending the new Internet source or accepting an APRS-IS origin. The client receives the Mac-owned, receive-only feed summary and packet provenance; all radio service, beacon and message command methods remain silent while Internet is selected. A saved Internet choice on an older Mac stays unavailable without sending an unknown enum or relabeling that Mac's radio snapshot. The user can explicitly return to the legacy radio view, including on a Mac without source-choice support. Queued snapshots from the previous source stay rejected. No direct phone Internet connection or Mac feed Start/Stop command is added.


Radtel service-control scenarios negotiate `radtel-aprs-control-v1`, relay bounded endpoint/readiness metadata, withhold unconfirmed Start, send confirmed receive-only Start and Stop, match asynchronous service results, and withhold new commands when an old Mac lacks that capability. The Mac's actual endpoint ownership/no-write behavior is checked by RadtelAPRSCheck.

Kenwood Through Mac messages negotiate `kenwood-aprs-messages-v1` independently of the Radtel capability. Checks exercise typed review/send/results/cancel, single-use confirmation, changed contexts and suppression of unsupported commands on older Macs. Production Mac inbox/transport checks live in `Tests/KenwoodRemoteMessagesCheck`.

Song Identification scenarios negotiate `song-identification-v1` with receiver
selection, suppress commands to older Macs, and exercise watch/identify/cancel
tokens, wrong-receiver and stale-result rejection, optional details, malformed
state bounds, and recognition/details timeouts. Dismissing the sheet or moving
to the background must preserve an active Live Audio subscription. The Mac
service and actual receiver routing have separate checks in
`Tests/RemoteSongServiceCheck` and `Tests/RemoteSongRoutingCheck`. Physical iPhone
rendering, signed Shazam access and live music matching remain device checks.
