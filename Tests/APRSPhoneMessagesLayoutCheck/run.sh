#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/APRSMapImprovements-Mac}
task_fixture=.build/aprs-phone-messages-layout-check
task_bundle="$task_fixture/APRSPhoneMessagesLayoutCheck.app"
mkdir -p "$task_bundle/Contents/MacOS" "$task_bundle/Contents/Resources" .build/module-cache
cat > "$task_bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>APRSPhoneMessagesLayoutCheck</string><key>CFBundleIdentifier</key><string>com.skywave.check.phone-messages-layout</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>
PLIST
cp "$task_derived_data/Build/Products/Debug/SkywaveSDR.app/Contents/Resources/Assets.car" Shared/APRSSymbolNames.json Shared/APRSSymbols-CREDITS.txt "$task_bundle/Contents/Resources/"
# Compile unchanged production-owned view bodies with access for their existing
# review predicates. The phone keyboard-only modifier is a no-op in the Mac host.
python3 - <<'PY'
from pathlib import Path
destination = Path('.build/aprs-phone-messages-layout-check')
prefix = 'import SwiftUI\n@testable import SkywaveSDR\n'
source = Path('Shared/APRSDirectViews.swift').read_text()
start = source.index('@MainActor struct APRSDirectMessagesView: View {')
end = source.index('@MainActor struct APRSDirectHealthView: View {', start)
(destination / 'DirectProduction.swift').write_text(prefix + source[start:end])
for name in ['RadtelPhoneMessagesView', 'RemoteRadtelMessagesView']:
    (destination / (name + '.swift')).write_text(prefix + Path('SkywaveRemote/' + name + '.swift').read_text())
source = Path('SkywaveRemote/RemoteAPRSModel.swift').read_text()
(destination / 'RemoteModelProduction.swift').write_text(prefix + source[:source.index('/// One foreground fix, requested only')])
source = Path('SkywaveRemote/RadtelPhoneAPRSView.swift').read_text()
(destination / 'RecoveryProduction.swift').write_text(prefix + source[source.index('@MainActor struct RadtelPhoneRecoveryView: View {'):])
PY
xcrun swiftc -parse-as-library -whole-module-optimization -Xfrontend -disable-access-control -module-cache-path .build/module-cache \
 -I "$task_derived_data/Build/Products/Debug" -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/Support/BBLinkRadio.swift "$task_fixture/DirectProduction.swift" "$task_fixture/RadtelPhoneMessagesView.swift" \
 "$task_fixture/RemoteRadtelMessagesView.swift" "$task_fixture/RemoteModelProduction.swift" "$task_fixture/RecoveryProduction.swift" \
 Tests/APRSPhoneMessagesLayoutCheck/main.swift -Xlinker -filelist \
 -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _aprs_phone_messages_layout_check_main -lsqlite3 -lz \
 -o "$task_bundle/Contents/MacOS/APRSPhoneMessagesLayoutCheck"
"$task_bundle/Contents/MacOS/APRSPhoneMessagesLayoutCheck"
