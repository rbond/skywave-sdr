#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/live-activity-layout
python3 - <<'PY'
from pathlib import Path
owner = Path('SkywaveRemote/RemoteLiveActivity.swift').read_text().split('\nimport SwiftUI')[0]
owner = owner.replace('import ActivityKit\n', '').replace('Activity<SkywaveRadioActivity>', 'TestRadioActivity').replace('Activity.request(', 'TestRadioActivity.request(')
Path('.build/live-activity-layout/Owner.swift').write_text(owner)
source = Path('SkywaveLiveActivity/SkywaveLiveActivity.swift').read_text()
Path('.build/live-activity-layout/Card.swift').write_text('import SwiftUI\nimport AppIntents\n' + source[source.index('struct RadioActivityCard:'):])
PY
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
    LiveActivityShared/RadioActivityState.swift LiveActivityShared/PauseSkywaveAudioIntent.swift \
    .build/live-activity-layout/Card.swift .build/live-activity-layout/Owner.swift \
    Tests/LiveActivityCheck/ActivityKitStubs.swift Tests/LiveActivityCheck/main.swift \
    -o .build/live-activity-layout/check
.build/live-activity-layout/check
