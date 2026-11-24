#!/bin/sh
# Stage a self-contained runtime for local development from the installed build inputs.
# Store distribution requires a separate source, license, and deployment-target review.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
out="$root/Vendor/receiver-runtime"
usb="${SKYWAVE_USB_PREFIX:-/opt/homebrew/opt/libusb}"
mkdir -p "$out"
# Keep the checked-in cancellation fix; copying an unpatched Homebrew driver
# here would reintroduce the receiver Stop crash.
sh "$root/Tools/build_rtl_runtime.sh"
cp -L "$usb/lib/libusb-1.0.0.dylib" "$out/libusb-1.0.0.dylib"
cp "$root/Vendor/hd-runtime/libskywavehd.dylib" "$out/libskywavehd.dylib"
cp "$usb/COPYING" "$out/COPYING-libusb"
chmod u+w "$out/"*.dylib

# Find the dependency name from the input rather than assuming how it was installed.
usb_dep=$(otool -L "$out/librtlsdr.0.dylib" | awk '/libusb-1[.]0[.]0[.]dylib/ { print $1; exit }')
rtl_dep=$(otool -L "$out/libskywavehd.dylib" | awk '/librtlsdr[.]0[.]dylib/ { print $1; exit }')
test -n "$usb_dep" && test -n "$rtl_dep"
install_name_tool -id @rpath/libusb-1.0.0.dylib "$out/libusb-1.0.0.dylib"
install_name_tool -id @rpath/librtlsdr.0.dylib -change "$usb_dep" @loader_path/libusb-1.0.0.dylib "$out/librtlsdr.0.dylib"
install_name_tool -change "$rtl_dep" @loader_path/librtlsdr.0.dylib "$out/libskywavehd.dylib"
for library in "$out/"*.dylib; do
    codesign --force --sign - "$library"
done
