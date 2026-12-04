#!/bin/bash
# Byte-compare the method-matrix archives of the 64-bit port builds with the 32-bit original (ref)
#   env R64, U64 (64-bit Debian/Ubuntu matrix archives), R32 (reference), IMG (image that reads the reference's mm+tta archive)
R64=${R64:-$HOME/work/mx/port-full/arcs}; U64=${U64:-$HOME/work/mx/port-ubuntu-full/arcs}; R32=${R32:-$HOME/work/cmp/mx-ref-full/arcs}
IMG=${IMG:-freearc-port}
same=0; diff=0; miss=0
for a in "$R64"/*.arc; do
  b=$(basename "$a")
  case $b in enc-*) continue ;; esac
  if [ ! -f "$R32/$b" ]; then echo "MISSING-in-ref $b"; miss=$((miss+1)); continue; fi
  if cmp -s "$a" "$R32/$b"; then same=$((same+1)); else echo "DIFF $b $(stat -c %s "$a") $(stat -c %s "$R32/$b")"; diff=$((diff+1)); fi
done
echo "port(debian) vs ref32: identical=$same different=$diff missing=$miss (enc-* skipped: random salt)"
s2=0; d2=0
for a in "$R64"/*.arc; do b=$(basename "$a"); case $b in enc-*) continue ;; esac
  if cmp -s "$a" "$U64/$b"; then s2=$((s2+1)); else echo "DIFF-ubuntu $b"; d2=$((d2+1)); fi
done
echo "port(debian) vs port(ubuntu): identical=$s2 different=$d2"
# the ref build's own -mmm+tta archive, read by the 64-bit port's unarc/arc
docker run --rm -v "$R32":/r:ro $IMG bash -c "cd /tmp && unarc t /r/-mmm+tta_.arc | tail -1; echo unarc-rc=\${PIPESTATUS[0]}; arc t /r/-mmm+tta_.arc | tail -2; echo arc-rc=\${PIPESTATUS[0]}"
