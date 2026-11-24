# RTL receiver shutdown

The Xcode capture in `.build/iphone-stop-crash-lldb.txt` showed an aborted IOKit
completion in `darwin_async_io_callback`, with a null transfer-private pointer,
while the RTL read thread had returned and was stopping audio. The driver must
retain every submitted transfer until its callback has run. Neither a previous
transfer status nor `LIBUSB_ERROR_NOT_FOUND` from cancellation proves that the
callback has completed.

`Tools/build_rtl_runtime.sh` verifies and extracts upstream rtl-sdr 2.0.3, applies
`Tools/patches/librtlsdr-2.0.3-drain-transfers.patch`, and rebuilds the bundled Mac
driver. It does not install software or change Homebrew. Ad-hoc library signing
uses no signing identity/keychain. `Tools/prepare_receiver_runtime.sh` also uses
this build, so runtime refresh cannot silently discard the fix.

Run:

```sh
sh Tools/build_rtl_runtime.sh
sh Tests/RTLShutdownCheck/run.sh
```

The test compiles the actual patched driver source with a simulated USB backend
and Address/Undefined Behavior Sanitizers. It delays cancellation callbacks,
simulates Darwin cancelling an entire endpoint while subsequent cancellations
report NOT_FOUND, delivers a late successful completion, and exercises unplug,
event-handler errors, initial submission failures, resubmission failures and
repeated Stop. It rejects any transfer freed before its callback or resubmitted
after Stop. The original 2.0.3 source fails the same test by freeing a pending
transfer at event 35; the patched source passes 600 shutdowns.

Physical Mac/iPhone retest, using the rebuilt Mac and current iPhone build 13:

1. Start RTL-SDR on 94.9 MHz in Receiver Desk; start Digital Modes on SDRplay.
2. Join from iPhone. Select RTL-SDR in Radio and start Live Audio.
3. Tap **Stop Selected Receiver**. The Mac should respond, RTL should stop, and
   SDRplay should continue with its activity row intact.
4. Restart RTL from iPhone and repeat Stop five times, including once with Live
   Audio off. Repeated Stop must remain harmless.
5. Stop Digital Modes, select SDRplay in iPhone Radio, start it and stop it.
   Confirm independent RTL playback remains running during this case.

The native driver change is Mac-only. The phone Stop command and shared models
are unchanged, and existing TestFlight build 13 remains compatible. These
simulations do not replace the physical-radio retest.
