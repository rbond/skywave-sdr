#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/ferrite-foundation .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
  Shared/FerriteProtocol.swift Shared/PhysicalRadio.swift Shared/RadioRegistry.swift Shared/FerriteRadioSession.swift Shared/FerriteTuning.swift \
  Shared/FerriteBluetooth.swift Shared/FerriteDiagnostics.swift Shared/RadioDiagnostics.swift \
  Shared/RadioDiagnosticsView.swift Tests/FerriteFoundationCheck/main.swift Tests/FerriteFoundationCheck/TuningChecks.swift \
  -o .build/ferrite-foundation/check
.build/ferrite-foundation/check
