#!/bin/bash
# Encrypted-archive check for unarc (run inside the freearc-dev container): arc a -p.. -ae=<cipher> then unarc l/t/x + cmp
ARC=${ARC:-/src/Tests/arc}; UNARC=${UNARC:-/src/Unarc/unarc}
W=/tmp/unarc-enc; rm -rf $W; mkdir -p $W/in; cd $W || exit 1
cp /src/readme.txt in/; head -c 300000 /src/Unarc/unarc > in/bin.dat; echo small > in/small.txt
fail=0
for ae in aes aes-128 aes-192 blowfish blowfish-64 serpent twofish-128 aes+serpent twofish+blowfish aes/cfb; do
  for hp in "" "-hp"; do
    rm -rf out t.arc
    $ARC a -m1 -psecret $hp -ae=$ae t.arc in >a.log 2>&1; ra=$?
    $UNARC l -psecret -- t.arc >l.log 2>&1; rl=$?
    $UNARC t -psecret -- t.arc >t.log 2>&1; rt=$?
    $UNARC x -psecret -o+ -dpout -- t.arc >x.log 2>&1; rx=$?
    diff -r in out/in >/dev/null 2>&1; rc=$?
    $UNARC t -pwrong -- t.arc </dev/null >w.log 2>&1; rw=$?
    st=OK; { [ $ra = 0 ] && [ $rl = 0 ] && [ $rt = 0 ] && [ $rx = 0 ] && [ $rc = 0 ] && [ $rw != 0 ] && [ $rw -lt 128 ]; } || { st=FAIL; fail=1; }
    echo "$st ae=$ae $hp: arc=$ra l=$rl t=$rt x=$rx cmp=$rc wrongpwd=$rw ($(tail -1 w.log | tr -d '\r' | cut -c1-60))"
    [ $st = FAIL ] && { tail -2 a.log t.log x.log | cut -c1-200; }
  done
done
[ $fail = 0 ] && echo ENC_ALL_OK || echo ENC_SOME_FAILED
