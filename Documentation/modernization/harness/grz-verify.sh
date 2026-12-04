#!/bin/bash
# GRZip-hardening verification (runs inside freearc-dev).
#   FZ=/tmp/asanfz/Compression/_Examples/fazip.exe bash /s/grz-verify.sh [rt1|rt2|corrupt|all]
FZ=${FZ:-/tmp/asanfz/Compression/_Examples/fazip.exe}
export FZ
ALL="ls.bin text.txt rand.bin nums.txt src.txt s16.wav m8.wav s24.wav f32.wav raw16s.bin bmp24.bmp"
what=${1:-all}
if [[ $what == all || $what == rt1 ]]; then
  echo "### grzip round trips"
  W=/tmp/rt1 bash /s/rt.sh "grzip grzip:m1 grzip:m2 grzip:m3 grzip:m4 grzip:m4:b1m:t4 4x4:b512k:grzip grzip:l:h20 grzip:a grzip:s grzip:d grzip:p grzip:h29 grzip:h30 grzip:h32 grzip:l40000 grzip:l32767 grzip:l2 grzip:b64k grzip:b8m grzip:m3:s:d:a" "$ALL"
fi
if [[ $what == all || $what == rt2 ]]; then
  echo "### other round trips"
  W=/tmp/rt2 bash /s/rt.sh "lzma lzma:max ppmd ppmd:8:64m tor tor:3 tor:9 tor:1 lzp dict rep delta mm tta lz4 lz4:hc dispack 4x4:tor:3 4x4:b1m:lzma" "$ALL"
fi
if [[ $what == all || $what == corrupt ]]; then
  echo "### corrupt"
  FILES="text.txt s16.wav bmp24.bmp ls.bin" T=30 W=/tmp/corrupt bash /s/corrupt.sh
fi
