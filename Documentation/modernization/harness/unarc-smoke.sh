#!/bin/bash
# Smoke test of unarc inside the freearc-dev container (run via: docker exec freearc-dev bash /s/unarc-smoke.sh).
# Creates archives with the port's arc using several methods, then checks unarc l/t/x and compares extracted files.
# Also prints the biggest stack frames of unarc.cpp compiled with the makefile flags (-fstack-usage).
set -u
U=${UNARC:-/src/Unarc/unarc}; A=${ARC:-/src/Tests/arc}
W=$(mktemp -d /tmp/unarc-smoke.XXXXXX); cd "$W" || exit 1
cp /src/readme.txt /src/Unarc/ArcStructure.h . && head -c 300000 /dev/urandom > rnd.bin && : > empty.txt
FILES="readme.txt ArcStructure.h rnd.bin empty.txt"
fail=0
for m in ${METHODS:--m1 -m4 -mppmd -mlzma -m0 -m5 -mstoring}; do
  rm -rf out t.arc
  "$A" a $m t.arc $FILES >/dev/null 2>&1 || { echo "$m: FAIL (arc a)"; fail=1; continue; }
  "$U" l t.arc >/dev/null 2>&1; l=$?
  "$U" t t.arc >/dev/null 2>&1; t=$?
  "$U" x -o+ -dpout t.arc >/dev/null 2>&1; x=$?
  d=0; for f in $FILES; do cmp -s "$f" "out/$f" || d=1; done
  echo "$m: l=$l t=$t x=$x cmp=$d"
  [ $l = 0 ] && [ $t = 0 ] && [ $x = 0 ] && [ $d = 0 ] || fail=1
done
if [ -z "${NOSTACK:-}" ]; then
  cd /src/Unarc && g++ -c -O2 -fstack-usage -fno-exceptions -fno-rtti -Wno-write-strings -ffast-math -fomit-frame-pointer \
     -DFREEARC_UNIX -DFREEARC_INTEL_BYTE_ORDER -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -fno-strict-aliasing \
     -DFREEARC_DECOMPRESS_ONLY -D_NO_EXCEPTIONS -DUNARC -DUNARC_DECRYPTION -o "$W/su.o" unarc.cpp 2>/dev/null
  echo "largest stack frames (bytes):"; awk -F'\t' '{print $2, $1}' "$W/su.su" | sort -nr | head -5
fi
rm -rf "$W"
[ $fail = 0 ] && echo UNARC_OK || echo UNARC_FAIL
exit $fail
