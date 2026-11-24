# Skywave Remote: from idea to TestFlight

Completed November 22, 2026. This records the steps we actually took to create the companion app, install it initially, and move it to private TestFlight distribution.

1. **Choose the architecture.** Keep the SDR hardware and signal processing on the Mac; use the iPhone as a Wi-Fi remote for controls, audio, and displays.

2. **Add the iPhone app to the existing project.** Create the `SkywaveRemote` iOS target inside `SkywaveSDR.xcodeproj`, with separate **SkywaveSDR** and **SkywaveRemote** build/run schemes.

3. **Build the connection and first features.** Add Bonjour discovery, encrypted pairing, Keychain storage, radio controls, Mac pins, and streamed receiver audio. Add the Mac’s **Enable iPhone Remote** switch and Local Network permission descriptions.

4. **Test the first version locally.** Compile both apps and run simulated receiver and encrypted connection checks. Configure your Apple Account’s Personal Team in Xcode, enable Developer Mode on the phone, and select the connected iPhone as the run destination.

5. **Complete the first phone installation.** Xcode’s repeated unlock prompt blocked deployment even though compilation succeeded, so we installed the signed build using Apple’s `devicectl` tool. **Build** compiles; **Run** normally builds, installs, and launches.

6. **Pair and verify the companion app.** Run the Mac app, enable iPhone Remote, connect both devices to the same Wi-Fi, and enter the Mac’s pairing key on the phone. Confirm tuning and live audio work.

7. **Join the paid Apple Developer Program.** You enrolled so the phone app could be distributed through TestFlight and used with Developer Mode disabled.

8. **Sign in to the distribution services.** Use your enrolled Apple Account in Xcode and [App Store Connect](https://appstoreconnect.apple.com/). You completed sign-in and two-factor verification; Xcode’s account settings then showed the Developer Team.

9. **Create the App Store Connect record.** Register **Skywave Remote** for iOS, using the existing bundle ID `com.skywave.sdr.remote`, English (U.S.), and SKU `skywave-remote-ios`. Apple assigned [app ID 6838005560](https://appstoreconnect.apple.com/apps/6838005560). The accompanying “Prepare for Submission” page is unused; creating this record did not submit an App Store release.

10. **Prepare the release metadata and icon.** Use the original opaque square Skywave icon, retain Bonjour/Local Network descriptions, declare the system-only encryption exemption in `SkywaveRemoteInfo.plist`, and include release debugging symbols.

11. **Create the private testing group.** Add **Personal Testing** under TestFlight’s internal testing, enable automatic build distribution, and add your own App Store Connect account as the only tester.

12. **Archive the first TestFlight build.** Set version **0.1.0**, build **2**, and create a Release archive for a generic iOS device. Archiving packages the iPhone app for distribution without needing the phone connected.

13. **Export with distribution signing and the internal-only restriction.** Use automatic, cloud-managed Apple Distribution signing. Save the upload settings in [Tools/TestFlight/ExportOptions.plist](Tools/TestFlight/ExportOptions.plist), including `testFlightInternalTestingOnly = true` and the Developer Team ID. This restricts these builds to internal TestFlight testing.

14. **Upload and wait for automated processing.** Upload the archive to App Store Connect, verify its status becomes **Testing**, and confirm the **Personal Testing** group receives it. This internal distribution path does not require human App Review for each update.

15. **Install through TestFlight.** Open Apple’s invitation on your iPhone and install **Skywave Remote** through the TestFlight app. TestFlight can replace the development-installed copy. You can then turn off Developer Mode and restart the phone; the TestFlight version continues to work.

16. **Repeat the release cycle for improvements.** For build **0.1.0 (3)**, fix UI-related audio block drops, add buffering, spectrum, waterfall, and tap-to-tune, then run local regression and layout checks. Archive and upload the higher build number with the same internal-only settings; restart the updated Mac app through Xcode and enable iPhone Remote again. You installed the TestFlight update and confirmed the audio was “smooth as silk.”

For subsequent updates: **make changes → test locally → increment the iOS build number → archive → upload as TestFlight Internal Only → update on the phone**. Update the Mac app too when its server code changes. Each TestFlight build is available for 90 days, so upload a newer build before expiry.

Build **0.1.0 (7)** adds the top-right connection control and Digital tab with FT8, FT4, WSPR, audio spectrum/waterfall, heard stations and grid map. Local checks included real upstream decoder recordings and receiver/APRS isolation. After macOS Keychain approval for signing, the internal-only upload completed and App Store Connect confirmed **Testing** in **Personal Testing** on November 22, 2026. The matching Mac shared decoder service was restarted through Xcode and iPhone Remote enabled. See [IPHONE_DIGITAL.md](IPHONE_DIGITAL.md) for use and validation limits.

Build **0.1.0 (8)** adds background Radio audio: locking the iPhone or switching apps keeps a playing receiver connected, while hidden display subscriptions pause. The signed archive, background-audio plist setting, production-client lifecycle regression, encrypted transport and audio-buffer regressions passed. The internal-only upload succeeded on November 22, 2026; Xcode reported Apple processing the package. Availability in the testing group was not independently confirmed because the browser session was signed out. You subsequently confirmed background playback works on your iPhone. This update works with the existing Mac **0.6.0 (53)** installers.

Build **0.1.0 (9)** adds the custom Radio Live Activity in an embedded WidgetKit extension, with receiver/frequency/mode/Mac status, phone-audio Pause and a tap back to Radio. The iOS build, signed archive/extension checks, production-client/intent lifecycle regression and host card layout checks passed. The internal-only upload succeeded on November 22, 2026; Xcode reported the package processing at Apple. Apple subsequently rejected build 9 during processing with **90626: Invalid Siri Support** because its intent description included “iPhone.” It never became available to testers. Build 10 corrects the generated Siri wording in both app and widget, and hides this session-specific action from Shortcuts. Dynamic Island placement, ActivityKit updates and Pause delivery require a physical-iPhone check after the corrected TestFlight update. No Mac update is needed. See [IPHONE_LIVE_ACTIVITY.md](IPHONE_LIVE_ACTIVITY.md).

Build **0.1.0 (10)** corrected the rejected Siri metadata. The signed app/widget metadata preflight and real-client Pause/lifecycle regression passed; the preflight also rejects the known-bad build 9 archive. The internal-only upload succeeded, and App Store Connect subsequently confirmed **Complete** and **Testing** in **Personal Testing** on November 22, 2026. [Build 10](https://appstoreconnect.apple.com/teams/69a6de8d-6085-47e3-e053-5b8c7c11a4d1/apps/6838005560/testflight/ios/46ad5988-cb21-4d1c-aba5-372f58b80575) is the first distributed Live Activity build; build 9 is unavailable. No Mac update is required. On-phone Dynamic Island/Lock Screen/Pause verification remains pending.

Build **0.1.0 (11)** adds MHz/GHz units to the compact frequency with a one-line layout when it fits and a stacked unit for longer numbers. Host compact layout checks at 28/52.33/62.33 points, the signed archive, app/widget metadata preflight and the internal-only upload passed. App Store Connect confirmed **Complete** and **Testing** in **Personal Testing** on November 22, 2026 ([build 11](https://appstoreconnect.apple.com/teams/69a6de8d-6085-47e3-e053-5b8c7c11a4d1/apps/6838005560/testflight/ios/486e7ffc-2c23-423d-8ef2-8e977a35cb79)). The owner confirmed the compact frequency-unit layout looks correct on the iPhone. No Mac update is required.

Build **0.1.0 (12)** includes the Kenwood A/B status and verified APRS/KISS context, selectable listening bands with Start Current Tuning/Start & Tune, and independent receiver handling. The signed app/widget archive, packaged Siri/Live Activity metadata, remote protocol/TLS/audio and real-client lifecycle checks passed. The internal-only upload succeeded on November 23, 2026, and App Store Connect confirmed **Testing** in **Personal Testing**. The build is available to install through TestFlight. Use the matching current Mac app. Physical iPhone UI/audio and radio restoration remain owner checks; simultaneous Kenwood packet/audio (Priority 5) is deferred.

Build **0.1.0 (13)** adds compatible/total/hidden pin counts in iPhone Radio while retaining compatible pins only. The matching Mac fix adds a global iPhone-owned Kenwood activity row with verified band/frequency/mode and Stop/restoration status, visible while either SDR is selected. Mac/iOS builds, production routing/ownership/restore and pin-filter tests, actual activity renders, remote protocol/TLS/audio and client lifecycle checks passed, including legacy status without optional filter metadata. The signed app/widget metadata preflight passed. The internal-only upload succeeded on November 23, 2026, and App Store Connect confirmed **Complete** and **Testing** in **Personal Testing**. Install the matching Mac update before retesting; physical iPhone validation remains an owner check.

Build **0.1.0 (14)** adds the separate Kenwood D-STAR listening source, shared live USB speaker audio, sample-status labels and D-STAR Live Activity presentation. Phone audio on/off and device volume are supported; tuning and replay stay on the Mac/handheld. The signed app/widget archive, packaged Siri/Live Activity metadata and signature checks passed, following the production capture/router, client lifecycle, TLS/PCM and data/receive-control regressions. The TestFlight Internal Only upload succeeded on November 24, 2026, and Xcode reported Apple processing the package. Personal Testing availability has not yet been independently verified because the Safari App Store Connect session expired; sign-in was requested. The running Mac development binary was confirmed to include the matching D-STAR capability. Physical phone/on-air voice validation remains pending.

The detailed build commands are in the [README’s TestFlight section](README.md#testflight-internal-distribution). No public App Store submission was made during this setup.
