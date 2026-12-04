#!/bin/bash
# Run perturb.sh for several method groups in parallel.
#   OUT=/tmp/perturb-old.txt bash /s/perturb-par.sh
OUT=${OUT:-/tmp/perturb-all.txt}
FILES=${FILES:-"text.txt s16.wav raw16s.bin bmp24.bmp ls.bin rand.bin m8.wav f32.wav"}
G1=${G1:-"grzip grzip:m1 grzip:m2 grzip:m3 grzip:m4 grzip:m1:l2048:a 4x4:b512k:grzip"}
G2=${G2:-"mm mm:d1 mm:2*16 tta tta:m1 tta:2*16 tta:r1 delta dispack070"}
G3=${G3:-"lzp lzp:64m:65:d1m:s16:h20:90% dict dict:p:64m:80% rep rep:96m lz4 lz4:hc"}
G4=${G4:-"ppmd ppmd:8:96m lzma lzma:1m tor:3 tor:7 4x4:tor:3 4x4:b1m:lzma"}
i=0; pids=()
for g in "$G1" "$G2" "$G3" "$G4"; do
  i=$((i+1))
  W=/tmp/perturb$i bash /s/perturb.sh "$g" "$FILES" > /tmp/perturb-g$i.txt 2>&1 &
  pids+=($!)
done
wait "${pids[@]}"
cat /tmp/perturb-g1.txt /tmp/perturb-g2.txt /tmp/perturb-g3.txt /tmp/perturb-g4.txt | grep -v "perturb summary" > "$OUT"
echo "total: PASS=$(grep -c ^PASS "$OUT") FAIL=$(grep -c ^FAIL "$OUT")"
grep ^FAIL "$OUT" | cut -c1-260
