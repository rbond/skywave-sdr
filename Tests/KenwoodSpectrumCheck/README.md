# Kenwood Receiver Desk check

After a Debug Mac build, run the check against its object files.

```sh
SKYWAVE_DERIVED_DATA=.build/Studio/derived \
SKYWAVE_CHECK_OUTPUT=.build/Studio/tests/kenwood \
  zsh Tests/KenwoodSpectrumCheck/run.sh
```

The check hosts the production Desk offscreen with a stand-in receiver selector, a simulated USB inventory and audio input, and a simulated Kenwood Bluetooth transport. It uses a temporary home and preferences. Audio playback is disabled.

- During 20 ms receiver updates and repeated Classic/Studio switches, the USB input must remain active on Band A. Audio and FFT publications must continue through silence.
- Packet activity excludes USB, wrong-radio, unknown-radio, expired and future samples when the physical radio is known. Switching layouts and closing the Desk must leave the shared Bluetooth connection intact and issue no extra radio commands.
- Inspect `kenwood-usb-*.png` and `kenwood-aprs-*.png` in the output directory. Each set covers Studio at 1320 × 900 with a right inspector, 900 × 680 with automatic docking, 1100 × 800 with bottom docking, and Classic at 1320 × 940.

The check verifies window bounds. Native controls can render incompletely offscreen. Verify keyboard focus, VoiceOver, audible replay and physical USB/Bluetooth behavior separately.
