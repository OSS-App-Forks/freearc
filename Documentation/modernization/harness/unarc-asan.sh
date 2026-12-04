#!/bin/bash
# Triage helper inside freearc-dev: build unarc with ASan+UBSan (-g -O1) from a copy of /src, then optionally
# re-run saved fuzz cases and print the top stack frames, grouped.
#   bash /s/unarc-asan.sh [keepdir]       (keepdir = KEEP dir of fuzz-unarc.sh, e.g. /tmp/fuzz-keep7)
# Env: GRZIP_DIR = replacement Compression/GRZip sources (e.g. while that codec is being edited), NOBUILD=1,
#      UBSAN_OPTIONS (e.g. print_stacktrace=1:halt_on_error=1:suppressions=/s/ubsan.supp to hide the known benign reports).
set -u
O=/tmp/asan-unarc; SRC=$O/src
if [ -z "${NOBUILD:-}" ]; then
  rm -rf $O; mkdir -p $SRC && cp -a /src/Unarc /src/Compression /src/Environment.cpp /src/Environment.h $SRC/ || exit 1
  [ -n "${GRZIP_DIR:-}" ] && cp -a "$GRZIP_DIR"/. $SRC/Compression/GRZip/
  cd $SRC || exit 1
  DEFS="-DFREEARC_UNIX -DFREEARC_INTEL_BYTE_ORDER -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -DFREEARC_DECOMPRESS_ONLY -D_NO_EXCEPTIONS -DUNARC"
  FLAGS="-g -O1 -fsanitize=address,undefined -fno-omit-frame-pointer -fno-exceptions -fno-rtti -w -fno-strict-aliasing -fwrapv"
  C=Compression; objs=""; pids=""
  cc() { local src=$1 o=$O/$2.o; shift 2; objs="$objs $o"; g++ -c $FLAGS $DEFS "$@" -o $o $src > $o.log 2>&1 & pids="$pids $!"; }
  cc Unarc/unarc.cpp unarc -DUNARC_DECRYPTION; cc Environment.cpp Environment; cc $C/Common.cpp Common
  cc $C/CompressionLibrary.cpp CompressionLibrary; cc $C/LZMA2/C_LZMA.cpp C_LZMA; cc $C/LZMA2/C_BCJ.cpp C_BCJ
  cc $C/Dict/C_Dict.cpp C_Dict; cc $C/Delta/C_Delta.cpp C_Delta; cc $C/REP/C_REP.cpp C_REP; cc $C/LZP/C_LZP.cpp C_LZP
  cc $C/PPMD/C_PPMD.cpp C_PPMD; cc $C/External/C_External.cpp C_External; cc $C/MM/C_MM.cpp C_MM; cc $C/MM/C_TTA.cpp C_TTA
  cc $C/Tornado/C_Tornado.cpp C_Tornado; cc $C/GRZip/C_GRZip.cpp C_GRZip; cc $C/4x4/C_4x4.cpp C_4x4
  cc $C/DisPack/C_DisPack.cpp C_DisPack; cc $C/LZ4/C_LZ4.cpp C_LZ4; cc $C/CLS/C_CLS.cpp C_CLS -fexceptions
  cc $C/_Encryption/C_Encryption.cpp C_Encryption -I$C/_Encryption/headers
  fail=0; for p in $pids; do wait $p || fail=1; done
  if [ $fail = 1 ]; then for f in $O/*.o.log; do [ -s $f ] && { echo "== $f"; grep -m5 error $f; }; done; echo ASAN_BUILD_FAIL; exit 1; fi
  g++ $FLAGS $objs -lpthread -lrt -o $O/unarc || { echo ASAN_BUILD_FAIL; exit 1; }
  echo "ASAN_BUILD_OK $O/unarc"
fi
K=${1:-}; [ -z "$K" ] && exit 0
for txt in "$K"/*.txt; do
  arc=${txt%.txt}.arc; id=$(basename "${txt%.txt}")
  cmdline=$(grep -m1 "^command:" "$txt" | sed 's/^command: unarc //'); cmd=${cmdline%% *}
  pw=$(printf "%s" "$cmdline" | grep -oE -- " -p[^ ]+" | head -1)
  out=$(cd /tmp && ASAN_OPTIONS=detect_leaks=0 UBSAN_OPTIONS=${UBSAN_OPTIONS:-print_stacktrace=1:halt_on_error=1} timeout 60 $O/unarc $cmd -cfg- $pw -o+ -dp/tmp/asan-out -- "$arc" </dev/null 2>&1)
  rc=$?
  sig=$(printf "%s\n" "$out" | grep -E "ERROR: AddressSanitizer|runtime error|SUMMARY" | head -1 | sed 's/==[0-9]*==//' | cut -c1-120)
  frames=$(printf "%s\n" "$out" | grep -E "^ +#[0-9]+ " | grep -v -E "libasan|libubsan|asan_|__sanitizer|libc.so" | head -4 | sed -E 's/^ +#[0-9]+ 0x[0-9a-f]+ in //; s#/tmp/asan-unarc/src/##' | cut -c1-90 | tr '\n' '|')
  printf "%s\t%s\t%s\t%s\n" "$rc" "$sig" "$frames" "$id"
done | sort | awk -F'\t' '{k=$1"\t"$2"\t"$3; n[k]++; if(!(k in ex)) ex[k]=$4} END {for (k in n) print n[k]"x\t"k"\te.g. "ex[k]}' | sort -rn
rm -rf /tmp/asan-out
