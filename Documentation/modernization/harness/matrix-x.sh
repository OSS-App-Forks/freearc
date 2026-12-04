#!/bin/bash
# Method matrix test for FreeArc builds.
# Usage: matrix.sh [quick|full]   (env: ARC, UNARC, OUT, NO_MKDIR_FREEARC=1)
#   GEN_ONLY=1 OUT=dir matrix.sh full   -> only generate the corpus (fixed mtimes) in dir/src/corpus
#   CORPUS_SRC=dir/src/corpus ...       -> use such a pre-generated corpus (same bytes for every build)
# For every method: arc a -> arc t -> arc x (+compare) -> unarc t -> unarc x (+compare)
set -u
MODE=${1:-quick}
ARC=${ARC:-arc}
UNARC=${UNARC:-unarc}
OUT=${OUT:-/tmp/matrix}
rm -rf "$OUT"; mkdir -p "$OUT/src"; cd "$OUT/src" || exit 1   # corpus in $OUT/src/corpus, extraction into $OUT/xo, $OUT/xu
[ -n "${NO_MKDIR_FREEARC:-}" ] || mkdir -p ~/.FreeArc 2>/dev/null

# ---------- deterministic corpus ----------
if [ -n "${CORPUS_SRC:-}" ]; then
  cp -a "$CORPUS_SRC" corpus || exit 1
else
mkdir -p corpus/text corpus/bin "corpus/dir with spaces" corpus/empty_dir
seq 1 300000 > corpus/text/nums.txt
for i in $(seq 1 3000); do echo "The quick brown fox $i jumps over the lazy dog; lorem ipsum dolor sit amet $((i*7919 % 1000))"; done > corpus/text/prose.txt
python3 - <<'EOF'
import random, struct, math
r = random.Random(12345)
open('corpus/bin/rand.bin','wb').write(bytes(r.getrandbits(8) for _ in range(400000)))
open('corpus/bin/zeros.bin','wb').write(b'\0'*1000000)
# repetitive data with long-distance matches (exercises rep/srep-like filters)
block = bytes(r.getrandbits(8) for _ in range(200000))
open('corpus/bin/repeats.bin','wb').write(block + bytes(r.getrandbits(8) for _ in range(300000)) + block + block[:100000])
# 16-bit stereo PCM WAV (exercises mm/tta)
n = 200000
pcm = b''.join(struct.pack('<hh', int(8000*math.sin(i/20.0)), int(6000*math.sin(i/31.0))) for i in range(n))
hdr = b'RIFF' + struct.pack('<I', 36+len(pcm)) + b'WAVEfmt ' + struct.pack('<IHHIIHH', 16, 1, 2, 44100, 44100*4, 4, 16) + b'data' + struct.pack('<I', len(pcm))
open('corpus/bin/sound.wav','wb').write(hdr + pcm)
# 24-bit BMP (exercises mm/delta)
w, h = 300, 200
img = b''
for y in range(h):
    rowb = bytearray()
    for x in range(w):
        rowb += bytes(((x*3+y)&255, (x+y*2)&255, (x^y)&255))
    while len(rowb) % 4: rowb += b'\0'
    img += bytes(rowb)
bmp = b'BM' + struct.pack('<IHHI', 54+len(img), 0, 0, 54) + struct.pack('<IiiHHIIiiII', 40, w, h, 1, 24, 0, len(img), 2835, 2835, 0, 0)
open('corpus/bin/picture.bmp','wb').write(bmp + img)
# table-like binary records (exercises delta)
open('corpus/bin/table.bin','wb').write(b''.join(struct.pack('<IIf', i, i*3+7, i*0.5) for i in range(60000)))
EOF
cp /bin/ls corpus/bin/ls.exe 2>/dev/null; cp /bin/bash corpus/bin/bash.elf 2>/dev/null
: > corpus/text/empty.txt
echo "file in dir with spaces" > "corpus/dir with spaces/a file.txt"
echo "unicode name" > "corpus/text/юникод-ñ-日本.txt"

if [ "$MODE" = full ]; then
  python3 -c "
import random
r=random.Random(7)
words=[ ''.join(chr(97+r.randrange(26)) for _ in range(r.randrange(2,9))) for _ in range(5000)]
open('corpus/text/big.txt','w').write(' '.join(r.choice(words) for _ in range(3000000)))
"
fi
fi
if [ -n "${GEN_ONLY:-}" ]; then
  find corpus -exec touch -h -d "2020-01-02 03:04:05" {} +
  echo "corpus: $OUT/src/corpus ($(find corpus -type f | wc -l) files, $(du -sb corpus | cut -f1) bytes)"; exit 0
fi

# ---------- methods (one array element = one test case; words = arc options) ----------
CASES_QUICK=(-m0 -m1 -m2 -m3 -m4 -m5 -m6 -m9 -mx -mstoring -mlzma -mtor:3 -mppmd -mlz4 -mrep+lzma -mdelta+lzma "-mexe+lzma")
CASES_FULL=("${CASES_QUICK[@]}" -m7 -m8 -m1x -m2x -m3x -m4x -m5x -m6x -m7x -m8x -m9x
  -mlzma:max -mlzma:mfbt4:d64m -mppmd:o16:m192 -mlzp -mlzp+ppmd -mgrzip -mgrzip:m4
  -mtor:1 -mtor:5 -mtor:7 -mtor:9 -mtor:11 -mtor:12 -mtor:16 -mlz4:hc
  -mrep:1g+tor -mdict+lzp+ppmd -mmm+tor -mdispack+lzma -m4x4:lzma -m4x4:tor:3 -m4x4:ppmd
  -mtta -mmm+tta "-mx -s-" "-m4 -s-" "-m4 -s1m" )

CASES=("${CASES_QUICK[@]}")
[ "$MODE" = full ] && CASES=("${CASES_FULL[@]}")
# matrix-x.sh: CASES_ONLY="case1|case2|..." runs only these cases (no encryption section)
if [ -n "${CASES_ONLY:-}" ]; then IFS='|' read -ra CASES <<< "$CASES_ONLY"; fi

: > "$OUT/summary.txt"
run_case () {   # $1=label  rest=arc options
  local label="$1"; shift
  local a="$OUT/arcs/$(echo "$label" | tr -c 'A-Za-z0-9_.+-' '_').arc"
  mkdir -p "$OUT/arcs" "$OUT/logs"
  local log="$OUT/logs/$(basename "$a").log"
  local r_add r_t r_x r_cmp r_ut r_ux r_ucmp
  rm -f "$a"
  (cd "$OUT/src" && timeout -k 30 600 $ARC a "$a" "$@" corpus) >"$log" 2>&1; r_add=$?
  timeout -k 30 600 $ARC t "$a" "${PWOPT[@]}" >>"$log" 2>&1; r_t=$?
  rm -rf "$OUT/xo"; mkdir "$OUT/xo"; (cd "$OUT/xo" && timeout -k 30 600 $ARC x "$a" "${PWOPT[@]}" >>"$log" 2>&1); r_x=$?
  diff -rq "$OUT/src/corpus" "$OUT/xo/corpus" >>"$log" 2>&1 && r_cmp=ok || r_cmp=DIFF
  timeout -k 30 600 $UNARC t "$a" "${UPWOPT[@]}" >>"$log" 2>&1; r_ut=$?
  rm -rf "$OUT/xu"; mkdir "$OUT/xu"; (cd "$OUT/xu" && timeout -k 30 600 $UNARC x "$a" "${UPWOPT[@]}" >>"$log" 2>&1); r_ux=$?
  diff -rq "$OUT/src/corpus" "$OUT/xu/corpus" >>"$log" 2>&1 && r_ucmp=ok || r_ucmp=DIFF
  local sz=$(stat -c %s "$a" 2>/dev/null || echo -)
  local verdict=PASS
  [ "$r_add$r_t$r_x$r_ut$r_ux" = "00000" ] && [ $r_cmp = ok ] && [ $r_ucmp = ok ] || verdict=FAIL
  printf "%-26s %-4s size=%-9s add=%-3s t=%-3s x=%-3s cmp=%-4s | unarc t=%-3s x=%-3s cmp=%-4s\n" \
         "$label" "$verdict" "$sz" "$r_add" "$r_t" "$r_x" "$r_cmp" "$r_ut" "$r_ux" "$r_ucmp" | tee -a "$OUT/summary.txt"
}

PWOPT=(); UPWOPT=()
for c in "${CASES[@]}"; do
  # shellcheck disable=SC2086
  run_case "$c" $c
done

# encryption
PWOPT=(-psecret); UPWOPT=(-psecret)
if [ -z "${CASES_ONLY:-}" ]; then
run_case "enc-default"        -m3 -psecret
run_case "enc-aes"            -m3 -psecret -ae=aes
fi
if [ "$MODE" = full ] && [ -z "${CASES_ONLY:-}" ]; then
  run_case "enc-blowfish"       -m3 -psecret -ae=blowfish
  run_case "enc-twofish"        -m3 -psecret -ae=twofish
  run_case "enc-serpent"        -m3 -psecret -ae=serpent
  run_case "enc-aes+serpent"    -m3 -psecret -ae=aes+serpent
  run_case "enc-hp-headers"     -m3 -hpsecret
fi
PWOPT=(); UPWOPT=()
echo "---"
echo "TOTAL: $(grep -c ' PASS ' $OUT/summary.txt) PASS, $(grep -c ' FAIL ' $OUT/summary.txt) FAIL"
