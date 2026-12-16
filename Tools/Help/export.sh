#!/bin/zsh
# Resource directory can be SkywaveSDR or a Mac build's Contents/Resources.
set -euo pipefail
if (( $# != 2 )); then
    echo "Usage: zsh Tools/Help/export.sh <resources> <output.html>" >&2
    exit 2
fi
tool="${0:A:h}"
root="${tool:h:h}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$root/.build/module-cache"
xcrun swiftc -module-cache-path "$root/.build/module-cache" \
    "$root/SkywaveSDR/SkywaveHelpCatalog.swift" "$tool/Export.swift" -o "$root/.build/export-help"
"$root/.build/export-help" "$tool" "$1" "$2"
