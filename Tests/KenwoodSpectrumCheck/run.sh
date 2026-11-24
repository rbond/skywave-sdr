#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/kenwood-spectrum-check
python3 - <<'PY'
from pathlib import Path
for name in ['KenwoodRadio', 'KenwoodDeskAudio']:
    source = Path(f'Tests/Support/{name}.swift').read_text()
    Path(f'.build/kenwood-spectrum-check/{name}.swift').write_text('@testable import SkywaveSDR\n' + source)
PY
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
  -I .build/Xcode/Build/Products/Debug \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  .build/kenwood-spectrum-check/KenwoodRadio.swift \
  .build/kenwood-spectrum-check/KenwoodDeskAudio.swift \
  Tests/KenwoodSpectrumCheck/main.swift \
  -Xlinker -filelist \
  -Xlinker .build/Xcode/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList \
  -Xlinker -e -Xlinker _kenwood_spectrum_check_main \
  -lsqlite3 -lz -o .build/kenwood-spectrum-check/check
.build/kenwood-spectrum-check/check
