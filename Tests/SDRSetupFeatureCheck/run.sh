#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/sdr-setup-feature-check .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
  SkywaveSDR/SDRSetupFeature.swift Tests/SDRSetupFeatureCheck/main.swift \
  -o .build/sdr-setup-feature-check/full
.build/sdr-setup-feature-check/full
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
  -D SKYWAVE_WITHOUT_ATSC \
  SkywaveSDR/SDRSetupFeature.swift Tests/SDRSetupFeatureCheck/main.swift \
  -o .build/sdr-setup-feature-check/without-atsc
.build/sdr-setup-feature-check/without-atsc
