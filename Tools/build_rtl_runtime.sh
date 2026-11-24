#!/bin/sh
# Rebuild the bundled RTL driver from a verified upstream release; no system install.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work="$root/.build/rtl-runtime"
archive="$work/librtlsdr-2.0.3.tar.gz"
usb="${SKYWAVE_USB_PREFIX:-/opt/homebrew/opt/libusb}"
mkdir -p "$work"
if [ ! -f "$archive" ]; then
    curl -fL https://github.com/steve-m/librtlsdr/archive/refs/tags/v2.0.3.tar.gz -o "$archive"
fi
printf '%s  %s\n' 851b87a62e548470c287c26669b83abb665d83bccb8d8492d07a697c7b9c4e37 "$archive" | shasum -a 256 -c -
tar -xzf "$archive" -C "$work"
src="$work/librtlsdr-2.0.3"
patch -d "$src" -p1 < "$root/Tools/patches/librtlsdr-2.0.3-drain-transfers.patch"
# Same six library translation units as upstream's CMake target. The deployment
# target matches the Mac app; no CMake/Homebrew installation is needed.
xcrun clang -std=gnu11 -O2 -dynamiclib -mmacosx-version-min=14.0 \
    -Drtlsdr_EXPORTS -I"$src/include" -I"$usb/include/libusb-1.0" \
    "$src/src/librtlsdr.c" "$src/src/tuner_e4k.c" "$src/src/tuner_fc0012.c" \
    "$src/src/tuner_fc0013.c" "$src/src/tuner_fc2580.c" "$src/src/tuner_r82xx.c" \
    -L"$usb/lib" -lusb-1.0 -install_name @rpath/librtlsdr.0.dylib \
    -compatibility_version 1.0.0 -current_version 2.0.3 -o "$work/librtlsdr.0.dylib"
usb_dep=$(otool -L "$work/librtlsdr.0.dylib" | awk '/libusb-1[.]0[.]0[.]dylib/ { print $1; exit }')
test -n "$usb_dep"
install_name_tool -change "$usb_dep" @loader_path/libusb-1.0.0.dylib "$work/librtlsdr.0.dylib"
# Ad-hoc signing uses no identity, password or keychain.
codesign --force --sign - "$work/librtlsdr.0.dylib"
cp "$work/librtlsdr.0.dylib" "$root/Vendor/receiver-runtime/librtlsdr.0.dylib"
cp "$src/COPYING" "$root/Vendor/receiver-runtime/COPYING-rtl-sdr"
