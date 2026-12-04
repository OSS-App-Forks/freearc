#!/bin/bash
# Per-method smoke test of arc (a / t / x + compare), optionally unarc.
#   ARC=/src/Tests/arc UNARC=/src/Unarc/unarc bash smoke2.sh [methods...]
#   env: W (work dir, default /tmp/smoke2 -- never /tmp/s2, that holds the fazip corpus),
#        EXTRA (dir whose files are added to the corpus, e.g. the WAV/BMP files in /tmp/s2/src/d), T (timeout)
# Prints one line per method: method a=<exit> t=<exit> x=<exit> cmp=<ok|BAD> [ut=<exit> u=<exit> ucmp=..] + first error line
set -u
ulimit -f 2000000   # ~2 GB per file: stop runaway writers
ulimit -c 0
ARC=${ARC:-/src/Tests/arc}
UNARC=${UNARC:-}
W=${W:-/tmp/smoke2}
[[ $W == /tmp/s2 ]] && { echo "refusing W=/tmp/s2 (fazip corpus)"; exit 1; }
T=${T:-300}
rm -rf "$W"; mkdir -p "$W/src/d"; cd "$W/src"
seq 1 200000 > d/nums.txt
head -c 300000 /dev/urandom > d/rand.bin
cp /bin/ls d/ls.bin
# some highly-compressible English-ish text
for i in $(seq 1 3000); do echo "The quick brown fox $i jumps over the lazy dog; lorem ipsum dolor sit amet $((i*7))."; done > d/text.txt
# real source text (mixed symbols, exercises PPMd with a large alphabet)
cat /src/*.hs 2>/dev/null | head -c 400000 > d/src.txt
if [[ -n ${EXTRA:-} ]]; then
  for f in "$EXTRA"/*.wav "$EXTRA"/*.bmp "$EXTRA"/raw16s.bin; do [[ -f $f ]] && cp "$f" d/; done
fi
methods=("$@")
[[ ${#methods[@]} -eq 0 ]] && methods=(-m0 -m1 -m2 -m3 -m4 -m5 -mx -mppmd -mlzma -mtor)
for m in "${methods[@]}"; do
  tag=$(printf %s "$m" | tr -c 'A-Za-z0-9_.=-' '_')
  rm -rf ../xo ../xu ../t.arc
  timeout $T $ARC a $m ../t.arc d > ../a_$tag.log 2>&1; ea=$?
  timeout $T $ARC t ../t.arc > ../t_$tag.log 2>&1; et=$?
  mkdir -p ../xo; (cd ../xo && timeout $T $ARC x -y ../t.arc > ../x_$tag.log 2>&1); ex=$?
  if diff -r d ../xo/d > /dev/null 2>&1; then cmp=ok; else cmp=BAD; fi
  line="$m a=$ea t=$et x=$ex cmp=$cmp"
  if [[ -n $UNARC ]]; then
    timeout $T $UNARC t ../t.arc > ../ut_$tag.log 2>&1; eut=$?
    mkdir -p ../xu; (cd ../xu && timeout $T $UNARC x -o+ ../t.arc > ../u_$tag.log 2>&1); eu=$?
    if diff -r d ../xu/d > /dev/null 2>&1; then ucmp=ok; else ucmp=BAD; fi
    line="$line ut=$eut u=$eu ucmp=$ucmp"
  fi
  err=$(cat ../a_$tag.log ../t_$tag.log ../x_$tag.log ../ut_$tag.log ../u_$tag.log 2>/dev/null | grep -iE "error|can't|cannot|fail|nil value|segment|abort|bad_alloc" | sort -u | head -2 | tr '\n' '|')
  sz=$(stat -c %s ../t.arc 2>/dev/null || echo -)
  echo "$line size=$sz ${err:+ERR: $err}"
done
