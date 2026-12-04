#!/bin/bash
# Cross-check of the 64-bit port against the 32-bit reference build (c7ce7a7 + minimal build fixes,
# see mkref32.py).  Data are exchanged through $CMP (~/work/cmp on the test host, mounted at /cmp in both
# containers).  The stream/archive format must be byte-identical and each build must read the other's output.
#   host:       CMP=~/work/cmp bash ref-compare.sh setup        # fixed corpus + binaries of both builds
#   container:  bash /s/ref-compare.sh produce 64|32            # fazip raw streams, arc archives, SFX
#   container:  bash /s/ref-compare.sh consume 64 32            # 64-bit binaries unpack the 32-bit outputs, etc.
#   host:       CMP=~/work/cmp bash ref-compare.sh compare      # byte comparison of both sets of outputs
set -u
CMP=${CMP:-/cmp}
FILES="ls.bin text.txt rand.bin nums.txt src.txt s16.wav m8.wav s24.wav f32.wav raw16s.bin bmp24.bmp"

# Explicit codec parameters, so that no memory-dependent default can make the two builds choose differently
FZM=(
  lzma lzma:max lzma:ultra lzma:fast lzma:a0 lzma:d1m lzma:d16m:mfbt2 lzma:mfhc4 lzma:d8m:fb128:mc64 lzma:lc8:lp0:pb0
  ppmd ppmd:2:1mb ppmd:4:8mb ppmd:8:64mb ppmd:16:192mb ppmd:12:4mb ppmd:6:24mb:r1
  tor tor:1 tor:2 tor:3 tor:4 tor:5 tor:6 tor:7 tor:8 tor:9 tor:10 tor:11 tor:12 tor:5:c3 tor:7:h16m
  lzp lzp:h18 lzp:64:24 lzp:1mb:16:h20
  grzip grzip:m1 grzip:m2 grzip:m3 grzip:m4 grzip:m4:b1m:t4 grzip:l:h20 grzip:a grzip:s grzip:d grzip:p
  grzip:h29 grzip:l2 grzip:l32 grzip:l32766 grzip:b64k grzip:b8m grzip:m3:s:d:a
  dict dict:p dict:128kb:75% rep rep:32mb rep:2mb:32 rep:512kb
  delta mm mm:r0 mm:d1 mm:2*16 mm:1*8 tta tta:m1
  dispack exe lz4 lz4:hc lz4:b64k lz4:hc:b4m
  4x4:tor:3 4x4:b1m:lzma 4x4:b512k:grzip 4x4:ppmd 4x4:t2:lzma 4x4:t1:ppmd 4x4:delta 4x4:mm
  # parameters that the port deliberately rejects or clamps (documented differences)
  grzip:h30 grzip:l32767 mm:r1
)
EXPECTED_DIFF=" grzip:h30 grzip:l32767 mm:r1 "
# 4x4 over a method without dictionary: the reference silently writes an empty stream (fixed in the port)
REF_BUG=" 4x4:ppmd 4x4:t1:ppmd 4x4:delta 4x4:mm -m4x4:ppmd "
# exceed the 32-bit address space of the reference build (can't allocate memory)
MEM32=" grzip:h29 tor:9 tor:10 "

# arc command lines (the profiles -mN may legitimately depend on the memory limits of the build)
ARCM=(
  "-m0" "-m1" "-m2" "-m3" "-m4" "-m5" "-m6" "-m7" "-m8" "-m9" "-mx"
  "-m1x" "-m2x" "-m3x" "-m4x" "-m5x" "-m9x" "-m3d" "-m1xx" "-m4xx"
  "-mppmd" "-mppmd:8:192mb" "-mlzma" "-mlzma:max" "-mtor" "-mtor:3" "-mlzp" "-mgrzip" "-mdict" "-mrep"
  "-mdelta" "-mmm" "-mtta" "-mwav" "-mbmp" "-m4x4:lzma" "-m4x4:tor" "-mlz4" "-mlz4hc" "-mxlz4" "-mdispack"
  "-mexe+lzma" "-mrep+lzma" "-mdict+lzp+ppmd" "-m4x4:ppmd"
  "-m4 -s-" "-m5 -s10f" "-m3 -mt1" "-m4 -rr4%" "-m2 --archive-comment=hello" "-m5 -lc200 -ld200" "-m9 -lc1000 -ld1000"
)
ENC=("aes" "blowfish" "twofish" "serpent" "aes+serpent")

cfg() {
  # each build uses its own configuration (identical files: config/ is unchanged by the port)
  mkdir -p ~/.FreeArc /etc/FreeArc && cp /src/config/arc.ini /src/config/arc.groups /etc/FreeArc/ || exit 1
}
other() { [ "$1" = 64 ] && echo 32 || echo 64; }

setup() {
  set -e
  mkdir -p $CMP/corpus $CMP/bin64 $CMP/bin32
  rm -rf $CMP/corpus/d
  docker cp ${DEV:-freearc-dev}:/tmp/s2/src/d $CMP/corpus/d
  mkdir -p $CMP/corpus/d/sub/deeper $CMP/corpus/d/emptydir
  printf 'hello\n' > $CMP/corpus/d/sub/a.txt
  : > $CMP/corpus/d/sub/empty.dat
  head -c 100000 $CMP/corpus/d/text.txt > $CMP/corpus/d/sub/deeper/x.bin
  printf 'utf-8 name\n' > "$CMP/corpus/d/sub/ünï_файл_名.txt"
  chmod -R u+rwX,go+rX $CMP/corpus
  find $CMP/corpus/d -exec touch -h -d "2020-01-02 03:04:05" {} +
  # 64-bit: the current port build (compile-O2 + Unarc "make unix", or the binaries in $B64DIR) and an -O2 fazip of the same sources
  R=${SRCDIR:-$HOME/work/freearc-port}
  if [ -n "${B64DIR:-}" ]; then cp $B64DIR/arc $B64DIR/unarc $B64DIR/arc.linux.sfx $CMP/bin64/
  else cp $R/Tests/arc $R/Unarc/unarc $R/Unarc/arc.linux.sfx $CMP/bin64/; fi
  docker cp ${DEV:-freearc-dev}:${FZ64:-/tmp/fzrel5}/Compression/_Examples/fazip.exe $CMP/bin64/fazip
  # 32-bit: the reference build
  F=~/work/freearc-ref32
  cp $F/Tests/arc $F/Unarc/unarc $F/Unarc/arc.linux.sfx $CMP/bin32/
  cp $F/Compression/_Examples/fazip.exe $CMP/bin32/fazip
  chmod 755 $CMP/bin64/* $CMP/bin32/*
  for b in $CMP/bin64/* $CMP/bin32/*; do echo "$b: ELF class $(od -An -tu1 -j4 -N1 $b | tr -d ' ') $(stat -c %s $b) bytes"; done
  echo "corpus: $(find $CMP/corpus/d -type f | wc -l) files, $(du -sb $CMP/corpus/d | cut -f1) bytes"
}

produce() {
  local T=$1 O=$CMP/out$1 X; X=$(other $T)
  local ARC=$CMP/bin$T/arc FZ=$CMP/bin$T/fazip
  ulimit -c 0; ulimit -f 4000000
  rm -rf $O; mkdir -p $O/fz $O/arc $O/enc $O/sfx $O/log || exit 1
  cfg
  echo "== produce $T ($(getconf LONG_BIT)-bit userland)"
  local i=0 j=0 f m rc opts ae hp
  : > $O/fz.index
  for m in "${FZM[@]}"; do
    i=$((i+1))
    for f in $FILES; do
      timeout 300 $FZ -i1 "compress:$m" $CMP/corpus/d/$f $O/fz/$i.$f > $O/log/fz.$i.$f 2>&1; rc=$?
      printf '%s\t%s\t%s\t%s\n' $i $f "$m" $rc >> $O/fz.index
    done
  done
  echo "fazip: $(wc -l < $O/fz.index) streams, $(awk -F'\t' '$4!=0' $O/fz.index | wc -l) nonzero exits"
  cd $CMP/corpus || exit 1
  : > $O/arc.index
  set -f
  for opts in "${ARCM[@]}"; do
    j=$((j+1))
    timeout 900 $ARC a $opts $O/arc/$j.arc d > $O/log/arc.$j 2>&1; rc=$?
    timeout 120 $ARC lt $O/arc/$j.arc 2>&1 | sed "s|$O|OUT|g" > $O/arc/$j.lt
    printf '%s\t%s\t%s\n' $j "$opts" $rc >> $O/arc.index
  done
  set +f
  echo "arc: $(wc -l < $O/arc.index) archives, $(awk -F'\t' '$3!=0' $O/arc.index | wc -l) nonzero exits"
  # encrypted archives (random salt/IV: checked by cross-extraction only)
  : > $O/enc.index; j=0
  for ae in "${ENC[@]}"; do
    for hp in "" "-hp"; do
      j=$((j+1))
      timeout -k 20 300 $ARC a -m4 -psecret $hp -ae=$ae $O/enc/$j.arc d > $O/log/enc.$j 2>&1; rc=$?
      printf '%s\t%s\t%s\n' $j "-ae=$ae $hp" $rc >> $O/enc.index
    done
  done
  echo "enc: $(wc -l < $O/enc.index) archives, $(awk -F'\t' '$3!=0' $O/enc.index | wc -l) nonzero exits"
  # SFX built by this arc with the OTHER build's SFX module (run by the other build in "consume")
  timeout -k 20 300 $ARC a -m4 -sfx$CMP/bin$X/arc.linux.sfx $O/sfx/for$X.sfx d > $O/log/sfx 2>&1; rc=$?
  chmod +x $O/sfx/for$X.sfx 2>/dev/null
  echo "sfx: for$X.sfx exit=$rc"
  chmod -R go+rX $O
}

consume() {
  local T=$1 S=$2 I=$CMP/out$2
  local ARC=$CMP/bin$T/arc UNARC=$CMP/bin$T/unarc FZ=$CMP/bin$T/fazip
  local W=/tmp/consume.$T.$S L=$CMP/consume.$T-reads-$S.log
  ulimit -c 0; ulimit -f 4000000
  rm -rf $W; mkdir -p $W || exit 1
  cfg
  local ok=0 bad=0 i f m e j opts r
  note() { if [ "$1" = OK ]; then ok=$((ok+1)); else bad=$((bad+1)); fi; echo "$*" >> $L; }
  ( cd $CMP/corpus && find d -type f -printf '%P %T@\n' | sed 's/\.[0-9]*$//' | sort ) > $W/times.ref
  : > $L
  echo "== consume: $T-bit binaries read the $S-bit outputs" | tee -a $L
  # fazip raw streams
  while IFS=$'\t' read -r i f m e; do
    [ "$e" = 0 ] || continue
    rm -f $W/out
    timeout 300 $FZ -i1 "decompress:$m" "$I/fz/$i.$f" $W/out > $W/l 2>&1; r=$?
    if [ $r = 0 ] && cmp -s $W/out $CMP/corpus/d/$f; then note OK fz "$m" $f
    else note FAIL fz "$m" $f "rc=$r $(head -c 150 $W/l | tr '\n\r' '  ')"; fi
  done < $I/fz.index
  echo "fazip done: ok=$ok bad=$bad" | tee -a $L
  # arc archives: arc t/x and unarc t/x, contents and file times must match the corpus
  check_x() {  # $1=label $2=dir
    if ! diff -r $CMP/corpus/d $2/d > $W/diff 2>&1; then echo "content: $(head -c 150 $W/diff | tr '\n' ' ')"; return; fi
    ( cd $2 && find d -type f -printf '%P %T@\n' | sed 's/\.[0-9]*$//' | sort ) > $W/times.x
    cmp -s $W/times.ref $W/times.x || { echo "mtimes: $(diff $W/times.ref $W/times.x | head -2 | tr '\n' ' ')"; return; }
    echo ok
  }
  arcs() {  # $1=index $2=dir $3...=extra options (password)
    local idx=$1 dir=$2; shift 2
    while IFS=$'\t' read -r j opts e; do
      [ "$e" = 0 ] || continue
      local a=$I/$dir/$j.arc
      timeout -k 20 300 $ARC t "$@" $a > $W/l 2>&1; r=$?
      [ $r = 0 ] && note OK "$dir-arc-t" "$opts" || note FAIL "$dir-arc-t" "$opts" "rc=$r $(grep -iE 'error' $W/l | head -1)"
      rm -rf $W/xa; timeout -k 20 300 $ARC x -y "$@" -dp$W/xa $a > $W/l 2>&1; r=$?; c=$(check_x arc $W/xa)
      [ $r = 0 ] && [ "$c" = ok ] && note OK "$dir-arc-x" "$opts" || note FAIL "$dir-arc-x" "$opts" "rc=$r $c"
      timeout -k 20 300 $UNARC t "$@" $a > $W/l 2>&1; r=$?
      [ $r = 0 ] && note OK "$dir-unarc-t" "$opts" || note FAIL "$dir-unarc-t" "$opts" "rc=$r $(grep -iE 'error' $W/l | head -1)"
      rm -rf $W/xu; timeout -k 20 300 $UNARC x -o+ "$@" -dp$W/xu $a > $W/l 2>&1; r=$?; c=$(check_x unarc $W/xu)
      [ $r = 0 ] && [ "$c" = ok ] && note OK "$dir-unarc-x" "$opts" || note FAIL "$dir-unarc-x" "$opts" "rc=$r $c"
    done < $I/$idx
  }
  arcs arc.index arc
  arcs enc.index enc -psecret
  # SFX made by the other build's arc with this build's SFX module
  if [ "$T" = "$S" ]; then
    echo "SKIP sfx (self-consume: the SFX of out$S was made for the other build)" >> $L
  elif [ -x $I/sfx/for$T.sfx ]; then
    rm -rf $W/xs; mkdir -p $W/xs
    (cd $W/xs && timeout 300 $I/sfx/for$T.sfx -t > $W/l 2>&1); r=$?
    [ $r = 0 ] && note OK sfx-t for$T.sfx || note FAIL sfx-t for$T.sfx "rc=$r"
    (cd $W/xs && timeout 300 $I/sfx/for$T.sfx -x -y > $W/l 2>&1); r=$?; c=$(check_x sfx $W/xs)
    [ $r = 0 ] && [ "$c" = ok ] && note OK sfx-x for$T.sfx || note FAIL sfx-x for$T.sfx "rc=$r $c"
  else
    note FAIL sfx missing
  fi
  echo "consume $T<-$S: ok=$ok fail=$bad" | tee -a $L
  grep '^FAIL' $L | head -40
}

compare() {
  local A=$CMP/out64 B=$CMP/out32
  echo "== fazip raw streams (64-bit port vs 32-bit reference)"
  local same=0 diff=0 ediff=0 both=0 x
  while IFS=$'\t' read -r i f m e; do
    e2=$(awk -F'\t' -v i=$i -v f=$f '$1==i && $2==f {print $4}' $B/fz.index)
    x=""; [[ $EXPECTED_DIFF == *" $m "* ]] && x=" (expected)"
    [[ $REF_BUG == *" $m "* ]] && x=" (reference bug: empty 4x4 stream)"
    [[ $MEM32 == *" $m "* ]] && x=" (32-bit address space)"
    if [ "$e" = 0 ] && [ "$e2" = 0 ]; then
      if cmp -s $A/fz/$i.$f $B/fz/$i.$f; then same=$((same+1))
      else diff=$((diff+1)); echo "DIFF $m $f: $(stat -c %s $A/fz/$i.$f) vs $(stat -c %s $B/fz/$i.$f) bytes, $(cmp $A/fz/$i.$f $B/fz/$i.$f 2>&1 | head -1 | sed 's/.*differ: //')$x"; fi
    elif [ "$e" = "$e2" ]; then both=$((both+1)); echo "BOTHFAIL $m $f: exit $e ($(head -c 100 $A/log/fz.$i.$f | tr '\n\r' '  '))"
    else ediff=$((ediff+1)); echo "EXIT $m $f: 64-bit exit=$e, 32-bit exit=$e2$x  [64: $(head -c 100 $A/log/fz.$i.$f | tr '\n\r' '  ')] [32: $(head -c 100 $B/log/fz.$i.$f | tr '\n\r' '  ')]"; fi
  done < $A/fz.index
  echo "fazip: same=$same diff=$diff exit-differs=$ediff both-fail=$both"
  echo "== arc archives (fixed corpus and mtimes)"
  same=0; diff=0; ediff=0
  while IFS=$'\t' read -r j opts e; do
    e2=$(awk -F'\t' -v j=$j '$1==j {print $3}' $B/arc.index)
    if [ "$e" = 0 ] && [ "$e2" = 0 ]; then
      if cmp -s $A/arc/$j.arc $B/arc/$j.arc; then same=$((same+1)); echo "same $opts ($(stat -c %s $A/arc/$j.arc) bytes)"
      else diff=$((diff+1)); echo "DIFF $opts: $(stat -c %s $A/arc/$j.arc) vs $(stat -c %s $B/arc/$j.arc) bytes"
           [[ $REF_BUG == *" $opts "* ]] && echo "     (reference bug: empty 4x4 stream)"
           diff $A/arc/$j.lt $B/arc/$j.lt | grep '^[<>]' | head -6 | sed 's/^/     /'; fi
    else ediff=$((ediff+1)); echo "EXIT $opts: 64-bit exit=$e, 32-bit exit=$e2"; fi
  done < $A/arc.index
  echo "arc: same=$same diff=$diff exit-differs=$ediff"
  echo "== cross-extraction"
  for l in $CMP/consume.*.log; do tail -1 $l; grep -c '^FAIL' $l | sed 's/^/   FAIL lines: /'; done
}

case ${1:-} in
  setup) setup ;;
  produce) produce $2 ;;
  consume) consume $2 $3 ;;
  compare) compare ;;
  *) echo "usage: $0 setup | produce 64|32 | consume 64|32 64|32 | compare"; exit 2 ;;
esac
