#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/Xcode}
task_probe=.build/ferrite-foundation/FerriteHardwareCheck.app
mkdir -p "$task_probe/Contents/MacOS"
python3 - <<'PY'
import plistlib
from pathlib import Path
Path('.build/ferrite-foundation/FerriteHardwareCheck.app/Contents/Info.plist').write_bytes(plistlib.dumps({
 'CFBundleIdentifier':'com.skywave.sdr.ferrite-hardware-check',
 'CFBundleName':'Skywave Ferrite Read-only Check', 'CFBundleExecutable':'FerriteHardwareCheck',
 'CFBundlePackageType':'APPL',
 'NSBluetoothAlwaysUsageDescription':'Verify the connected Radtel identity and live state over Bluetooth. No RF transmissions or configuration writes.'
}))
PY
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
 -I "$task_derived_data/Build/Products/Debug" -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/FerriteHardwareCheck/main.swift \
 -Xlinker -filelist -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _ferrite_hardware_check_main -lsqlite3 -lz \
 -o "$task_probe/Contents/MacOS/FerriteHardwareCheck"
codesign --force --sign - "$task_probe"
"$task_probe/Contents/MacOS/FerriteHardwareCheck" "$@"
