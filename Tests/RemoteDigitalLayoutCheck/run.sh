#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/digital-phone-layout
python3 - <<'PY'
from pathlib import Path
output = Path('.build/digital-phone-layout')
source = Path('SkywaveRemote/RemoteDigitalView.swift').read_text()
(output / 'Content.swift').write_text('import MapKit\nimport SwiftUI\n@testable import SkywaveSDR\n' + source[source.index('struct RemoteDigitalContent:'):])
source = Path('SkywaveRemote/RemoteDigitalModel.swift').read_text()
(output / 'Model.swift').write_text('@testable import SkywaveSDR\n' + source)
source = Path('SkywaveRemote/RemoteSpectrumView.swift').read_text()
(output / 'Plot.swift').write_text('import SwiftUI\n@testable import SkywaveSDR\n' + source[source.index('struct RemoteSpectrumPlot:'):])
PY
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
  -I .build/Xcode/Build/Products/Debug \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  .build/digital-phone-layout/Content.swift .build/digital-phone-layout/Model.swift \
  .build/digital-phone-layout/Plot.swift Tests/RemoteDigitalLayoutCheck/main.swift \
  -Xlinker -filelist \
  -Xlinker .build/Xcode/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList \
  -Xlinker -e -Xlinker _digital_phone_layout_main \
  -lsqlite3 -lz -o .build/digital-phone-layout/check
.build/digital-phone-layout/check
