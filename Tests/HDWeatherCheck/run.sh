#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/hd-weather-image-check .build/module-cache
xcrun clang -dynamiclib Tests/HDWeatherCheck/fake_decoder.c -o .build/libfakeweather.dylib
xcrun clang -c SkywaveSDR/HDBridge.c -o .build/hd-weather-image-check/bridge.o
xcrun swiftc -module-cache-path .build/module-cache \
  -import-objc-header SkywaveSDR/HDBridge.h \
  SkywaveSDR/RadioError.swift SkywaveSDR/HDWeather.swift SkywaveSDR/HDDecoder.swift \
  Tests/HDWeatherCheck/main.swift .build/hd-weather-image-check/bridge.o \
  -o .build/hd-weather-image-check/check
.build/hd-weather-image-check/check
