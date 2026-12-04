#!/bin/bash
# Re-verification of the committed modernize-64bit tree on the test host.  The tree is exported with
#   git archive modernize-64bit | ssh <test-host> "tar -x -C ~/work/freearc-final"
# and everything below is built from that export only:
#   - runtime images freearc-final (Debian trixie, GCC 14) and freearc-final-ubuntu (Ubuntu 24.04, GCC 13)
#     with the docker-test.sh runtime checks (as root and as uid 4242 without a home directory);
#   - toolchain image freearc-final-tc + container freearc-final-dev (/src = copy of the export) for the
#     test builds (dev-build, ASan/UBSan unarc and fazip, -O2 fazip).
#   nohup bash ~/work/scripts/final-verify.sh > ~/work/final-logs/final-verify.out 2>&1 &
set -u
ulimit -c 0
F=~/work/freearc-final; FS=~/work/final-src; S=~/work/scripts; L=~/work/final-logs
mkdir -p $L
[ -f $F/Dockerfile ] || { echo "missing $F"; exit 1; }
t0=$(date +%s)
step() { echo "== $(date -u +%H:%M:%S) (+$(( ($(date +%s) - t0) / 60 ))m) $*"; }
X() { docker exec freearc-final-dev bash -c "ulimit -c 0; $*"; }

step "1. runtime images + runtime tests (Debian and Ubuntu in parallel)"
SRC=$F BASE=debian:trixie-slim TAG=freearc-final timeout -k 30 5400 bash $S/docker-test.sh > $L/docker-final.log 2>&1 &
P1=$!
SRC=$F BASE=ubuntu:24.04 TAG=freearc-final-ubuntu timeout -k 30 5400 bash $S/docker-test.sh > $L/docker-final-ubuntu.log 2>&1 &
P2=$!
wait $P1; echo "docker-test debian exit=$?"

step "2. toolchain image, dev container, test builds"
timeout -k 30 3600 docker build --target toolchain -t freearc-final-tc $F > $L/tc-build.log 2>&1; echo "toolchain image exit=$?"
docker rm -f freearc-final-dev > /dev/null 2>&1
if [ -e $FS ]; then docker run --rm -v ~/work:/w debian:trixie rm -rf /w/final-src; fi
cp -a $F $FS || exit 1
docker run -d --name freearc-final-dev -v $FS:/src -v $S:/s freearc-final-tc sleep infinity > /dev/null || exit 1
docker exec freearc-dev tar -C /tmp -cf - s2/src | docker exec -i freearc-final-dev tar -C /tmp -xf -
X "ls /tmp/s2/src/d | wc -l"
X "apt-get update -qq > /dev/null && apt-get install -y -qq --no-install-recommends python3 > /dev/null; python3 --version"
X "bash /s/dev-build.sh all" > $L/dev-build.log 2>&1; echo "dev-build exit=$?"; cat $L/dev-build.log
X "for b in /src/Tests/arc /src/Unarc/unarc /src/Unarc/*.sfx; do echo \"\$b: \$(readelf -lW \$b | grep GNU_STACK | awk '{print \$7}')\"; done"
# the shipped binaries (for ref-compare) and a reproducibility check against the dev build
rm -rf ~/work/final-bin; mkdir -p ~/work/final-bin
cid=$(docker create freearc-final)
docker cp $cid:/usr/local/bin/arc ~/work/final-bin/arc
docker cp $cid:/usr/local/bin/unarc ~/work/final-bin/unarc
docker cp $cid:/usr/local/lib/FreeArc/freearc.sfx ~/work/final-bin/arc.linux.sfx
docker rm $cid > /dev/null
for p in arc:Tests/arc unarc:Unarc/unarc arc.linux.sfx:Unarc/arc.linux.sfx; do
  b=${p%%:*}; d=${p#*:}
  if cmp -s ~/work/final-bin/$b $FS/$d; then echo "image $b == dev build"; else echo "image $b != dev build ($(stat -c %s ~/work/final-bin/$b) vs $(stat -c %s $FS/$d) bytes)"; fi
done
wait $P2; echo "docker-test ubuntu exit=$?"

step "3. test jobs (A: smoke/det/verify3/x4, B: unarc fuzz, C: matrices + ref-compare)"
( X "bash /s/smoke-all.sh" > $L/smoke-all.log 2>&1; echo "A smoke-all exit=$?"
  X "ARC=/src/Tests/arc SRC=/tmp/smoke2p/src/d bash /s/det2.sh" > $L/det2.log 2>&1; echo "A det2 exit=$?"
  X "bash /s/verify3.sh" > $L/verify3.log 2>&1; echo "A verify3 exit=$?"
  X "FZ=/tmp/fzrel/Compression/_Examples/fazip.exe bash /s/x4verify.sh" > $L/x4verify.log 2>&1; echo "A x4verify exit=$?"
  step "A done" ) &
PA=$!
( X "JOBS=12 SEED=14 SKIP_FAZIP=1 bash /s/final-checks.sh" > $L/final-checks.log 2>&1; echo "B final-checks exit=$?"
  step "B done" ) &
PB=$!
( for w in final final-ubuntu final-user; do
    timeout -k 30 3600 bash $S/mx-run.sh $w full > $L/mx-$w.log 2>&1; echo "C mx $w exit=$?"
  done
  timeout -k 30 1800 bash $S/mx-extra.sh final full "-mppmd:16:192mb" > $L/mx-final-extra.log 2>&1; echo "C mx final extra exit=$?"
  R64=~/work/mx/final-full/arcs U64=~/work/mx/final-ubuntu-full/arcs IMG=freearc-final bash $S/cmp-arcs.sh > $L/cmp-arcs.log 2>&1
  echo "C cmp-arcs exit=$?"
  cp ~/work/cmp/consume.*.log ~/work/cmp-logs/ 2>/dev/null
  DEV=freearc-final-dev SRCDIR=$FS TCIMG=freearc-final-tc L=$L/cmp B64DIR=~/work/final-bin \
    timeout -k 60 7200 bash $S/ref-compare-run.sh > $L/ref-compare.log 2>&1; echo "C ref-compare exit=$?"
  step "C done" ) &
PC=$!
wait $PA $PB $PC

step "4. summary"
for f in docker-final docker-final-ubuntu; do echo "-- $f"; grep -E "^(build exit|fails=|FAIL|freearc)" $L/$f.log; done
for d in ~/work/mx/final-full ~/work/mx/final-ubuntu-full ~/work/mx/user/final-user-full ~/work/mx/final-full-extra; do
  echo "-- $d: PASS=$(grep -c ' PASS ' $d/summary.txt) other=$(grep -vc ' PASS ' $d/summary.txt)"; grep -v ' PASS ' $d/summary.txt
done
echo "-- cmp-arcs"; grep -vE "^DIFF-ubuntu" $L/cmp-arcs.log | tail -8
echo "-- smoke-all"; grep -E "^(==|FAIL|BAD)|exit=|fails=|rt total|total=" $L/smoke-all.log | head -80
echo "-- det2"; tail -6 $L/det2.log
echo "-- verify3"; grep -E "^(==|!!|BAD|rt total|total=|PASS|FAIL)|asan|perturb" $L/verify3.log | head -60
echo "-- x4verify"; tail -5 $L/x4verify.log
echo "-- final-checks"; tail -25 $L/final-checks.log
echo "-- ref-compare"; grep -E "^(fazip:|arc:|consume|   FAIL|DIFF|EXIT)" $L/ref-compare.log | grep -vE "^(DIFF|EXIT) " | head -20
step "final-verify done"
