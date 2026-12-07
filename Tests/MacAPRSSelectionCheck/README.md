# Grouped Mac APRS source selection

Run `zsh Tests/MacAPRSSelectionCheck/run.sh`. The 42 assertions compile the production Mac navigation model with the unchanged shared APRS input identifiers. Checks use isolated UserDefaults only; they never discover, connect, configure, or transmit on a radio.

Coverage includes old USB KISS/text/Bluetooth selections, generic-TNC classification, disconnected saved ports, retained transport-specific station/baud settings, remembered USB text mode, Receiver Desk connection independence, Receiver Setup’s inspected port, active USB/Bluetooth owner precedence, and unchanged transmit consent when opening an active session. A generic TNC cannot be replaced by a Kenwood shortcut. Switching a stopped connection requires fresh transmit consent even when both choices use the same KISS framing identifier.

Related checks: `Tests/KenwoodBluetoothMacCheck` renders all grouped choices and the existing Desk/Setup/Map views; `Tests/KenwoodPacketCheck` exercises USB framing, verification, reviewed phone beacons, and phone Start/Stop after grouped selection; `Tests/RemoteLifecycleCheck` validates the existing iPhone client protocol and lifecycle.

The independent-window cases cover separate Kenwood and SDR/TNC input, endpoint and activity keys; restoration while the legacy source points to Radtel; side-effect-free restoration; preserving the other windows' selections when opening Kenwood; and migrating a saved Kenwood endpoint without assigning it to the generic TNC window. Kenwood shortcuts now open `kenwood-aprs`; SDR and generic USB retain `aprs-map`, and Radtel retains `radtel-aprs`.

Manual hardware follow-up: select Kenwood USB/Bluetooth on Mac, exercise both USB modes and native Bluetooth, verify saved choices with a disconnected cable, and confirm the iPhone Through Mac → Kenwood view follows the running engine. Transport switching must require Stop and never perform automatic routing/menu changes or reuse transmit/movement authorization. Generic USB TNCs remain selectable separately. Real Bluetooth pairing, radio routing, RF delivery, and on-device iOS interaction require hardware validation.
