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

The detailed build commands are in the [README’s TestFlight section](README.md#testflight-internal-distribution). No public App Store submission was made during this setup.
