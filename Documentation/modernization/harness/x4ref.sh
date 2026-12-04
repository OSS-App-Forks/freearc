#!/bin/bash
# The 32-bit reference build reads the outputs of x4verify.sh, and its 4x4 streams for methods WITH a dictionary
# must stay byte-identical to the port's (runs inside freearc-ref32).   bash /s/x4ref.sh   (env: I)
I=${I:-/cmp/x4v}
FZ=/src/Compression/_Examples/fazip.exe ARC=/src/Tests/arc UNARC=/src/Unarc/unarc
ulimit -c 0; ulimit -f 4000000
mkdir -p ~/.FreeArc /etc/FreeArc && cp /src/config/arc.ini /src/config/arc.groups /etc/FreeArc/ || exit 1
W=/tmp/x4ref; rm -rf $W; mkdir -p $W || exit 1
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "OK   $*"; }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
echo "== 32-bit ($(getconf LONG_BIT)-bit userland) decodes the port's fazip streams; identical bytes for dictionary methods"
while IFS=$'\t' read -r i f m e; do
  [ "$e" = 0 ] || continue
  rm -f $W/out
  timeout 300 $FZ -i1 "decompress:$m" $I/fz/$i.$f $W/out > $W/l 2>&1; r=$?
  if [ $r = 0 ] && cmp -s $W/out $I/w/src/$f; then ok "fz-decode $m $f"
  else bad "fz-decode $m $f rc=$r $(head -c 120 $W/l | tr '\n\r' '  ')"; fi
  case "$m" in
    4x4:lzma|4x4:tor:3|4x4:lzp|4x4:b1m:lzma|4x4:t2:lzma|4x4:b1m:ppmd|4x4:b8m:ppmd)
      [ $f = big.bin ] && case "$m" in 4x4:lzp|4x4:grzip) continue;; esac
      rm -f $W/c; timeout 300 $FZ -i1 "compress:$m" $I/w/src/$f $W/c > $W/l 2>&1; r=$?
      if [ $r = 0 ] && cmp -s $W/c $I/fz/$i.$f; then ok "fz-identical $m $f"
      else bad "fz-identical $m $f rc=$r $(cmp $W/c $I/fz/$i.$f 2>&1 | head -1)"; fi;;
  esac
done < $I/fz.index
echo "== 32-bit arc/unarc read the port's archives"
while IFS=$'\t' read -r j opts e; do
  [ "$e" = 0 ] || continue
  a=$I/arc/$j.arc
  timeout 300 $ARC t $a > $W/l 2>&1; rt=$?
  rm -rf $W/xa; timeout 300 $ARC x -y -dp$W/xa $a > $W/l2 2>&1; rx=$?
  cx=$(diff -r $I/w/src $W/xa/src 2>&1 | head -1)
  timeout 300 $UNARC t $a > $W/l3 2>&1; ru=$?
  rm -rf $W/xu; timeout 300 $UNARC x -o+ -dp$W/xu $a > $W/l4 2>&1; rux=$?
  cu=$(diff -r $I/w/src $W/xu/src 2>&1 | head -1)
  if [ $rt = 0 ] && [ $rx = 0 ] && [ -z "$cx" ] && [ $ru = 0 ] && [ $rux = 0 ] && [ -z "$cu" ]; then ok "arc-read $opts"
  else bad "arc-read $opts t=$rt x=$rx $cx unarc-t=$ru unarc-x=$rux $cu $(grep -ihE error $W/l $W/l2 $W/l3 $W/l4 | head -2 | tr '\n' ' ')"; fi
done < $I/arc.index
echo "x4ref: pass=$pass fail=$fail"
