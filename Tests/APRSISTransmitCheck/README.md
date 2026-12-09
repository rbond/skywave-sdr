# Typed APRS-IS packet transmission

Run `zsh Tests/APRSISTransmitCheck/run.sh` from the repository root. The **80 Swift 6 assertions** compile production Internet packet builders, configuration, session and transport, plus the existing RF packet builder for comparison. Fake transports and an injected monotonic packet clock cover:

- Exact TNC2 beacon/message/ACK bytes with fixed `TCPIP*`, complete primary/alternate/overlay symbols, coordinate rounding, ASCII/comment/message/identifier bounds and command-injection refusal.
- Separate Internet callsign/SSID validation and unchanged numeric-SSID RF/KISS encoding.
- Receive-only/rejected-login refusal, current verified socket context, source mismatch, expired/stale reviews and no reconnect replay.
- Waiting for both server verification and login-write completion, then serializing pending filter changes with packets.
- Cancellation and Stop settling every waiter, with unsubmitted cancellation distinct from in-flight submission uncertainty and late callbacks unable to settle twice.
- Expiry cleanup behind stalled login/filter/packet callbacks; monotonic packet pacing; bounded pending queue.

Run `zsh Tests/APRSISTransmitCheck/run-loopback.sh` for **22 additional native Network.framework assertions**. The test binds only an ephemeral `127.0.0.1` listener and has a ten-second total deadline. It captures independent exact TCP bytes for login, full-symbol beacon, message, filter and ACK; checks actual native packet pacing; expires a packet waiting in the native paced queue; tests native queue bounds, cancellation classifications and exactly-once results. A completion-delivery seam holds real native callbacks to verify independent queued expiry behind stalled controls, uncertain active expiry while preserving the serial slot, and an awaited session send settling without a callback. The seam does not replace the TCP stream and production completion delivery remains immediate. A restricted runner may need local socket permission.

These checks use dummy credentials and route test APRS content only to a localhost fixture. They contact no public APRS server, radio, IGate or location service. They do not establish recipient delivery, real-server passcode acceptance, actual RF gating, iPhone background behavior or native UI/VoiceOver interaction. App service/controller tests separately cover user review, fresh positions, foreground permissions, inbox/ACK ownership and outgoing message delivery states. Automatic beaconing is outside this feature.
