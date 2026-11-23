#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/live-activity-layout
python3 - <<'PY'
from pathlib import Path
source = Path('SkywaveLiveActivity/SkywaveLiveActivity.swift').read_text()
Path('.build/live-activity-layout/Card.swift').write_text('import SwiftUI\nimport AppIntents\n' + source[source.index('struct RadioActivityCard:'):])
PY
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
    LiveActivityShared/RadioActivityState.swift LiveActivityShared/PauseSkywaveAudioIntent.swift \
    .build/live-activity-layout/Card.swift Tests/LiveActivityCheck/main.swift \
    -o .build/live-activity-layout/check
.build/live-activity-layout/check
