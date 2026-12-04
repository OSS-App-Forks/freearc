#!/bin/bash
# unarc-rep.sh: REP round-trip with a dictionary smaller than the data (exercises the circular-dictionary paths in rep_decompress)
# Run inside freearc-dev:  bash /s/unarc-rep.sh
ARC=${ARC:-/src/Tests/arc}; UNARC=${UNARC:-/src/Unarc/unarc}
cd /tmp && rm -rf urep && mkdir urep && cd urep || exit 1
python3 - <<'EOF'
import random
random.seed(7)
chunk = random.randbytes(300000)
out = bytearray()
for i in range(20):
    c = bytearray(chunk)
    for j in range(50):
        c[random.randrange(len(c))] = random.getrandbits(8)
    out += c
out += random.randbytes(1500000) + chunk      # a long literal run, then a far match
open('rep.dat', 'wb').write(out)
EOF
fail=0
for m in rep:1mb rep:1mb+lzma rep:2mb:32 rep:4mb+tor:3 rep:512kb; do
  rm -rf r.arc out
  "$ARC" a -m$m r.arc rep.dat >/dev/null 2>&1 || { echo "ARC_FAIL $m"; fail=1; continue; }
  "$UNARC" t r.arc >/dev/null 2>&1; t=$?
  "$UNARC" x -o+ -dpout r.arc >/dev/null 2>&1; x=$?
  if [[ $t == 0 && $x == 0 ]] && cmp -s rep.dat out/rep.dat; then echo "REP_OK $m ($(stat -c %s r.arc) bytes)"
  else echo "REP_FAIL $m t=$t x=$x"; fail=1; fi
done
[[ $fail == 0 ]] && echo REP_ALL_OK
exit $fail
