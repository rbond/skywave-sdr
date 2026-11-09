#!/bin/sh
set -eu

if [ "$#" -ne 3 ]; then
    echo "Usage: sh $0 VDLM2DEC_SOURCE LIBACARS_PREFIX OUTPUT_DIRECTORY" >&2
    exit 2
fi

adapter_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source_dir=$(CDPATH= cd -- "$1" && pwd)
acars_dir=$(CDPATH= cd -- "$2" && pwd)
mkdir -p "$3"
output_dir=$(CDPATH= cd -- "$3" && pwd)
# The common decoder uses the WITH_RTL interface. The adapter supplies that
# interface using stdin and builds without librtlsdr.
cd "$source_dir"
clang -O2 -DWITH_RTL -DHAVE_LIBACARS -DHOST_NAME_MAX=255 -I "$source_dir" \
    -include "$adapter_dir/pthread-barrier-macos.h" \
    -I "$acars_dir/include/libacars-2" \
    cJSON.c crc.c d8psk.c label.c main.c outacars.c arincpos.c out.c outxid.c rs.c vdlm2.c viterbi.c \
    "$adapter_dir/vdl-iq-input.c" -L "$acars_dir/lib" -lacars-2 \
    -Wl,-rpath,"$acars_dir/lib" -o "$output_dir/vdlm2dec-iq"
