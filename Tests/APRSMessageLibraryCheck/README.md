# APRS Contacts and Quick Messages checks

Run from the repository root:

```sh
zsh Tests/APRSMessageLibraryCheck/run.sh
```

The Swift 6 check runs 102 assertions against the shared production library/message models. It covers canonical exact callsign/SSID handling, favorites/search, duplicate/group exclusions, label and outgoing text validation, edits/deletions, stable IDs, persistence, empty saved template lists, entry limits, frozen drafts and protection of malformed/oversized/future/wrong-type archives until an explicit reset. Radio settings and station/inbox preferences are independent. No radio or system Contacts access.

After building the Mac Debug target with `.build/DerivedData`:

```sh
zsh Tests/APRSMessageLibraryCheck/run-native.sh
zsh Tests/APRSLocalToolsCheck/run.sh
zsh Tests/KenwoodBluetoothMacCheck/run.sh
zsh Tests/APRSDirectFeaturesCheck/run.sh
zsh Tests/KenwoodPacketCheck/run.sh
```

The native check links the actual app module and injects isolated preferences and a simulated Kenwood transport. Its 17 assertions cover a received-message/Reply fixture and nine Mac renders (manager tabs, new/edit contact and template editors, Bluetooth messages and compose/receive-only helpers), unchanged window dimensions, zero radio commands/data from browsing or CRUD with transmit enabled, frozen recipient/body after library edits, and one explicit existing-sender submission with exact decoded KISS/AX.25 fields. It then stops and verifies no additional data packets. This directly submits to the simulated sender; it does not click through or establish SwiftUI review interaction behavior. PNGs are in `.build/message-library-check/`. Native controls/toolbars may appear blank in offscreen captures, so these are layout evidence rather than complete visual/interaction validation.

Related regressions pass: 52 local USB/RTL-SDR/SDRplay assertions with library injection into USB and receive-only SDR message views, 53 Bluetooth/Receiver Desk layout assertions, 33 shared direct-feature assertions, and the existing USB packet/control/ACK/beacon checks. Mac and iOS Simulator builds pass. No physical radio, RF or OS Contacts permission is involved.

Manual checks remain: choose a contact and quick message from both menu shortcuts and the searchable manager; keep/replace/cancel an existing draft; add/edit/delete and dismiss/cancel editors; verify callsign/SSID and body in Bluetooth review; change station/session during review; verify USB explicit Send and receive-only SDR filtering; verify keyboard, VoiceOver, Dynamic Type and native navigation on iPhone. Through Mac library management stays local to the phone and provides no send action. Device synchronization is outside this feature. No TestFlight upload or new installer is produced by these checks.

The Reply navigation fix adds explicit composer scrolling and message-field focus to the shared B.B. Link/native Mac Bluetooth and iPhone Radtel forms, even when the recipient is already selected. Both app SDK builds and the 102 model/17 native checks pass. Actual iPhone tapping, keyboard positioning and VoiceOver remain device checks; TestFlight build 36 predates this change.
