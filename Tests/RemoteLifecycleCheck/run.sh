#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/remote-lifecycle
swift_plugin_flags=()
if [[ "${SKYWAVE_SWIFT_DISABLE_PLUGIN_SANDBOX:-0}" == "1" ]]; then
    # A managed outer sandbox may prohibit Xcode's nested macro sandbox.
    swift_plugin_flags=(-Xfrontend -disable-sandbox)
fi
python3 - <<'PY'
import os
from pathlib import Path
out = Path('.build/remote-lifecycle')
client = Path('SkywaveRemote/RemoteClient.swift').read_text()
client = client.replace('import AVFoundation\n', '').replace('import UIKit\n', '')
assert client.count('NWConnection(to: mac.endpoint,') == 1
client = client.replace('NWConnection(to: mac.endpoint,', 'NWConnection(to: LifecycleEndpoint.resolve(mac.endpoint),')
if os.getenv('SKYWAVE_LIFECYCLE_MEMORY_PAIRING') == '1':
    # Retain production pairing and TLS. Isolated hosts can verify reconnects
    # without creating even a temporary account in the system Keychain.
    print('Lifecycle check uses in-memory key storage. Keychain integration is not tested.')
    for operation in ('save', 'load', 'forget'):
        method = 'RemotePairing.' + operation + '('
        assert client.count(method) == 1
        client = client.replace(method, 'LifecyclePairing.' + operation + '(')
    client += Path('Tests/RemoteLifecycleCheck/LifecyclePairing.swift').read_text()
(out / 'Client.swift').write_text(client)
source = Path('SkywaveRemote/RemoteSpectrumView.swift').read_text()
(out / 'Spectrum.swift').write_text(source[:source.index('struct RemoteSpectrumView:')])
PY
# Exercise the transport and client models without bringing in app-specific
# SwiftUI windows, maps or their Studio presentation dependencies.
xcrun swiftc "${swift_plugin_flags[@]}" -parse-as-library -module-cache-path .build/module-cache \
    Shared/Remote{Aircraft,APRS,Connection,Digital,Pairing,Protocol,SongIdentification,Spectrum}.swift \
    Shared/ReceiverSignalSettings.swift Shared/SongIdentification.swift Shared/PlaybackEqualizer.swift \
    Shared/APRS{ConnectionHealth,MessageInbox,MessageLibrary,Messaging,Packet,PacketInput}.swift \
    Shared/APRS{RadioConversations,Reception,SetupSummary}.swift \
    Shared/OrbitVendor*.swift Shared/Satellite{PlannerData,PlannerStore,Prediction,Transfer,Visibility}.swift \
    .build/remote-lifecycle/Client.swift .build/remote-lifecycle/Spectrum.swift \
    SkywaveRemote/RemoteAPRSModel.swift SkywaveRemote/RemoteDigitalModel.swift \
    LiveActivityShared/RadioActivityState.swift LiveActivityShared/PauseSkywaveAudioIntent.swift \
    Tests/RemoteLifecycleCheck/PlatformStubs.swift Tests/RemoteLifecycleCheck/main.swift \
    -o .build/remote-lifecycle/check
.build/remote-lifecycle/check
