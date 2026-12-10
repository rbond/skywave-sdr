# RF sent beacon history

Run `zsh Tests/APRSSentBeaconHistoryCheck/run.sh`.

The focused suite passed 33 assertions and uses typed synthetic packets and isolated preferences. It checks exact public coordinate encoding, callsign/SSID/path, frozen source owners and routes, host handoff versus cancellation/uncertainty, crash recovery without replay, separate archives, retention by count and encoded byte size, unreadable archive preservation and explicit recovery, and CSV/TNC2/GPX output. It never starts a transport, location provider, Keychain access or network connection.

Real authoritative writer lifecycle checks live with the existing USB, BBLink and Radtel test suites. Native Save completion, Clear/Replace gestures, optional map interaction, physical iPhone touch and accessibility need device validation.
