#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
build="${SKYWAVE_SIGNAL_BUILD:-.build/SignalID-Mac}"
objects="$build/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList"
mkdir -p .build/module-cache
xcrun swiftc -parse-as-library -Xfrontend -disable-sandbox -module-cache-path .build/module-cache \
  -I "$build/Build/Products/Debug" -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/SignalIDCheck/Browser.swift Tests/SignalIDCheck/DecodedWaterfall.swift Tests/SignalIDCheck/DecoderTraining.swift Tests/SignalIDCheck/Help.swift Tests/SignalIDCheck/Discovery.swift Tests/SignalIDCheck/Dataset.swift Tests/SignalIDCheck/Model.swift Tests/SignalIDCheck/Fingerprints.swift Tests/SignalIDCheck/Waterfall.swift Tests/SignalIDCheck/Hunting.swift Tests/SignalIDCheck/Shortwave.swift Tests/SignalIDCheck/Explorer.swift Tests/SignalIDCheck/Insights.swift Tests/SignalIDCheck/Overnight.swift \
  Tests/SignalIDCheck/SavedActivity.swift Tests/SignalIDCheck/SavedReception.swift Tests/SignalIDCheck/SavedWorkspace.swift \
  Tests/SignalIDCheck/GuidedEvidence.swift Tests/SignalIDCheck/GuidedComparison.swift Tests/SignalIDCheck/TrainingAudio.swift Tests/SignalIDCheck/GuidedReview.swift \
  Tests/SignalIDCheck/TrainingLab.swift Tests/SignalIDCheck/TrainingReadiness.swift Tests/SignalIDCheck/TrainingContributions.swift Tests/SignalIDCheck/HistoricalProfiles.swift \
  -Xlinker -filelist -Xlinker "$objects" \
  -Xlinker -e -Xlinker _signal_browser_check -lsqlite3 -lz -o .build/signal-browser-check
.build/signal-browser-check
