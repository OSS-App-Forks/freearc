#!/bin/bash
# Host-side driver for ref-compare.sh (runs on the test host):  bash ~/work/scripts/ref-compare-run.sh
#   env: DEV (dev container with /src), SRCDIR (host dir of that /src), TCIMG (toolchain image), L (log dir),
#        B64DIR (optional dir with the 64-bit arc, unarc, arc.linux.sfx; default: the builds in SRCDIR)
set -u
export CMP=~/work/cmp
S=~/work/scripts
export DEV=${DEV:-freearc-dev} SRCDIR=${SRCDIR:-$HOME/work/freearc-port}
TCIMG=${TCIMG:-freearc-tc}
L=${L:-$HOME/work/cmp-logs}; rm -rf $L; mkdir -p $L
echo "== build the 64-bit fazip (-O2) from the current port sources"
FZD=${FZD:-/tmp/fzfinal}
docker exec $DEV bash -c "DEST=$FZD OPT=-O2 bash /s/dbg-fazip.sh" || exit 1
export FZ64=$FZD
docker rm -f freearc-cmp64 > /dev/null 2>&1
docker run -d --name freearc-cmp64 -v ~/work/cmp:/cmp -v ~/work/scripts:/s:ro -v $SRCDIR:/src:ro \
  $TCIMG sleep infinity > /dev/null || exit 1
# outputs of earlier runs are root-owned: remove them from inside a container
docker exec freearc-cmp64 bash -c "rm -rf /cmp/out64 /cmp/out32 /cmp/consume.*.log /cmp/corpus /cmp/bin64 /cmp/bin32"
echo "== setup"
bash $S/ref-compare.sh setup || exit 1
echo "== produce (both builds in parallel)"
docker exec freearc-cmp64 bash /s/ref-compare.sh produce 64 > $L/produce64.log 2>&1 &
docker exec freearc-ref32 bash /s/ref-compare.sh produce 32 > $L/produce32.log 2>&1 &
wait
cat $L/produce64.log $L/produce32.log
echo "== consume (cross and self)"
docker exec freearc-cmp64 bash /s/ref-compare.sh consume 64 32 > $L/consume-64-32.log 2>&1 &
docker exec freearc-ref32 bash /s/ref-compare.sh consume 32 64 > $L/consume-32-64.log 2>&1 &
docker exec freearc-cmp64 bash /s/ref-compare.sh consume 64 64 > $L/consume-64-64.log 2>&1 &
docker exec freearc-ref32 bash /s/ref-compare.sh consume 32 32 > $L/consume-32-32.log 2>&1 &
wait
cat $L/consume-*.log
echo "== compare"
bash $S/ref-compare.sh compare > $L/compare.log 2>&1
cat $L/compare.log
