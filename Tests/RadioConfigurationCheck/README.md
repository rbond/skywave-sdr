# Radio configuration checks

The simulated suite checks SQLite persistence, rename/delete, JSON import/export bounds and versions, integrity failures, device binding, fresh captures, ownership protection, power recovery snapshots, both-band VFO/memory restoration, underlying VFO state, stale previews, failed writes, cancellation rollback, and changed memory contents. It never programs channel contents or sends RF packets.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  Shared/APRSPacket.swift SkywaveSDR/APRSDecoder.swift SkywaveSDR/AISDecoder.swift Shared/APRSMessaging.swift \
  SkywaveSDR/SerialPacketPort.swift SkywaveSDR/KenwoodControl.swift SkywaveSDR/KenwoodGPS.swift \
  SkywaveSDR/KenwoodSetupModel.swift SkywaveSDR/RadioConfigurationStore.swift \
  SkywaveSDR/RadioConfigurationModel.swift SkywaveSDR/SkywaveLog.swift \
  Tests/Support/KenwoodRadio.swift Tests/RadioConfigurationCheck/main.swift \
  -o .build/radio-configuration-check -lsqlite3
.build/radio-configuration-check
```

The optional `--live-configuration-roundtrip` check accesses a connected TH-D74. It first saves a JSON baseline and SQLite recovery records in `.build`, changes Band B power, restores the original supported operating settings, and rereads them. It uses no PTT or packet-data command. Stop other software using the Kenwood before running it. Physical memory recall requires a memory-selected baseline; the connected radio used for the first live validation had Band A on Call and Band B on VFO.

For a manual check in the updated app:

1. In Receiver Setup, select Kenwood and open Saved Radio Configurations.
2. Name and Read & Save Current Setup; inspect its capture coverage.
3. In Configure Radio, change a power level, review the changes, and Apply. Confirm a recovery entry exists.
4. Select the named snapshot, Read Current & Preview Restore, then Restore & Verify. Compare both bands with the handheld.
5. Repeat with a known existing memory channel selected. Restore must recall that channel number. It does not repair or overwrite edited memory-channel contents.
6. Rename/export/import a setup and restart the app to check persistence. Importing an existing snapshot ID is rejected without replacing it.
7. During active APRS/audio/GPS, browse the library: reading/restoring must be blocked until the owning session stops.
8. After a restore, read the radio again and inspect A/B status in the Mac and iPhone screens. Power editing and the library remain Mac-only.
