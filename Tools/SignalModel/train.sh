#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/module-cache .build/signal-model
xcrun swiftc -O -parse-as-library -module-cache-path .build/module-cache \
    SkywaveSDR/TrainingWaterfall.swift SkywaveSDR/SignalShape.swift SkywaveSDR/SignalClassifier.swift \
    SkywaveSDR/{SyntheticRadio,SignalModelTrainer}.swift Tools/SignalModel/Train.swift -o .build/signal-model/train
if (( $# == 0 )); then
    set -- .build/signal-model
fi
.build/signal-model/train "$@"
