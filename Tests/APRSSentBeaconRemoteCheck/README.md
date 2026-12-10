# Radio sent-beacon relay checks

Run after building the macOS Debug target:

```sh
SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSSentBeaconRemoteCheck/run.sh
```

Passes 36 assertions using injected USB discovery and fake TNCs. Covers source-specific history lookup without switching the active writer, replug/unavailable-port identity, authoritative Through Mac write recording, cancellation after a held fake write has been dequeued, uncertain results without replay, exact wire/export provenance, older-peer missing-field behavior, rejected mixed owners/origins/duplicate IDs, bounded snapshots and trimming outgoing enrichment before received data, and corrupt-archive temporary history. No public network, physical radio, RF, device location, Keychain or app restart.
