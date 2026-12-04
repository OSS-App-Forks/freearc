#!/bin/bash
# Robustness check: decompress truncated / bit-flipped raw streams and make sure
# the decoder terminates (no hang).  Crashes are recorded, not fatal.
#   METHODS="grzip 4x4:b512k:grzip" FILES="text.txt s16.wav" bash /s/corrupt.sh
FZ=${FZ:-/tmp/dbgfz/Compression/_Examples/fazip.exe}
D=${D:-/tmp/s2/src/d}
T=${T:-20}
METHODS=${METHODS:-"grzip 4x4:b512k:grzip 4x4:tor:3 4x4:b1m:lzma lzma tor:5 ppmd lzp dict rep lz4 mm tta delta dispack"}
FILES=${FILES:-"text.txt s16.wav"}
ulimit -f 2000000; ulimit -c 0
W=${W:-/tmp/corrupt}; rm -rf $W; mkdir -p $W; cd $W || exit 1
hang=0; crash=0; asan=0; total=0
export ASAN_OPTIONS=${ASAN_OPTIONS:-detect_leaks=0:allocator_may_return_null=1}
for m in $METHODS; do
  for f in $FILES; do
    timeout 60 "$FZ" -i1 "compress:$m" "$D/$f" c >/dev/null 2>&1 || { echo "SKIP $m $f: compress failed"; continue; }
    sz=$(stat -c %s c)
    variants="trunc50 trunc10 trunc100b"
    for k in 1 2 3 4 5; do variants="$variants flip$k"; done
    for v in $variants; do
      case $v in
        trunc50)  head -c $((sz/2)) c > b ;;
        trunc10)  head -c $((sz/10)) c > b ;;
        trunc100b) head -c 100 c > b ;;
        flip*)    cp c b
                  k=${v#flip}
                  # deterministic pseudo-random offsets spread over the stream
                  off=$(( (sz * (k*37 % 100)) / 100 ))
                  [[ $off -ge $sz ]] && off=$((sz-1))
                  printf "\\x$(printf %02x $(( (k*73+11) & 255 )))" | dd of=b bs=1 seek=$off conv=notrunc 2>/dev/null ;;
      esac
      timeout -s KILL $T "$FZ" -i1 "decompress:$m" b o > lo 2>&1; rc=$?
      total=$((total+1))
      tag=ok
      case $rc in
        137) tag=HANG; hang=$((hang+1)) ;;
        139|134|136|135) tag=CRASH; crash=$((crash+1)) ;;
      esac
      if grep -qE "AddressSanitizer|runtime error:" lo; then
        tag=ASAN; asan=$((asan+1)); cp lo $W/asan.$asan.log; cp b $W/asan.$asan.bad
        echo "   asan: $m $f $v -> $W/asan.$asan.log: $(grep -m1 -E 'ERROR: AddressSanitizer|runtime error:' lo)"
      fi
      echo "$tag $m $f $v: rc=$rc $(head -c 150 lo | tr '\n\r' '  ')"
      rm -f o
    done
    rm -f c b
  done
done
echo "total=$total hang=$hang crash=$crash asan=$asan"
