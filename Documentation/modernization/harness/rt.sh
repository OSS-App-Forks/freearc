#!/bin/bash
# Quick round-trip of a few fazip raw-mode methods with error messages shown.
#   bash /s/rt.sh "lz4 lz4:hc lz4:b64k" "text.txt s16.wav"
# Lines start with "== " (ok) or "!! " (mismatch / nonzero exit / sanitizer report).
FZ=${FZ:-/tmp/dbgfz/Compression/_Examples/fazip.exe}
D=${D:-/tmp/s2/src/d}
export ASAN_OPTIONS=${ASAN_OPTIONS:-detect_leaks=0}
ulimit -f 4000000; ulimit -c 0
W=${W:-/tmp/rt}; rm -rf $W; mkdir -p $W; cd $W
n=0; bad=0
for m in $1; do
  for f in $2; do
    timeout 120 "$FZ" -i1 "compress:$m" "$D/$f" c > lc 2>&1; ec=$?
    timeout 120 "$FZ" -i1 "decompress:$m" c d > ld 2>&1; ed=$?
    r=$(cmp "$D/$f" d 2>&1 | head -1); [[ -z $r ]] && r=ok
    tag="=="
    if [[ $r != ok || $ec != 0 || $ed != 0 ]] || grep -qE "AddressSanitizer|runtime error:" lc ld; then
      tag="!!"; bad=$((bad+1)); cat lc ld > "$W/fail.$bad.log"
    fi
    n=$((n+1))
    echo "$tag $m $f: c=$ec d=$ed $(stat -c %s "$D/$f")->$(stat -c %s c 2>/dev/null) : $r $(grep -m1 -E 'ERROR: AddressSanitizer|runtime error:' lc ld | head -c 200) $(grep -vE '^ *$' lc | grep -v Sanitizer | head -2 | tr '\n\r' '  ' | head -c 200)"
    rm -f c d
  done
done
echo "rt total=$n bad=$bad"
