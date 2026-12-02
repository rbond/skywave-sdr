# Read-only Radtel hardware acceptance

Build Debug macOS into `.build/Xcode`, then run `zsh Tests/FerriteHardwareCheck/run.sh` with the owner's authorization and radio attached by its programming cable. `--usb-only` skips BLE. Close Ferrite Console/other clients and enable Ferrite Bluetooth for the full check.

The harness links the actual app objects and uses the production USB/BLE transports, parser, physical registry, sessions and diagnostics with isolated preferences. It expects one CH340 cable and one BLE serial candidate; it refuses ambiguous discovery. It sends only HELLO, INFO and STATE, never terminal, configuration, beacon, packet or PTT commands. Bluetooth authentication requiring a PIN is reported as unverified rather than guessed.

Checks repeated identity/state reads, support-report privacy, USB+BLE association into one physical radio, and live BLE updates after USB Stop. Both sessions close at the end. No stock adapter debug/TRACE mode is involved. Desk render artifacts at compact/wide sizes and diagnostic output stay under `.build/ferrite-foundation`; the installed app/preferences are not replaced.

November 30, 2026: Ferrite v0.9.8 on the owner's RT-950 Pro passed production USB and native Mac BLE reads, matching 96-bit identities, simultaneous read-only sessions, isolated USB Stop with continued BLE updates and final closure. A/B/C reported 145.470000 / 443.475000 / 144.390000 MHz. No RF or configuration writes were sent. Physical iPhone BLE, unplugged connector recovery, Mac sleep/wake and multiple actual same-model radios remain hardware checks; simulated acceptance covers timeout/identity changes and multi-endpoint isolation.
