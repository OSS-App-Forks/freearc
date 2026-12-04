#!/bin/bash
# Runs on the test host: build the port's runtime image with its Dockerfile and test the result.
#   BASE=debian:trixie-slim TAG=freearc-port bash ~/work/scripts/docker-test.sh   (env SRC = source tree)
set -u
BASE=${BASE:-debian:trixie-slim}
TAG=${TAG:-freearc-port}
LOG=~/work/docker-$TAG.log
cd ${SRC:-$HOME/work/freearc-port} || exit 1
echo "== docker build BASE=$BASE TAG=$TAG"
docker build --build-arg BASE=$BASE -t $TAG . > $LOG 2>&1; rc=$?
echo "build exit=$rc"
grep -E "warning:|error:" $LOG | sed 's/^#[0-9]* [0-9.]* //' | sort | uniq -c | sort -rn | head -40
[ $rc = 0 ] || { tail -30 $LOG; exit 1; }
docker image ls $TAG --format '{{.Repository}}:{{.Tag}} {{.Size}}'

# the tests run inside the runtime image, as root and as an unprivileged user without a home directory
INNER=~/work/docker-test-inner-$TAG.sh
cat > $INNER <<'EOF'
set -u
cd /tmp && rm -rf w && mkdir -p w/d && cd w || exit 1
echo "-- id: $(id -u):$(id -g) HOME=${HOME:-unset}"
for b in /usr/local/bin/arc /usr/local/bin/unarc; do
  if ldd $b | grep -q "not found"; then echo "FAIL ldd $b: $(ldd $b | grep 'not found' | tr '\n' ' ')"; else echo "OK ldd $b"; fi
done
ls -la /usr/local/lib/FreeArc /etc/FreeArc /usr/local/share/doc/freearc | grep -v '^total'
cp /usr/local/share/doc/freearc/* d/; cp /usr/local/bin/unarc d/unarc.bin
seq 1 100000 > d/nums.txt; head -c 200000 /dev/urandom > d/rand.bin
fails=0
t() { local name=$1; shift; "$@" > out.log 2>&1; local rc=$?
      if grep -qi "7z" out.log; then echo "FAIL $name: 7z text in output"; fails=$((fails+1)); fi
      if [ $rc = 0 ]; then echo "OK $name"; else echo "FAIL $name rc=$rc: $(grep -iE 'error|fail' out.log | head -1)"; fails=$((fails+1)); fi; }
for m in -m1 -m4 -m5 -mx -mppmd -mlz4 -m4x4:ppmd; do
  rm -rf t.arc xa xu
  t "arc a $m" arc a $m t.arc d
  t "arc t $m" arc t t.arc
  t "arc x $m" arc x -y -dpxa t.arc
  t "cmp arc $m" diff -r d xa/d
  t "unarc t $m" unarc t t.arc
  t "unarc x $m" unarc x -o+ -dpxu t.arc
  t "cmp unarc $m" diff -r d xu/d
done
t "arc a -p (aes)" arc a -m2 -psecret -ae=aes e.arc d
t "arc t -p" arc t -psecret e.arc
t "unarc t -p" unarc t -psecret e.arc
for sfx in "" freearc-mini.sfx freearc-tiny.sfx; do
  rm -rf s.sfx so
  m=-m4; [ -n "$sfx" ] && m=-mlzma
  t "arc a -sfx$sfx $m" arc a $m -sfx$sfx s.sfx d
  chmod +x s.sfx
  t "sfx$sfx -t" ./s.sfx -t
  t "sfx$sfx -x" ./s.sfx -x -y -dso
  t "cmp sfx$sfx" diff -r d so/d
done
# a self-extractor must also find itself when started through $PATH (argv[0] without a slash)
for sfx in "" freearc-mini.sfx freearc-tiny.sfx; do
  rm -rf pbin sp; mkdir -p pbin
  t "arc a -sfx$sfx (PATH)" arc a -mlzma -sfx$sfx pbin/selfx.sfx d
  chmod +x pbin/selfx.sfx
  t "sfx$sfx via PATH -t" env PATH=/tmp/w/pbin:/usr/local/bin:/usr/bin:/bin selfx.sfx -t
  t "sfx$sfx via PATH -x" env PATH=/tmp/w/pbin:/usr/local/bin:/usr/bin:/bin selfx.sfx -x -y -dsp
  t "cmp sfx$sfx PATH" diff -r d sp/d
done
# a solid block that decompresses to less data than the directory promises (archive written by the pre-fix
# 4x4:ppmd) must be reported as an error; builds without the fix decompressed the block again and again forever
if [ -f /broken.arc ]; then
  timeout -k 10 60 arc t /broken.arc > out.log 2>&1; rc=$?
  if [ $rc != 0 ] && [ $rc != 124 ] && [ $rc != 137 ] && grep -q "Data error" out.log; then echo "OK arc t short solid block -> error rc=$rc"
  else echo "FAIL arc t short solid block rc=$rc: $(tail -c 150 out.log | tr '\n' ' ')"; fails=$((fails+1)); fi
else
  echo "FAIL /broken.arc not mounted"; fails=$((fails+1))
fi
echo "fails=$fails"
EOF
for user in root 4242:4242; do
  echo "== runtime tests as $user"
  docker run --rm --user $user -v $INNER:/t.sh:ro -v ~/work/scripts/x4-broken.arc:/broken.arc:ro $TAG bash /t.sh
done
