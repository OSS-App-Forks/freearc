#!/bin/bash
# Final verification inside freearc-dev (unarc hardening):
#  1. rebuild the ASan+UBSan unarc from /src;  2. ASan+UBSan fazip round trips of the codecs touched by the unarc work;
#  3. ASan+UBSan unarc fuzz campaign (known benign UBSan classes suppressed via /s/ubsan.supp), then triage of saved cases.
#   bash /s/final-checks.sh            (env: SEED, ITER, SYNTH, NOBUILD=1, SKIP_FAZIP=1, SKIP_FUZZ=1)
set -u
SEED=${SEED:-10}; K=/tmp/fuzz-keep$SEED
echo "== 1. ASan unarc build"; bash /s/unarc-asan.sh || exit 1
if [ -z "${SKIP_FAZIP:-}" ]; then
  echo "== 2. ASan fazip build"
  DEST=/tmp/asanfz-m OPT="-O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer" LDX="-fsanitize=address,undefined" bash /s/dbg-fazip.sh || exit 1
  UBSAN_OPTIONS=print_stacktrace=1 FZ=/tmp/asanfz-m/Compression/_Examples/fazip.exe W=/tmp/rt-m bash /s/rt.sh \
    "tor tor:1 tor:2 tor:3 tor:5 tor:7 tor:9 tor:11 tor:12 4x4:tor 4x4:b256k:tor:3 delta rep rep:64m" \
    "rand.bin text.txt s16.wav bmp24.bmp raw16s.bin f32.wav nums.txt" | grep -E "^(!!|rt total)"
fi
[ -n "${SKIP_FUZZ:-}" ] && exit 0
echo "== 3. ASan unarc fuzz campaign SEED=$SEED"
export UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1:abort_on_error=1:color=never:suppressions=/s/ubsan.supp
# Same as the fuzz-unarc.sh default; also needed by the "unarc t" input check in fuzz-run.sh (LeakSanitizer reports the
# process-lifetime COMMAND buffers at exit, so without detect_leaks=0 every input archive would be skipped)
export ASAN_OPTIONS=abort_on_error=1:detect_leaks=0:allocator_may_return_null=1:symbolize=1:color=never
rm -rf $K
UNARC=/tmp/asan-unarc/unarc KEEP=$K SEED=$SEED ITER=${ITER:-150} SYNTH=${SYNTH:-300} \
  METHODS="-m1 -m2 -m3 -m4 -mppmd -mlzma -m0 -mx -mrep:256kb -mdelta -m4x4:tor -m4x4:lzma -m4x4:b512k:grzip -mtor:5 -mtor:11 -mtor:3" \
  timeout 2700 bash /s/fuzz-run.sh 2>&1 | grep -vE "^fuzz-unarc: input [0-9]+ =" | tail -40
if ls $K/*.txt >/dev/null 2>&1; then echo "== triage $K"; NOBUILD=1 bash /s/unarc-asan.sh $K; fi
echo "== final-checks done"
