#!/bin/bash
# Debug build of fazip from a fresh copy of /src (runs inside freearc-dev).
#   OPT="-O0" bash /s/dbg-fazip.sh      -> /tmp/dbgfz/Compression/_Examples/fazip.exe
#   DEST=/tmp/asanfz OPT="-O1 -g -fsanitize=address -fno-omit-frame-pointer" LDX=-fsanitize=address bash /s/dbg-fazip.sh
# Objects go to /tmp/out/<basename DEST> so the normal build in /tmp/out/FreeArc is untouched.
OPT=${OPT:--O0}
DEST=${DEST:-/tmp/dbgfz}
rm -rf $DEST && cp -a /src $DEST || exit 1
cd $DEST && cp unix-common.mak common.mak
T=/tmp/out/$(basename $DEST); rm -rf $T; mkdir -p $T
L=/tmp/$(basename $DEST)
M=(TEMPDIR=$T "OPT_FLAGS=$OPT" DEBUG_FLAGS=-g)
cd Compression
make "${M[@]}" > $L.top.log 2>&1 || echo "FAIL top"
for d in LZ4 LZP REP Delta MM Tornado Dict DisPack PPMD GRZip LZMA2 External 4x4 CLS _Encryption; do
  (cd $d && make "${M[@]}") > $L.$d.log 2>&1 || echo "FAIL $d (see $L.$d.log)"
done
cd _Examples && rm -f fazip.exe && make "${M[@]}" "BUILD_FLAGS=-lstdc++ -lrt -lpthread $LDX" fazip.exe > $L.fazip.log 2>&1 \
  || { echo "FAIL fazip"; tail -20 $L.fazip.log; exit 1; }
ls -la $DEST/Compression/_Examples/fazip.exe
