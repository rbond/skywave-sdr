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
from pathlib import Path
out = Path('.build/remote-lifecycle')
client = Path('SkywaveRemote/RemoteClient.swift').read_text()
client = client.replace('import AVFoundation\n', '').replace('import UIKit\n', '')
assert client.count('NWConnection(to: mac.endpoint,') == 1
client = client.replace('NWConnection(to: mac.endpoint,', 'NWConnection(to: LifecycleEndpoint.resolve(mac.endpoint),')
(out / 'Client.swift').write_text(client)
source = Path('SkywaveRemote/RemoteSpectrumView.swift').read_text()
(out / 'Spectrum.swift').write_text(source[:source.index('struct RemoteSpectrumView:')])
PY
xcrun swiftc "${swift_plugin_flags[@]}" -parse-as-library -module-cache-path .build/module-cache \
    Shared/*.swift .build/remote-lifecycle/Client.swift .build/remote-lifecycle/Spectrum.swift \
    SkywaveRemote/RemoteAPRSModel.swift SkywaveRemote/RemoteDigitalModel.swift \
    LiveActivityShared/RadioActivityState.swift LiveActivityShared/PauseSkywaveAudioIntent.swift \
    Tests/RemoteLifecycleCheck/PlatformStubs.swift Tests/RemoteLifecycleCheck/main.swift \
    -o .build/remote-lifecycle/check
.build/remote-lifecycle/check
