#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
src="${SKYWAVE_RTL_TEST_SOURCE:-.build/rtl-runtime/librtlsdr-2.0.3}"
usb="${SKYWAVE_USB_PREFIX:-/opt/homebrew/opt/libusb}"
mkdir -p .build/rtl-shutdown-check
xcrun clang -std=gnu11 -g -O1 -fsanitize=address,undefined \
    -I"$src/src" -I"$src/include" -I"$usb/include/libusb-1.0" \
    Tests/RTLShutdownCheck/main.c "$src/src/tuner_e4k.c" "$src/src/tuner_fc0012.c" \
    "$src/src/tuner_fc0013.c" "$src/src/tuner_fc2580.c" "$src/src/tuner_r82xx.c" \
    -L"$usb/lib" -lusb-1.0 -o .build/rtl-shutdown-check/check
.build/rtl-shutdown-check/check
