#!/bin/bash
# Codec re-verification with fresh fazip builds of the current /src (runs inside freearc-dev).
#   bash /s/verify3.sh            (env: SKIP_BUILD=1, SKIP_GRZ=1, SKIP_PERTURB=1)
# 1. ASan+UBSan fazip -> /tmp/asanfz3 ; plain -O2 fazip -> /tmp/fzrel (for the malloc-perturb test,
#    which needs glibc malloc, not the ASan allocator)
# 2. ASan round trips of mm/tta/lzma/tor; mm:r1 must be rejected cleanly (no crash, no sanitizer report)
# 3. grz-verify.sh all (GRZip round trips, other codecs, corrupt streams) with the new ASan build
# 4. perturb-par.sh with the -O2 build
A=${A:-/tmp/asanfz3}; FA=$A/Compression/_Examples/fazip.exe
R=${R:-/tmp/fzrel};   FR=$R/Compression/_Examples/fazip.exe
POUT=${POUT:-/tmp/perturb-new3.txt}
export UBSAN_OPTIONS=print_stacktrace=1
if [ -z "${SKIP_BUILD:-}" ]; then
  echo "== build $A (ASan+UBSan)"
  DEST=$A OPT="-O1 -g -fsanitize=address,undefined -fno-sanitize=alignment -fno-omit-frame-pointer" \
    LDX="-fsanitize=address,undefined" bash /s/dbg-fazip.sh || exit 1
  echo "== build $R (-O2)"
  DEST=$R OPT="-O2" bash /s/dbg-fazip.sh || exit 1
  grep -hE "error|warning: .*(cast|overflow|narrowing)" /tmp/$(basename $A).*.log /tmp/$(basename $R).*.log | sort -u | head -20
fi
ALL="ls.bin text.txt rand.bin nums.txt src.txt s16.wav m8.wav s24.wav f32.wav raw16s.bin bmp24.bmp"
echo "== mm/tta/lzma/tor round trips (ASan)"
FZ=$FA W=/tmp/rt3 bash /s/rt.sh "mm mm:r0 mm:d1 mm:2*16 tta tta:m1 lzma lzma:max tor tor:3" "$ALL" | grep -E "^(!!|rt total)"
echo "== mm:r1 / mm:r2 must be rejected (ASan)"
mkdir -p /tmp/rt3r && cd /tmp/rt3r || exit 1
for m in mm:r1 mm:r2 mm:2*16:r1; do
  for f in s16.wav raw16s.bin text.txt; do
    timeout 60 "$FA" -i1 "compress:$m" /tmp/s2/src/d/$f c > l 2>&1; rc=$?
    san=$(grep -m1 -E "AddressSanitizer|runtime error:" l)
    if [ $rc -ne 0 ] && [ $rc -lt 128 ] && [ -z "$san" ]; then st=OK; else st=BAD; fi
    echo "$st $m $f: rc=$rc $(grep -vE '^ *$' l | head -1 | cut -c1-100) $san"
    rm -f c
  done
done
if [ -z "${SKIP_GRZ:-}" ]; then
  echo "== grz-verify all (ASan)"
  FZ=$FA bash /s/grz-verify.sh all > /tmp/grz-verify3.log 2>&1
  grep -E "^(###|!!|rt total|total=|SKIP|   asan)" /tmp/grz-verify3.log
fi
if [ -z "${SKIP_PERTURB:-}" ]; then
  echo "== perturb (-O2)"
  FZ=$FR OUT=$POUT bash /s/perturb-par.sh
fi
echo "== verify3 done"
