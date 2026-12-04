#!/bin/bash
# Does arc's output depend on uninitialised memory or on run-to-run state?
# Archive one fixed corpus several times, with and without glibc malloc perturbation, and compare the bytes.
#   ARC=/src/Tests/arc SRC=/tmp/smoke2p/src/d bash det2.sh [methods...]
set -u
ulimit -f 2000000
ulimit -c 0
ARC=${ARC:-/src/Tests/arc}
SRC=${SRC:-/tmp/smoke2p/src/d}
W=${W:-/tmp/det2}
rm -rf "$W"; mkdir -p "$W/d"; cd "$W" || exit 1
cp -p "$SRC"/* d/ || exit 1
methods=("$@")
[[ ${#methods[@]} -eq 0 ]] && methods=(-m1 -m5 -m9 -m5x -mx)
for m in "${methods[@]}"; do
  tag=$(printf %s "$m" | tr -c 'A-Za-z0-9_.=-' '_')
  line="$m:"
  ref=""
  for p in none 165 77 none2; do
    rm -f "o_$tag.$p.arc"
    if [[ $p == none* ]]; then
      env -u GLIBC_TUNABLES timeout 600 "$ARC" a $m "o_$tag.$p.arc" d > "a_$tag.$p.log" 2>&1; e=$?
    else
      GLIBC_TUNABLES=glibc.malloc.perturb=$p timeout 600 "$ARC" a $m "o_$tag.$p.arc" d > "a_$tag.$p.log" 2>&1; e=$?
    fi
    sz=$(stat -c %s "o_$tag.$p.arc" 2>/dev/null || echo -)
    if [[ -z $ref ]]; then ref="o_$tag.$p.arc"; st=ref
    elif cmp -s "$ref" "o_$tag.$p.arc"; then st=same
    else st=DIFF; fi
    line="$line $p(e=$e sz=$sz $st)"
  done
  echo "$line"
done
echo "== det2 done"
