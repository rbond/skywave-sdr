#!/bin/sh
set -eu

if [ "$#" -ne 3 ]; then
    echo "Usage: sh $0 ACARSDEC_SOURCE CJSON_SOURCE OUTPUT_DIRECTORY" >&2
    exit 2
fi

acars=$(cd -- "$1" && pwd)
cjson=$(cd -- "$2" && pwd)
if ! git -C "$acars" diff --quiet HEAD -- || ! git -C "$cjson" diff --quiet HEAD --; then
    echo "Use unmodified source checkouts so the source archives match the binary." >&2
    exit 1
fi
mkdir -p "$3/bin" "$3/source"
output=$(cd -- "$3" && pwd)

cd "$acars"
clang -O2 -arch arm64 -mmacosx-version-min=14.0 -DHAVE_CJSON -DHOST_NAME_MAX=255 \
    -I "$cjson" acars.c acarsdec.c label.c msk.c iqfile.c output.c netout.c fileout.c lib.c statsd.c \
    "$cjson/cJSON.c" -o "$output/bin/acarsdec"

# Keep the exact sources and notices beside the helper for installer distribution.
git -C "$acars" archive --format=tar.gz --prefix=acarsdec/ HEAD > "$output/source/acarsdec.tar.gz"
git -C "$cjson" archive --format=tar.gz --prefix=cJSON/ HEAD > "$output/source/cJSON.tar.gz"
cp "$acars/LICENSE.md" "$output/source/acarsdec-LICENSE.md"
cp "$cjson/LICENSE" "$output/source/cJSON-LICENSE"
