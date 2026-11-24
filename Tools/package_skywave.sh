#!/bin/bash
set -euo pipefail

usage() {
    echo "Usage: $0 [--both|--with-atsc|--without-atsc] [version] [build-number]"
}
variant="${1:---both}"
case "$variant" in
    --both|--with-atsc|--without-atsc) ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
version="${2:-0.6.0}"
build="${3:-54}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ && $# -le 3 ]] || { usage >&2; exit 2; }
root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$root"
source_commit="$(git rev-parse HEAD)"
work="$root/.build/installer-current"
output="$root/.build/releases"
source_tools="${SKYWAVE_DECODER_TOOLS:-$root/.build/m2-package/image/Skywave SDR.app/Contents/Resources/DecoderTools}"
wsjtx="${SKYWAVE_WSJTX_APP:-$root/.build/tools/wsjt-x/wsjtx.app}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$work" "$output"
if [[ ! -d "$source_tools" || ! -x "$wsjtx/Contents/MacOS/jt9" ]]; then
    echo "Set SKYWAVE_DECODER_TOOLS to the staged DecoderTools folder and SKYWAVE_WSJTX_APP to WSJT-X.app." >&2
    exit 1
fi
if [[ ! -x "$source_tools/wsjt-x/wsprd-arm64/wsprd" ]]; then
    echo "The staged DecoderTools folder must include the Apple Silicon WSPR decoder." >&2
    exit 1
fi
acars_tools="$source_tools/acars"
if [[ ! -x "$acars_tools/bin/acarsdec" ]]; then acars_tools="$root/.build/tools/acars"; fi
if [[ ! -x "$acars_tools/bin/acarsdec" || ! -s "$acars_tools/source/acarsdec.tar.gz" ||
      ! -s "$acars_tools/source/cJSON.tar.gz" ]]; then
    echo "Build the ACARS decoder and its source archives with Tools/AviationData/build-acars.sh." >&2
    exit 1
fi
stage="$(mktemp -d "$work/stage.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

# Keep jt9 and its linked libraries. The WSJT-X GUI and its plug-ins are unnecessary for receive decoding.
python3 - "$wsjtx/Contents" "$stage/jt9-arm64" <<'PY'
from pathlib import Path
import os
import shutil
import subprocess
import sys

source, output = (Path(path).resolve() for path in sys.argv[1:])
exe = source / "MacOS/jt9"
todo = [exe]
seen = set()
while todo:
    path = todo.pop()
    if path in seen:
        continue
    seen.add(path)
    relative = path.relative_to(source)
    dest = output / ("bin/jt9" if path == exe else relative)
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(path, dest)
    links = subprocess.check_output(["otool", "-L", str(path)], text=True).splitlines()[1:]
    for line in links:
        link = line.strip().split(" (compatibility version", 1)[0]
        if link.startswith(("/System/Library/", "/usr/lib/")):
            continue
        for token, base in (("@executable_path", exe.parent), ("@loader_path", path.parent), ("@rpath", source / "Frameworks")):
            if link.startswith(token + "/"):
                dependency = Path(os.path.normpath(str(base) + link[len(token):]))
                if dependency.is_relative_to(source) and dependency.is_file():
                    todo.append(dependency)
                    break
        else:
            raise SystemExit(f"Unmapped WSJT-X dependency: {link}")
PY
"$stage/jt9-arm64/bin/jt9" --help > "$stage/jt9-help.txt"
for mode in ft8 ft4 jt4 jt9 jt65 q65 fst4 fst4w msk144; do
    grep -Eq -- "(^|[[:space:]])--${mode}([[:space:]]|$)" "$stage/jt9-help.txt"
done

package() {
    local edition="$1" derived="$2" label="$3" receiver="$4"
    local image="$stage/$edition" app plist tools helper dmg
    local compile_condition=""
    if [[ "$edition" == without-ATSC ]]; then compile_condition="SKYWAVE_WITHOUT_ATSC"; fi
    if [[ "${SKYWAVE_REUSE_BUILD:-0}" != 1 ]]; then
        if ! xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveSDR -configuration Release \
            -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
            MACOSX_DEPLOYMENT_TARGET=27.2 CODE_SIGNING_ALLOWED=NO SWIFT_ACTIVE_COMPILATION_CONDITIONS="$compile_condition" \
            build > "$work/xcode-$edition.log" 2>&1; then
            tail -45 "$work/xcode-$edition.log" >&2
            return 1
        fi
    fi
    mkdir "$image"
    app="$image/Skywave SDR.app"
    ditto "$derived/Build/Products/Release/SkywaveSDR.app" "$app"
    plist="$app/Contents/Info.plist"
    tools="$app/Contents/Resources/DecoderTools"
    dmg="$stage/$label.dmg"
    mkdir -p "$tools"
    for helper in "$source_tools"/*; do
        if [[ "${helper##*/}" == acars ]]; then continue; fi
        if [[ "$edition" == without-ATSC && "${helper##*/}" == broadcast-tv ]]; then continue; fi
        ditto "$helper" "$tools/${helper##*/}"
    done
    ditto "$acars_tools" "$tools/acars"
    ditto "$stage/jt9-arm64" "$tools/wsjt-x/jt9-arm64"
    test -x "$tools/wsjt-x/wsprd-arm64/wsprd"
    env -u DYLD_LIBRARY_PATH -u DYLD_FALLBACK_LIBRARY_PATH PATH=/usr/bin:/bin \
        "$tools/wsjt-x/jt9-arm64/bin/jt9" --help > "$stage/packaged-jt9-$edition.txt"
    for mode in ft8 ft4; do
        grep -Eq -- "(^|[[:space:]])--${mode}([[:space:]]|$)" "$stage/packaged-jt9-$edition.txt"
    done
    if [[ "$edition" == with-ATSC ]]; then
        test -x "$tools/broadcast-tv/runtime/bin/python"
        test -f "$app/Contents/Resources/ATSCDecode.py"
    else
        rm -f -- "$app/Contents/Resources/ATSCDecode.py"
        test ! -e "$tools/broadcast-tv"
    fi

    /usr/libexec/PlistBuddy -c "Add CFBundleShortVersionString string $version" "$plist" 2>/dev/null ||
        /usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString $version" "$plist"
    /usr/libexec/PlistBuddy -c "Add CFBundleVersion string $build" "$plist" 2>/dev/null ||
        /usr/libexec/PlistBuddy -c "Set CFBundleVersion $build" "$plist"
    /usr/libexec/PlistBuddy -c "Add SkywaveSourceCommit string $source_commit" "$plist" 2>/dev/null ||
        /usr/libexec/PlistBuddy -c "Set SkywaveSourceCommit $source_commit" "$plist"
    test -f "$app/Contents/Resources/AppIcon.icns"
    test -f "$app/Contents/Frameworks/librtlsdr.0.dylib"
    test ! -e "$app/Contents/Resources/FCCNearby.sqlite"
    test "$(lipo -archs "$app/Contents/MacOS/SkywaveSDR")" = arm64
    if [[ "$edition" == with-ATSC ]]; then
        # The SwiftUI AVKit overlay alone does not load AVPlayerView's native
        # framework; catch the post-lock playback abort before shipping an image.
        otool -L "$app/Contents/MacOS/SkywaveSDR" | grep -F '/System/Library/Frameworks/AVKit.framework/' > /dev/null
    fi
    codesign --force --sign - "$app"
    codesign --verify --deep --strict "$app"

    ln -s /Applications "$image/Applications"
    cp "$root/Tools/install_skywave.sh" "$image/Install Skywave SDR.command"
    chmod +x "$image/Install Skywave SDR.command"
    cat > "$image/Install Skywave SDR.txt" <<INSTALL
Skywave SDR $version ($build)
Apple Silicon · macOS 27.2 · $edition
Source commit: $source_commit

Drag Skywave SDR.app into Applications, then eject the image.
Alternatively, run Install Skywave SDR.command from the mounted image.
If macOS asks for approval after an attempted launch, use
System Settings → Privacy & Security → Open Anyway for Skywave SDR.

$receiver

Digital Modes uses the bundled WSJT-X decoding helpers. The Nearby window can
download FCC data after installation. This personal build is signed locally.

iPhone companion: install Skywave Remote 0.1.0 (13) or newer from TestFlight.
Open Workspace → iPhone Remote on this Mac and enable remote access after each
launch. Allow Local Network/incoming connections if prompted, then pair from
the phone's top-right connection button using this Mac's pairing key. Keep
the Mac awake and both devices on the same local network. Digital Modes runs
on the Mac; no separate WSJT-X installation is needed.

For a Kenwood USB connection, select its serial/audio devices on this Mac.
Audio-input permission is required for Kenwood voice/digital audio; configure
the APRS port and callsign/path here before using phone APRS/beacons.

This build adds Kenwood Band A/B listening and packet setup, saved operating
configurations with verified restore, independent Receiver Desk sessions,
iPhone Kenwood activity and compatible-pin counts, and an RTL-SDR shutdown fix.
Radio Configurations is on the Mac. Simultaneous Kenwood packet/audio use
remains deferred. Radtel support awaits firmware/protocol validation.
INSTALL
    hdiutil create -srcfolder "$image" -volname "Skywave SDR" -fs HFS+ -format UDZO -imagekey zlib-level=6 "$dmg"
    hdiutil verify "$dmg"
    mv -f -- "$dmg" "$output/$label.dmg"
    printf 'Installer: %s\n' "$output/$label.dmg"
}

if [[ "$variant" != --without-atsc ]]; then
    package with-ATSC "$root/.build/m2-package/xcode" Skywave-SDR-M1-RSP2pro-with-ATSC \
        "The RSP2pro uses the separately installed SDRplay Hardware API 3.15. Broadcast TV uses the RSP2pro."
fi
if [[ "$variant" != --with-atsc ]]; then
    package without-ATSC "$work/xcode-lite" Skywave-SDR-M2-RTL-SDR-without-ATSC \
        "The RTL-SDR Blog V4 uses the receiver libraries bundled with Skywave SDR."
fi
