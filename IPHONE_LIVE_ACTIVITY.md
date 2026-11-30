# Radio Live Activity

Skywave Remote **0.1.0 (10)** adds a custom iPhone Live Activity. It is an iOS-only
feature and works with both existing Mac **0.6.0 (53)** installers. No Mac server,
remote message, receiver routing, or third-party package changes are required.

## Use

1. Update Skywave Remote through the existing internal TestFlight group.
2. Connect to a Mac, select/start a receiver in **Radio**, and enable **Live Audio**.
3. Leave the app or lock the phone. On supported iPhones, the Dynamic Island shows
   a radio symbol and compact frequency. Touch and hold for the receiver, full
   frequency, mode, Mac name, and **Pause**. The Lock Screen shows the same card.
4. Tap the card to return to **Radio**. **Pause** turns off this phone's Live Audio;
   it never sends the shared receiver's Stop command. The existing last-listener
   cleanup still releases a phone-only receiver if the app disconnects afterward.
5. To opt out, open the top-right connection button and turn off
   **Show Radio Live Activity**. Audio continues. If iOS blocks activities, allow
   Live Activities for Skywave Remote in iPhone Settings.

## Lifecycle and limits

The card starts with live Radio audio while the app is in the foreground. It
updates from the frequency/mode already reported by the Mac. It ends immediately
when Live Audio stops, the receiver becomes unavailable, or the phone disconnects.
An interrupted/killed app may be unable to end a card immediately: after 45 seconds
without a refresh it displays **OUTDATED** instead of claiming to be live. Unchanged
status is refreshed at most every 15 seconds; real tuning/status changes update
without that delay. Audio framing and rendering stay on their existing worker.

Dismissing the card does not stop playback. It stays dismissed for that listening
session; restart Live Audio or turn the in-app Live Activity option off and on
while foregrounded to request another card. Apple's activity-duration limit also
applies (up to eight hours); ending the card does not end audio. A stale Pause
button cannot pause a newer listening session. On cold launch, orphaned cards
are retired. No push server, app group, GPS polling or extra network subscription
is added. The card includes no pairing key, IP address, APRS message or location.

This first version follows **Radio audio**. APRS and Digital remain in their app
tabs; their existing background/disconnection behavior is unchanged. A Live
Activity does not grant background runtime for those services. iOS controls the
island's placement and may prioritize another activity. Devices without Dynamic
Island can still display the Lock Screen activity.

## Implementation and verification

- `LiveActivityShared`: bounded Codable presentation state, ActivityKit attributes,
  and an AudioPlaybackIntent that executes in the app process.
- `SkywaveLiveActivity`: WidgetKit extension with compact, minimal, expanded, and
  Lock Screen layouts. Embedded only in the iPhone app.
- `SkywaveRemote/RemoteLiveActivity.swift`: serial ActivityKit writes, coalescing,
  expiry, authorization, dismissal, cleanup and per-session identity.
- `Tests/RemoteLifecycleCheck/run.sh`: production client/transport and real Pause
  intent with a host ActivityKit stand-in; checks unchanged background stream,
  correct frequency, opt-out, stale-intent rejection and absence of receiver Stop.
- `Tests/LiveActivityCheck/run.sh`: actual card views rendered on macOS at 320/430
  points, including stale and long-text states; Codable bounds and frequency labels.

The iOS app and embedded extension compile for a generic iOS device. Host renders
are layout previews, not iPhone screenshots. ActivityKit creation, background
refresh cadence, dismissal, Dynamic Island placement and authenticated Pause
interaction still require a physical-iPhone TestFlight check. No simulator runtime
was downloaded. The user's build 8 background-audio test was confirmed working.

Apple references: [Live Activities](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities),
[interactive activities](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities).

## TestFlight processing correction

Apple rejected build 9 during processing with **90626: Invalid Siri Support**
because its intent description included the prohibited platform name “iPhone.”
Build 10 uses platform-neutral intent metadata and hides the session-specific
action from Shortcuts discovery. The visible card still explains that Pause
affects phone audio. `Tests/LiveActivityCheck/verify-archive.py` checks the generated
metadata in both the host app and widget, alongside their version and capability
settings; it rejects the failed build 9 archive. Upload success alone is not proof
of TestFlight availability: verify Apple processing and the internal group too.

App Store Connect confirmed build **0.1.0 (10)** **Complete** and **Testing** in
**Personal Testing** on November 22, 2026. This is the first available Live Activity
build; build 9 failed processing and was never distributed.

## Compact frequency units — build 11

Build **0.1.0 (11)** labels the compact frequency with **MHz**, such as
**94.9 MHz**. Above 1 GHz it uses **GHz**. The unit sits beside the digits when
there is room and underneath longer numbers in a narrower island. A radio icon
is the fallback when iOS constrains the region too much for a readable number.
The expanded/Lock Screen full-precision MHz readout is unchanged. Production
compact views were host-rendered at 28, 52.33 and 62.33 points; the owner subsequently confirmed the unit layout looks correct on the iPhone.

App Store Connect confirmed build **0.1.0 (11)** **Complete** and **Testing** in
**Personal Testing** on November 22, 2026. The owner confirmed the build 10 Live
Activity appears and confirmed the build 11 frequency-unit layout looks correct on the phone.

## Direct APRS activity · build 24

Direct B.B. Link APRS now has its own teal/mint radar card, with real retained-station and decoded-packet counts, the last-heard source callsign and packet age. It starts from an established adapter connection in the foreground, labels unconfirmed radio status as Checking, and continues updating from received Bluetooth events in the background. Compact Dynamic Island shows APRS and station count; tap opens `skywave-remote://aprs`. The existing Radio audio activity and Pause action remain independent.

The direct APRS page has **Show APRS Live Activity** on by default. Opt-out, authorization refusal or dismissal does not stop reception. Counters are bounded, updates coalesce packet bursts, and a five-minute-old snapshot is marked **LAST STATUS**. Packet messages, positions, digipeater paths and keys are excluded. Build 24 omits frequency/band; build 25 adds verified historical reads as described below. Process termination is not restored in this version. No Mac update is needed.

Run `zsh Tests/APRSActivityCheck/run.sh` for actual SwiftUI card/compact renders hosted on macOS, and `zsh Tests/BBLinkCheck/run.sh` for background packet/lifecycle checks. TestFlight device checks remain necessary for actual system layout, ActivityKit authorization, locking/switching apps, quiet reception and counts after returning. The Mac-rendered sample data is not evidence of RF reception or a system Dynamic Island screenshot.

## Verified APRS tuning · build 25

Packet Setup adds optional verified tuning to the separate APRS activity. After a successful TH-D74 settings read or reviewed preset apply, the Lock Screen and expanded Dynamic Island show **Last read · A/B · frequency MHz · 1200/9600 bps**, with the read age. Compact presentation favors the exact last-read frequency and MHz unit, falling back to the band in narrow regions. Before any successful read, it retains the station-count presentation. During command setup, the activity says **SETUP** and hides old tuning.

These are historical reads on the current connection; the radio is not polled for tuning while receiving packets. Reconnect clears tuning, and successful retuning resets current-connection counters while the saved station/packet archive is retained. No position, message body or pairing credentials are added. Optional display fields preserve the existing Radio activity. Production-view Mac renders cover verified tuning, maximum precision and setup state; actual ActivityKit presentation and Bluetooth command compatibility remain physical iPhone checks.
