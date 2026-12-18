#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
output=.build/Studio/wide-capture-dsp
mkdir -p "$output"
cc -std=c11 -O3 -Wall -Wextra -Werror -ISkywaveSDR \
    SkywaveSDR/WideCaptureDSP.c Tests/WideCaptureDSPCheck/main.c -lm -o "$output/check"
"$output/check"
