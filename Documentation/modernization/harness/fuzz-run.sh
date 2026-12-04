#!/bin/bash
# Container-side driver for fuzz-unarc.sh: builds sample archives with the port's arc, then fuzzes /src/Unarc/unarc with them.
# Usage: docker exec freearc-dev bash -c "ITER=150 SYNTH=300 bash /s/fuzz-run.sh"
set -u
A=${ARC:-/src/Tests/arc}; export UNARC=${UNARC:-/src/Unarc/unarc}
W=/tmp/fuzz-arcs; rm -rf $W; mkdir -p $W/in; cd $W || exit 1
cp /src/readme.txt in/; cp /src/Unarc/ArcStructure.h in/; head -c 200000 /src/Unarc/unarc > in/bin.dat; mkdir in/sub; echo x > in/sub/x.txt
arcs=""
for m in ${METHODS:--m1 -m2 -m3 -m4 -mppmd -mlzma -m0 -mx}; do
  n=a${m}.arc; $A a $m -r ${ARCOPTS:-} $n in >/dev/null 2>&1 && "$UNARC" t -- $n >/dev/null 2>&1 && arcs="$arcs $W/$n" || echo "skip $m (arc a or unarc t failed)"
done
$A a -m1 -psecret -hp $W/enc.arc in >/dev/null 2>&1 && arcs="$arcs $W/enc.arc"
echo "inputs:$arcs"
command -v python3 >/dev/null || { echo "python3 missing: apt-get install -y python3"; exit 2; }
cd /tmp && PASSWORD=secret bash /s/fuzz-unarc.sh $arcs
