#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out="$PWD/.build/Studio/tests/navigation"
mkdir -p "$out/module-cache"
scratch=$(mktemp -d "$out/home.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/Library/Preferences" "$scratch/tmp"
for edition in full no-atsc; do
    flags=()
    if [[ "$edition" == no-atsc ]]; then flags=(-D SKYWAVE_WITHOUT_ATSC); fi
    xcrun swiftc -swift-version 6 -module-cache-path "$out/module-cache" "${flags[@]}" \
        SkywaveSDR/ReceiverAppCatalog.swift Tests/StudioNavigationCheck/main.swift -o "$out/$edition"
    HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/tmp/" "$out/$edition"
done
