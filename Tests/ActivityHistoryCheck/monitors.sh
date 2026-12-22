#!/bin/zsh
# Link the simulated ScanCheck radios to the same Mac objects as the UI tests.
# Each suite runs with a clean preference domain and its own Inbox and history.
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
derived="${SKYWAVE_DERIVED_DATA:-.build/Studio/derived}"
out="$PWD/.build/activity-history/monitors"
mkdir -p "$out/module-cache"
dst=$(mktemp -d "$out/fixture.XXXXXX")
trap 'rm -rf -- "$dst"' EXIT
for file in Tests/ScanCheck/*.swift Tests/Support/Kenwood{Radio,DeskAudio}.swift; do
  { print '@testable import SkywaveSDR'; sed 's/@main struct ScanChecks/struct ScanChecks/' "$file"; } > "$dst/${file:t}"
done
cat > "$dst/entry.swift" <<'SWIFT'
import AppKit
@_cdecl("app_scan_check_main")
func checkMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        Task { @MainActor in
            do { try await ScanChecks.main(); exit(0) }
            catch { print(error); exit(1) }
        }
        RunLoop.main.run()
        return 1
    }
}
SWIFT
xcrun swiftc -parse-as-library -module-cache-path "$out/module-cache" -I "$derived/Build/Products/Debug" \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h "$dst"/*.swift \
  -Xlinker -filelist -Xlinker "$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
  -Xlinker -e -Xlinker _app_scan_check_main -lsqlite3 -lz -o "$dst/check" >"$out/build.log" 2>&1 || { head -66 "$out/build.log"; exit 1; }
for check in activity-monitors channel-activity desk-independence iphone-receivers iphone-audio review-regressions independent-receivers; do
  scratch=$(mktemp -d "$dst/home.XXXXXX")
  mkdir -p "$scratch/Library/Application Support" "$scratch/Library/Preferences" "$scratch/tmp"
  HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/tmp/" SKYWAVE_TEST_LOG_DIRECTORY="$scratch/logs" \
    "$dst/check" "--$check" > "$out/$check.log" 2>&1 || { head -54 "$out/$check.log"; exit 1; }
  grep 'PASS' "$out/$check.log" | tail -8
done
