#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/Xcode}
mkdir -p .build/external-receiver-recovery-check .build/module-cache
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
 -I "$task_derived_data/Build/Products/Debug" \
 -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/ExternalReceiverRecoveryCheck/main.swift -Xlinker -filelist \
 -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _external_receiver_recovery_check_main -lsqlite3 -lz \
 -o .build/external-receiver-recovery-check/check
sandbox-exec -p '(version 1) (allow default) (deny network-outbound (remote ip))' \
 .build/external-receiver-recovery-check/check
