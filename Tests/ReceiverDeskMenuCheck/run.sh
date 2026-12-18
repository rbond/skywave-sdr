#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out="$PWD/.build/Studio/tests/desk-menu"
mkdir -p "$out/module-cache"
xcrun swiftc -parse-as-library -module-cache-path "$out/module-cache" \
    SkywaveSDR/ReceiverDeskLayout.swift Tests/ReceiverDeskMenuCheck/main.swift -o "$out/check"
scratch=$(mktemp -d "$out/home.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/Library/Preferences" "$scratch/tmp"
# Give AppKit an isolated preferences domain even with a shared preferences daemon.
probe="$scratch/SkywaveMenuProbe-${scratch:t}"
cp "$out/check" "$probe"
HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/tmp/" "$probe"
