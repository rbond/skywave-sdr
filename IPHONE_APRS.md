# Kenwood APRS on iPhone

Build 5 adds phone Start/Stop controls to the APRS and beacon features first released in build 4. Released November 22, 2026 as **Skywave Remote 0.1.0 (5)**; App Store Connect confirms **Testing** in **Personal Testing**. The matching Mac build was restarted through Xcode and iPhone Remote re-enabled.

The iPhone connects to Skywave on your Mac over the existing paired local-network connection. Your TH-D74A stays connected to the Mac by USB. Keep Skywave running and the Mac awake. The Mac’s Local APRS Map window can be closed while USB reception continues.

## One-time Mac setup

1. **Open Local APRS Map.** Select the TH-D74 USB port and **KISS TNC (USB)**. The selected port and baud are saved.
2. **Configure KISS on the radio.** Use **Configure radio for KISS**, choose packet data band A or B, inspect the proposed settings, and apply them. The phone starts the USB service using this setup; it does not retune the radio or switch its TNC mode.
3. **Set your callsign/SSID and path.** Configure these in Messages or Beacon if you want to send beacons. A blank path means direct RF.
4. **Enable iPhone Remote on the Mac.** Pair the phone as usual. Remote access starts off when Skywave launches.

## Start and stop from iPhone

1. **Open APRS and tap Start Kenwood APRS.** The Mac APRS window does not need to be open.
2. **Choose receive-only or Enable reviewed beacons.** The transmit option is off by default. It requires a valid callsign/path saved on the Mac. Starting the service sends no RF packets and leaves automatic message acknowledgements off.
3. **Tap Start APRS.** Watch the connection status. The phone shows startup/reconnect failures and explains any blocker. A missing saved radio, another Kenwood feature owning the port, setup/GPS operations or app shutdown prevents startup. It never takes over another radio feature or silently enables TX on an already-running session.
4. **Use Map, Stations and Packets.** Turn on **Messages only** to read received APRS messages, bulletins and acknowledgements.
5. **Tap Stop Kenwood APRS and confirm when finished.** This stops the shared Mac USB APRS connection, pending messages and automatic beaconing. SDR reception continues.

Leaving the iPhone app or closing the Mac APRS window leaves USB reception running. Phone disconnects discard pending beacon reviews. Quit Skywave or use Stop Listening/Stop Kenwood APRS to end the service. Opening the Mac window attaches to that same serial connection and shared inbox. Closing it still stops automatic schedules started in that window.

Normal **Kenwood APRS output** remains available for receive-only use started on the Mac. Phone startup specifically uses the saved **KISS TNC (USB)** setup. Older Mac versions retain the build 4 APRS views but show an update notice for Start/Stop controls.

With the Band A/B update, **Packet connection** on APRS and Radio shows the verified band, frequency, RF packet speed, reported power and verification time. Start checks these settings on the same USB connection used to receive packets. It sends no RF packet and does not poll settings during reception. The Start sheet's **Last read** hint is historical until verification succeeds. Change the packet band on the Mac using **Stop → Configure/Apply → Start**. A reconnect checks again and refuses changed settings until explicitly restarted. A connection change cancels an open beacon review; review a new packet before transmitting. Radio configuration remains Mac-only because the phone controls the shared packet service rather than the radio's configuration library. Optional protocol fields preserve older clients' existing APRS behavior.

The phone shows up to 80 recent stations and 60 packets. A status packet retains the station’s previous position and its position-received time. Stopped reception is labeled. A new USB session clears phone history. SDR APRS, demonstration packets and generic KISS TNC sessions are not shared in this Kenwood view. The Mac inbox remains the place for outgoing messages and delivery tracking.

## Send a position beacon from iPhone

1. **Complete the one-time Mac setup above.** Verify the callsign/SSID and digipeater path.
2. **Start APRS with Enable reviewed beacons on the phone.** If a receive-only session is already running, stop it and start again with that option selected. You can also start a transmit-enabled session on the Mac.
3. **Open APRS → Beacon on the phone.** Verify the callsign and path shown from the Mac.
4. **Choose the position.** Enter decimal latitude/longitude, or tap **Use iPhone GPS** and allow location access. North/east are positive, south/west negative. GPS is a single foreground fix, with time and accuracy shown. Refresh a phone fix older than two minutes before review. The position must be appropriate for the callsign/transmitting station.
5. **Choose a symbol and optional comment.** Person, vehicle and house are supported. The comment allows up to 43 printable ASCII characters.
6. **Tap Review Beacon.** The Mac validates the request and returns the exact APRS packet, including its configured callsign/path and rounded APRS position. Reviewing does not transmit.
7. **Tap Transmit Beacon Once.** Confirm within 60 seconds. Check the result on the phone. “Handed to the TNC” confirms USB submission, not reception by another station.

Each confirmation is single-use and belongs to that phone and USB/settings session. A reconnect, settings change, setup operation, Mac sleep, phone disconnect or expired review requires a new preview. Allow at least 10 seconds between phone beacon attempts. Failed or uncertain sends are never retried automatically; if the result does not arrive, check the Mac before trying again.

Automatic beacon schedules and outgoing messages remain on the Mac in this version. Leaving the phone app ends its connection and discards pending reviews. It does not stop a schedule explicitly started on the Mac; closing the Mac APRS window does stop that window’s schedule.

## Testing and distribution

Single-band active-band handoff is configured on the Mac: its preview shows the active-band change before Apply and keeps single-band display. The phone continues to show the packet band verified at Start through the existing shared connection model. Starting from the phone does not change the active band or retune the radio. No remote command or wire-format change is needed for this fix. Physical single-band handoff and iPhone screen validation remain owner checks.

The default local tests use simulated USB and encrypted loopback connections. They check both packet bands, receive-only gating, exact beacon preview, retained positions/messages, normal reception during review, single-use transmission, changed settings, wrong peers and stopped connections. They never open a physical radio or transmit RF. The separate opt-in [Band A hardware check](Tests/KenwoodPacketCheck/README.md) saves/restores the Mac-connected radio and receives only. Physical iPhone and on-air TX validation remain separate owner checks.

Install this update through the existing **Personal Testing** internal TestFlight group. Developer Mode is not needed for TestFlight. The first real Kenwood receive/GPS/RF check is performed by the owner after installation.
