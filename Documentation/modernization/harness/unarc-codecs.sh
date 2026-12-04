#!/bin/bash
# Codec round trips for unarc inside freearc-dev (run via: docker exec freearc-dev bash /s/unarc-codecs.sh).
# For every method: arc a, then unarc l / t / x, then cmp of every extracted file.
# Env: METHODS (space-separated list of -m options), UNARC, ARC. Prints CODECS_ALL_OK or CODECS_FAIL.
set -u
U=${UNARC:-/src/Unarc/unarc}; A=${ARC:-/src/Tests/arc}
W=$(mktemp -d /tmp/unarc-codecs.XXXXXX); cd "$W" || exit 1
cp /src/readme.txt /src/Unarc/ArcStructure.h .
cat /src/*.hs /src/Compression/*/*.cpp 2>/dev/null | head -c 2000000 > text.txt   # 2 MB of text
head -c 300000 /dev/urandom > rnd.bin; : > empty.txt
cat text.txt rnd.bin text.txt > rep.bin                                            # long-distance repeats
python3 - <<'EOF' || { echo "python3 failed"; exit 1; }
import struct, random
random.seed(1)
# Table-like data (rows of slowly increasing little-endian numbers) for Tornado/Delta table diffing
with open('tables.bin', 'wb') as f:
    v = [0, 0, 0, 0]
    for i in range(100000):
        v = [x + random.randint(0, 40) for x in v]
        f.write(struct.pack('<IIHH', v[0] & 0xffffffff, v[1] & 0xffffffff, v[2] & 0xffff, v[3] & 0xffff))
    n = 7
    for i in range(300000):
        n += random.randint(1, 9)
        f.write(struct.pack('<I', n & 0xffffffff))
EOF
FILES="readme.txt ArcStructure.h text.txt rnd.bin empty.txt rep.bin tables.bin"
TOR=""; for i in 1 2 3 4 5 6 7 8 9 10 11; do TOR="$TOR -mtor:$i"; done
DEF="-m0 -m1 -m2 -m3 -m4 -m5 -mx $TOR -mdelta -mdelta+lzma -mdelta+tor:5"
DEF="$DEF -m4x4:tor -m4x4:lzma -m4x4:b512k:grzip -m4x4:b256k:tor:3 -mppmd -mlzma -mrep:256kb -mrep:256kb+tor:3 -mlz4 -mgrzip"
fail=0; failed=""
for m in ${METHODS:-$DEF}; do
  rm -rf out t.arc
  timeout 600 "$A" a $m t.arc $FILES >arc.log 2>&1; a=$?
  if [ $a != 0 ]; then echo "$m: FAIL arc a rc=$a ($(tail -c 200 arc.log | tr '\r\n' '  '))"; fail=1; failed="$failed $m(arc)"; continue; fi
  timeout 600 "$U" l t.arc >/dev/null 2>&1; l=$?
  timeout 600 "$U" t t.arc >/dev/null 2>&1; t=$?
  timeout 600 "$U" x -o+ -dpout t.arc >/dev/null 2>&1; x=$?
  d=0; for f in $FILES; do cmp -s "$f" "out/$f" || d=1; done
  echo "$m: size=$(stat -c %s t.arc) l=$l t=$t x=$x cmp=$d"
  if [ $l != 0 ] || [ $t != 0 ] || [ $x != 0 ] || [ $d != 0 ]; then fail=1; failed="$failed $m"; fi
done
cd /tmp && rm -rf "$W"
[ $fail = 0 ] && echo CODECS_ALL_OK || echo "CODECS_FAIL:$failed"
exit $fail
