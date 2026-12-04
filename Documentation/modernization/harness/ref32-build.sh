#!/bin/bash
# Build the 32-bit reference inside the freearc-ref32 container (/src = ~/work/freearc-ref32).
#   docker exec freearc-ref32 bash /s/ref32-build.sh [hslua|arc|unarc|fazip|all]
cd /src || exit 1
ln -sfn /opt/p7zip_9.04 7zip
what=${1:-all}
L=/src/.buildlogs; mkdir -p $L
echo "== $(uname -m), LONG_BIT=$(getconf LONG_BIT)"
if [[ $what == hslua || $what == all ]]; then
  if ! ghc-pkg list 2>/dev/null | grep -q lua; then
    (cd HsLua && ghc --make Setup.hs -o /tmp/hslua-setup && /tmp/hslua-setup configure && /tmp/hslua-setup build && /tmp/hslua-setup install) \
      > $L/hslua.log 2>&1
    echo "hslua exit=$?"; tail -3 $L/hslua.log
  else
    echo "hslua already installed"
  fi
fi
if [[ $what == arc || $what == all ]]; then
  ./compile-O2 > $L/arc.log 2>&1
  echo "arc exit=$?"
  grep -nE "error|Error" $L/arc.log | grep -v "Compiling Errors" | head -60
  ls -la Tests/arc 2>&1
fi
if [[ $what == unarc || $what == all ]]; then
  (cd Unarc && make unix) > $L/unarc.log 2>&1
  echo "unarc exit=$?"
  grep -nE "error|Error" $L/unarc.log | grep -v "Error 1 (ignored)" | head -40
  ls -la Unarc/unarc Unarc/*.sfx 2>&1
fi
if [[ $what == fazip || $what == all ]]; then
  # same recipe as dbg-fazip.sh (release flags as for /tmp/fzrel*), objects kept apart from arc's
  T=/tmp/out/fazip-ref; rm -rf $T; mkdir -p $T
  cp unix-common.mak common.mak
  M=(TEMPDIR=$T OPT_FLAGS=-O2 DEBUG_FLAGS=-g0)
  ok=1
  (cd Compression && make "${M[@]}") > $L/fz.top.log 2>&1 || { echo "FAIL top"; ok=0; }
  for d in LZ4 LZP REP Delta MM Tornado Dict DisPack PPMD GRZip LZMA2 External 4x4 CLS _Encryption; do
    (cd Compression/$d && make "${M[@]}") > $L/fz.$d.log 2>&1 || { echo "FAIL $d"; grep -nE "error" $L/fz.$d.log | head -10; ok=0; }
  done
  (cd Compression/_Examples && rm -f fazip.exe && make "${M[@]}" fazip.exe) > $L/fz.fazip.log 2>&1 \
    || { echo "FAIL fazip"; tail -20 $L/fz.fazip.log; ok=0; }
  echo "fazip ok=$ok"; ls -la Compression/_Examples/fazip.exe 2>&1
fi
