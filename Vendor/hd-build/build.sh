#!/bin/sh
# Run after dependencies have been downloaded/configured. All outputs stay in the project.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
CMAKE="$ROOT/.build/tools/cmake/data/bin/cmake"
"$CMAKE" -S "$ROOT/Vendor/faad2" -B "$ROOT/.build/faad2" -DBUILD_SHARED_LIBS=OFF -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_INSTALL_PREFIX="$ROOT/Vendor/hd-install"
"$CMAKE" --build "$ROOT/.build/faad2" --parallel 4
"$CMAKE" --install "$ROOT/.build/faad2"
"$CMAKE" -S "$ROOT/Vendor/hd-build" -B "$ROOT/.build/nrsc5" -DCMAKE_BUILD_TYPE=Release
"$CMAKE" --build "$ROOT/.build/nrsc5" --parallel 4
/usr/bin/codesign --force --sign - "$ROOT/Vendor/hd-runtime/libskywavehd.dylib"
