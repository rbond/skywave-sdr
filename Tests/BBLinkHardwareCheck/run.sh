#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/DerivedData}
task_probe_app=.build/bblink/BBLinkHardwareCheck.app
mkdir -p "$task_probe_app/Contents/MacOS"
python3 - <<'PY'
import plistlib
from pathlib import Path
p = Path('.build/bblink/BBLinkHardwareCheck.app/Contents/Info.plist')
p.write_bytes(plistlib.dumps({
    'CFBundleIdentifier': 'com.skywave.sdr.bblink-hardware-check',
    'CFBundleName': 'Skywave B.B. Link Diagnostic',
    'CFBundleExecutable': 'BBLinkHardwareCheck',
    'CFBundlePackageType': 'APPL',
    'NSBluetoothAlwaysUsageDescription': 'Read-only diagnosis of the B.B. Link radio command connection. No RF packets or tuning commands are sent.'
}))
PY
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
  -I "$task_derived_data/Build/Products/Debug" \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/BBLinkHardwareCheck/main.swift \
  -Xlinker -filelist \
  -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
  -Xlinker -e -Xlinker _bb_link_hardware_check_main -lsqlite3 -lz \
  -o "$task_probe_app/Contents/MacOS/BBLinkHardwareCheck"
codesign --force --sign - "$task_probe_app"
"$task_probe_app/Contents/MacOS/BBLinkHardwareCheck" "$@"
