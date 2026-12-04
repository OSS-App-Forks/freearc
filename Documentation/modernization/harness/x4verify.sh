#!/bin/bash
# Verify the 4x4 default block size fix and the arc "short solid block" hang fix (runs inside freearc-dev).
#   bash /s/x4verify.sh        (env: FZ, ARC, UNARC, D=corpus dir, BROKEN=pre-fix 4x4:ppmd archive, OUT)
# Outputs (streams, archives, inputs) are left in $OUT so that the 32-bit reference can decode them (x4ref.sh).
FZ=${FZ:-/tmp/fzrel6/Compression/_Examples/fazip.exe}
ARC=${ARC:-/src/Tests/arc}
UNARC=${UNARC:-/src/Unarc/unarc}
D=${D:-/tmp/s2/src/d}
BROKEN=${BROKEN:-/s/x4-broken.arc}
OUT=${OUT:-/tmp/x4v}
ulimit -c 0; ulimit -f 4000000
rm -rf $OUT; mkdir -p $OUT/fz $OUT/arc $OUT/w/src $OUT/log || exit 1
cd $OUT/w || exit 1
cp $D/text.txt src/text.txt
# > 2 default (7mb) blocks, so that multi-block streams are exercised
for k in 1 2; do find $D -maxdepth 1 -type f | sort | xargs cat; done > src/big.bin
cp $D/s16.wav src/s16.wav 2>/dev/null
echo "inputs: $(ls -l src | tail -n +2 | awk '{print $NF"="$5}' | tr '\n' ' ')"
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "OK   $*"; }
bad() { fail=$((fail+1)); echo "FAIL $*"; }

echo "== fazip raw streams: compress with the port, decompress with the port"
: > $OUT/fz.index
i=0
for m in 4x4:ppmd 4x4:t1:ppmd 4x4:ppmd:4:8mb 4x4:b1m:ppmd 4x4:b8m:ppmd 4x4:delta 4x4:mm 4x4:tta 4x4:dispack 4x4:exe \
         4x4:lzma 4x4:tor:3 4x4:lzp 4x4:grzip 4x4:b1m:lzma 4x4:t2:lzma; do
  for f in text.txt big.bin s16.wav; do
    [ -f src/$f ] || continue
    i=$((i+1))
    timeout 300 $FZ -i1 "compress:$m" src/$f $OUT/fz/$i.$f > $OUT/log/c.$i 2>&1; rc=$?
    printf '%s\t%s\t%s\t%s\n' $i $f "$m" $rc >> $OUT/fz.index
    sz=$(stat -c %s $OUT/fz/$i.$f 2>/dev/null)
    rm -f out; timeout 300 $FZ -i1 "decompress:$m" $OUT/fz/$i.$f out > $OUT/log/d.$i 2>&1; rd=$?
    if [ $rc = 0 ] && [ $rd = 0 ] && cmp -s out src/$f && [ "${sz:-0}" -gt 64 ]; then ok "fz $m $f ($(stat -c %s src/$f) -> $sz bytes)"
    else bad "fz $m $f c=$rc d=$rd csize=$sz $(head -c 120 $OUT/log/c.$i $OUT/log/d.$i | tr '\n\r' '  ')"; fi
  done
done
# block sizes that don't fit into the int32 block headers must be refused, not silently produce garbage/empty output
timeout 60 $FZ -i1 "compress:4x4:b3g:lzma" src/text.txt $OUT/w/b3g > $OUT/log/b3g 2>&1; rc=$?
[ $rc != 0 ] && [ $rc != 124 ] && ok "fz 4x4:b3g:lzma refused (exit $rc: $(head -c 80 $OUT/log/b3g | tr '\n\r' '  '))" || bad "fz 4x4:b3g:lzma exit=$rc"

echo "== arc archives: arc a/lt/t/x and unarc t/x"
: > $OUT/arc.index
j=0
set -f
for opts in "-m4x4:ppmd" "-m4x4:ppmd:4:8mb" "-m4x4:b1m:ppmd" "-m4x4:delta+lzma" "-m4x4:lzma" "-m4x4:tor" "-mppmd" "-m4x4:ppmd -s-" "-m4x4:ppmd -mt2"; do
  j=$((j+1)); a=$OUT/arc/$j.arc
  timeout 600 $ARC a $opts $a src > $OUT/log/a.$j 2>&1; ra=$?
  printf '%s\t%s\t%s\n' $j "$opts" $ra >> $OUT/arc.index
  timeout 60 $ARC lt $a > $OUT/log/lt.$j 2>&1
  meth=$(grep -m1 -E "^ *Compression method|Method:" $OUT/log/lt.$j | sed 's/^ *//')
  csum=$(grep -E "Compressed bytes" $OUT/log/lt.$j | head -1 | sed 's/^ *//')
  timeout 120 $ARC t $a > $OUT/log/t.$j 2>&1; rt=$?
  rm -rf xa; timeout 120 $ARC x -y -dpxa $a > $OUT/log/x.$j 2>&1; rx=$?
  cx=$(diff -r src xa/src 2>&1 | head -1)
  timeout 120 $UNARC t $a > $OUT/log/ut.$j 2>&1; ru=$?
  rm -rf xu; timeout 120 $UNARC x -o+ -dpxu $a > $OUT/log/ux.$j 2>&1; rux=$?
  cu=$(diff -r src xu/src 2>&1 | head -1)
  if [ $ra = 0 ] && [ $rt = 0 ] && [ $rx = 0 ] && [ -z "$cx" ] && [ $ru = 0 ] && [ $rux = 0 ] && [ -z "$cu" ]; then
    ok "arc $opts ($(stat -c %s $a) bytes) [$meth] [$csum]"
  else
    bad "arc $opts a=$ra t=$rt x=$rx ${cx} unarc-t=$ru unarc-x=$rux ${cu} [$meth] [$csum] $(grep -ihE "error" $OUT/log/*.$j | head -2 | tr '\n' ' ')"
  fi
done
set +f

echo "== short solid block (archive made by the pre-fix 4x4:ppmd: 249,308 bytes stored as 4 compressed bytes)"
if [ -f "$BROKEN" ]; then
  for cmd in t x; do
    rm -rf xb; s=$(date +%s)
    timeout 60 $ARC $cmd -y -dpxb "$BROKEN" > $OUT/log/broken.$cmd 2>&1; r=$?
    e=$(( $(date +%s) - s ))
    msg=$(grep -iE "error" $OUT/log/broken.$cmd | head -1)
    if [ $r != 0 ] && [ $r != 124 ] && [ -n "$msg" ]; then ok "arc $cmd broken archive: exit $r after ${e}s: $msg"
    else bad "arc $cmd broken archive: exit $r after ${e}s (124 = still hangs): $(tail -c 200 $OUT/log/broken.$cmd | tr '\n\r' '  ')"; fi
  done
  timeout 60 $UNARC t "$BROKEN" > $OUT/log/broken.ut 2>&1; r=$?
  [ $r != 0 ] && [ $r != 124 ] && ok "unarc t broken archive: exit $r: $(grep -iE "error|crc" $OUT/log/broken.ut | head -1)" || bad "unarc t broken archive exit=$r"
else
  bad "missing $BROKEN"
fi
chmod -R go+rX $OUT
echo "x4verify: pass=$pass fail=$fail"
