#!/bin/bash
# Uninitialised-memory / determinism check for fazip raw-mode codecs.
# Every method is compressed three times: with plain malloc, and with glibc filling every
# malloc'ed block with 0x5a resp. 0xa5 (glibc.malloc.perturb).  The three outputs must be
# identical, and decompression (also run with perturbed malloc) must give back the input.
#   bash /s/perturb.sh "methods" "files"   (files are in $D)
FZ=${FZ:-/tmp/dbgfz/Compression/_Examples/fazip.exe}
D=${D:-/tmp/s2/src/d}
TO=${TO:-120}
ulimit -f 4000000; ulimit -c 0
W=${W:-/tmp/perturb}; rm -rf $W; mkdir -p $W; cd $W
pass=0; fail=0
for m in $1; do
  for f in $2; do
    timeout $TO "$FZ" -i1 "compress:$m" "$D/$f" c0 > l0 2>&1; e0=$?
    GLIBC_TUNABLES=glibc.malloc.perturb=165 timeout $TO "$FZ" -i1 "compress:$m" "$D/$f" c1 > l1 2>&1; e1=$?
    GLIBC_TUNABLES=glibc.malloc.perturb=90  timeout $TO "$FZ" -i1 "compress:$m" "$D/$f" c2 > l2 2>&1; e2=$?
    GLIBC_TUNABLES=glibc.malloc.perturb=204 timeout $TO "$FZ" -i1 "decompress:$m" c1 d > ld 2>&1; ed=$?
    det=same
    cmp -s c0 c1 || det="c0!=c1@$(cmp c0 c1 2>&1 | sed -n "s/.*char \([0-9]*\).*/\1/p")"
    cmp -s c0 c2 || det="$det c0!=c2@$(cmp c0 c2 2>&1 | sed -n "s/.*char \([0-9]*\).*/\1/p")"
    rt=ok; cmp -s "$D/$f" d || rt="BAD($(cmp "$D/$f" d 2>&1 | head -1 | cut -c1-60))"
    if [[ $e0$e1$e2$ed == 0000 && $det == same && $rt == ok ]]; then st=PASS; pass=$((pass+1)); else st=FAIL; fail=$((fail+1)); fi
    echo "$st $m $f: rc=$e0$e1$e2$ed size=$(stat -c %s c0 2>/dev/null) det=$det rt=$rt $(cat l0 l1 l2 ld | tr '\n\r' '  ' | cut -c1-120)"
    rm -f c0 c1 c2 d
  done
done
echo "perturb summary: PASS=$pass FAIL=$fail"
