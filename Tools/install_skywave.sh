#!/bin/bash
set -euo pipefail

source_app="${1:-$(cd -- "$(dirname -- "$0")" && pwd)/Skywave SDR.app}"
destination="${2:-/Applications}"
target="$destination/Skywave SDR.app"

identity() { /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist"; }

if [[ ! -d "$source_app" || "$(identity "$source_app")" != com.skywave.sdr ]]; then
    printf 'Usage: %s "/path/to/Skywave SDR.app" [/Applications]\n' "$0" >&2
    exit 1
fi
if pgrep -x SkywaveSDR >/dev/null; then
    echo "Quit Skywave SDR before installing this build." >&2
    exit 1
fi
if [[ -e "$target" || -L "$target" ]]; then
    if [[ -L "$target" || "$(identity "$target")" != com.skywave.sdr ]]; then
        echo "The destination already contains a different item named Skywave SDR.app." >&2
        exit 1
    fi
fi
if [[ ! -d "$destination" || ! -w "$destination" ]]; then
    echo "Choose a writable Applications folder, or drag Skywave SDR into Applications in Finder." >&2
    exit 1
fi

work="$(mktemp -d "$destination/.skywave-install.XXXXXX")"
backup="$work/Previous.app"
cleanup() {
    if [[ -e "$backup" && ! -e "$target" ]]; then
        mv -- "$backup" "$target" || { echo "The previous app is at $backup" >&2; return 1; }
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
ditto "$source_app" "$work/Skywave SDR.app"
codesign --verify --deep --strict "$work/Skywave SDR.app"
if [[ -e "$target" ]]; then mv -- "$target" "$backup"; fi
mv -- "$work/Skywave SDR.app" "$target"
printf 'Installed %s\n' "$target"
