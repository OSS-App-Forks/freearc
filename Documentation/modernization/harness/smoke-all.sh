#!/bin/bash
# End-to-end smoke test of the freshly built arc / unarc / Linux SFX modules (runs inside freearc-dev).
#   bash /s/smoke-all.sh          (env: ARC, UNARC, ONLY="1 2 ..." to run selected sections)
set -u
ulimit -c 0
export ARC=${ARC:-/src/Tests/arc} UNARC=${UNARC:-/src/Unarc/unarc}
SFXDIR=${SFXDIR:-/src/Unarc}
ONLY=${ONLY:-"1 2 3 4 5 6 7 8 9"}
want() { [[ " $ONLY " == *" $1 "* ]]; }
# Install the configuration the way the Dockerfile does: this enables the $wav/$bmp/$text groups from arc.groups
mkdir -p /etc/FreeArc && cp /src/config/arc.ini /src/config/arc.groups /etc/FreeArc/ || exit 1

if want 1; then
  echo "== 1. unarc-smoke"
  METHODS="-m1 -m2 -m3 -m4 -mppmd -mlzma -m0 -m5 -mx" NOSTACK=1 bash /s/unarc-smoke.sh
fi

if want 2; then
  echo "== 2. smoke2: arc a/t/x + unarc t/x per method (corpus includes WAV/BMP files)"
  M=(-m0 -m1 -m2 -m3 -m4 -m5 -m6 -m9 -mx -m1x -m2x -m3x -m5x -m9x -m3d -m1xx -m4xx
     -mppmd -mppmd:8:1gb -mlzma -mlzma:max -mtor -mtor:3 -mlzp -mgrzip -mdict -mrep -mdelta -mmm -mtta -mwav -mbmp
     -m4x4:lzma -m4x4:tor -mlz4 -mlz4hc -mxlz4 -mdispack -mexe+lzma -mrep+lzma -mdict+lzp+ppmd)
  T=300 W=/tmp/smoke2 EXTRA=/tmp/s2/src/d UNARC=$UNARC bash /s/smoke2.sh "${M[@]}"
fi

if want 3; then
  echo "== 3. smoke2 with glibc malloc perturbation (uninitialised-memory check)"
  GLIBC_TUNABLES=glibc.malloc.perturb=165 T=300 W=/tmp/smoke2p EXTRA=/tmp/s2/src/d UNARC=$UNARC \
    bash /s/smoke2.sh -m1 -m2 -m3 -m4 -m5 -m9 -mx -m5x -mbmp -mwav -mlz4
fi

if want 4; then
  echo "== 4. encrypted archives: arc a/t/x (+ wrong password must fail)"
  W=/tmp/enc-arc; rm -rf $W; mkdir -p $W/in; cd $W || exit 1
  cp /src/readme.txt in/; head -c 200000 /dev/urandom > in/r.bin; seq 1 30000 > in/n.txt
  for ae in aes blowfish twofish serpent aes+serpent; do
    for hp in "" -hp; do
      rm -rf out t.arc
      timeout 120 $ARC a -m4 -psecret $hp -ae=$ae t.arc in > a.log 2>&1; ra=$?
      timeout 120 $ARC t -psecret t.arc > t.log 2>&1; rt=$?
      mkdir out; (cd out && timeout 120 $ARC x -psecret -y ../t.arc > ../x.log 2>&1); rx=$?
      diff -r in out/in > /dev/null 2>&1; rc=$?
      timeout 30 $ARC t -pwrong t.arc < /dev/null > w.log 2>&1; rw=$?
      st=OK; { [ $ra = 0 ] && [ $rt = 0 ] && [ $rx = 0 ] && [ $rc = 0 ] && [ $rw != 0 ] && [ $rw -lt 124 ]; } || st=FAIL
      echo "$st ae=$ae $hp: a=$ra t=$rt x=$rx cmp=$rc wrongpwd=$rw ($(grep -iE 'error|password' w.log | head -1 | tr -d '\r' | cut -c1-70))"
    done
  done
fi

if want 5; then
  echo "== 5. determinism: the same input archived twice must give identical archives"
  W=/tmp/det; rm -rf $W; mkdir -p $W/d; cd $W || exit 1
  cp /tmp/s2/src/d/* d/; touch -d "2020-01-02 03:04:05" d/* d
  for m in -m1 -m2 -m3 -m4 -m5 -m9 -mx -m5x -mbmp -mwav -m4x4:lzma -mlz4; do
    rm -f a1.arc a2.arc
    timeout 300 $ARC a $m a1.arc d > /dev/null 2>&1; e1=$?
    timeout 300 $ARC a $m a2.arc d > /dev/null 2>&1; e2=$?
    if cmp -s a1.arc a2.arc; then r=same; else r="DIFF($(cmp a1.arc a2.arc 2>&1 | head -1))"; fi
    echo "$m: exit=$e1$e2 size=$(stat -c %s a1.arc 2>/dev/null) $r"
  done
fi

if want 6; then
  echo "== 6. timestamps (container TZ=${TZ:-unset}, date: $(date +%Z))"
  W=/tmp/ts; rm -rf $W; mkdir -p $W/d; cd $W || exit 1
  for spec in "e1980:1980-01-02 00:00:02" "a2001:2001-02-03 04:05:06" "b2037:2037-12-31 23:59:58" "c2040:2040-06-07 08:09:10" "f2100:2100-03-04 05:06:08"; do
    f=${spec%%:*}; t=${spec#*:}; echo "$f" > d/$f; touch -d "$t" d/$f
  done
  timeout 60 $ARC a t.arc d > a.log 2>&1; echo "arc a exit=$?"
  echo "-- arc l:"; timeout 60 $ARC l t.arc 2>&1 | grep -E "e1980|a2001|b2037|c2040|f2100"
  echo "-- unarc l:"; timeout 60 $UNARC l t.arc 2>&1 | grep -E "e1980|a2001|b2037|c2040|f2100"
  mkdir xo xu; (cd xo && timeout 60 $ARC x -y ../t.arc > /dev/null 2>&1); (cd xu && timeout 60 $UNARC x -o+ ../t.arc > /dev/null 2>&1)
  for f in e1980 a2001 b2037 c2040 f2100; do
    o=$(stat -c %Y d/$f); a=$(stat -c %Y xo/d/$f 2>/dev/null); u=$(stat -c %Y xu/d/$f 2>/dev/null)
    st=OK; [[ $o == "$a" && $o == "$u" ]] || st=DIFF
    echo "$st $f: orig=$(date -u -d @$o '+%F %T') arc-x=$(date -u -d @${a:-0} '+%F %T') unarc-x=$(date -u -d @${u:-0} '+%F %T')"
  done
fi

if want 7; then
  echo "== 7. Linux SFX modules"
  W=/tmp/sfx; rm -rf $W; mkdir -p $W/d; cd $W || exit 1
  cp /src/readme.txt d/; head -c 100000 /dev/urandom > d/r.bin; seq 1 50000 > d/n.txt; cp /bin/ls d/ls.bin
  # module : method : expectation (ok = must extract, fail = must refuse cleanly: no crash)
  # mini = LZMA/BCJ/Dict/Delta + REP/LZP/PPMD/External; tiny = LZMA/BCJ/Dict/Delta only.
  # -m4 needs grzip (text) and -m1/-m5x need 4x4/tornado, so those must be refused by mini/tiny.
  for spec in "arc.linux.sfx:-m1:ok" "arc.linux.sfx:-m4:ok" "arc.linux.sfx:-mx:ok" "arc.linux.sfx:-m4 -psecret -ae=aes:ok" \
              "arc.linux.sfx:-m2 -psecret -hp:ok" \
              "arc-mini.linux.sfx:-mx:ok" "arc-mini.linux.sfx:-mppmd:ok" "arc-mini.linux.sfx:-mdict+lzp+ppmd:ok" \
              "arc-mini.linux.sfx:-mrep+lzma:ok" "arc-mini.linux.sfx:-m4:fail" "arc-mini.linux.sfx:-m1:fail" \
              "arc-tiny.linux.sfx:-mlzma:ok" "arc-tiny.linux.sfx:-mexe+lzma:ok" "arc-tiny.linux.sfx:-mdelta+lzma:ok" \
              "arc-tiny.linux.sfx:-m4:fail" "arc-tiny.linux.sfx:-m5x:fail"; do
    mod=${spec%%:*}; rest=${spec#*:}; m=${rest%:*}; exp=${rest##*:}
    pw=""; [[ $m == *-psecret* ]] && pw=-psecret
    rm -rf out t.sfx
    timeout 120 $ARC a $m -sfx$SFXDIR/$mod t.sfx d > a.log 2>&1; ra=$?
    chmod +x t.sfx 2>/dev/null
    timeout 120 ./t.sfx -t $pw < /dev/null > t.log 2>&1; rt=$?
    timeout 120 ./t.sfx -x -y $pw -dout < /dev/null > x.log 2>&1; rx=$?
    diff -r d out/d > /dev/null 2>&1; rc=$?
    if [[ $exp == ok ]]; then
      st=OK; { [ $ra = 0 ] && [ $rt = 0 ] && [ $rx = 0 ] && [ $rc = 0 ]; } || st=FAIL
    else
      st=OK; { [ $ra = 0 ] && [ $rt != 0 ] && [ $rt -lt 124 ] && [ $rx -lt 124 ]; } || st=FAIL
    fi
    echo "$st $mod [$m] expect=$exp: a=$ra t=$rt x=$rx cmp=$rc $(cat t.log x.log | grep -iE 'error|unsupported|not supported' | head -1 | tr -d '\r' | cut -c1-80)"
  done
  echo "-- help:"; ./t.sfx -h 2>&1 | head -3
fi

if want 8; then
  echo "== 8. unarc suites (codecs / encryption / REP)"
  bash /s/unarc-codecs.sh > /tmp/suite-codecs.log 2>&1; echo "codecs exit=$?"; grep -E "FAIL|CODECS_" /tmp/suite-codecs.log | head -20
  bash /s/unarc-enc.sh > /tmp/suite-enc.log 2>&1; echo "enc exit=$? OK-lines=$(grep -cE '^OK' /tmp/suite-enc.log)"
  grep -E "^FAIL|ENC_" /tmp/suite-enc.log | head -20
  bash /s/unarc-rep.sh > /tmp/suite-rep.log 2>&1; echo "rep exit=$?"; tail -4 /tmp/suite-rep.log
fi

if want 9; then
  echo "== 9. 7z.so lookup: never from the current directory, quiet when absent"
  W=/tmp/so; rm -rf $W; mkdir -p $W/d $W/Codecs $W/Formats; cd $W || exit 1
  echo hello > d/a.txt
  # a "library" whose constructor leaves a marker file when it gets dlopen()ed
  printf '%s\n' '#include <stdio.h>' '#include <stdlib.h>' \
    '__attribute__((constructor)) static void planted(void) {' \
    '  const char *f = getenv("SO_MARKER"); FILE *o = f ? fopen(f, "a") : NULL;' \
    '  if (o) { fputs("loaded\n", o); fclose(o); } }' > m.c
  gcc -shared -fPIC -o 7z.so m.c && cp 7z.so Codecs/x.so && cp 7z.so Formats/y.so || exit 1
  export SO_MARKER=$W/marker
  timeout 60 $ARC a t.arc d > a.log 2>&1; ra=$?
  timeout 60 $ARC l t.arc > l.log 2>&1; rl=$?
  timeout 60 $ARC t t.arc > t.log 2>&1; rt=$?
  if [ -e marker ]; then echo "FAIL: library planted in the current directory was loaded"
  else echo "OK: ./7z.so, ./Codecs/*, ./Formats/* not loaded (a=$ra l=$rl t=$rt)"; fi
  if grep -qi "7z" a.log l.log t.log; then echo "FAIL: 7z warning: $(grep -hi 7z a.log l.log t.log | head -1)"
  else echo "OK: no 7z.so warning without a 7z.so"; fi
  # a 7z.so in the FreeArc library directory is still picked up
  had=0; [ -d ~/.FreeArc ] && had=1
  mkdir -p ~/.FreeArc && cp 7z.so ~/.FreeArc/7z.so
  mkdir e && cd e && cp ../t.arc . || exit 1
  timeout 60 $ARC l t.arc > ../l2.log 2>&1; rl2=$?; cd ..
  if [ -e marker ]; then echo "OK: ~/.FreeArc/7z.so is used (l=$rl2)"; else echo "FAIL: ~/.FreeArc/7z.so not used (l=$rl2)"; fi
  rm -f ~/.FreeArc/7z.so; [ $had = 0 ] && rmdir ~/.FreeArc
  unset SO_MARKER
fi
echo "== smoke-all done"
