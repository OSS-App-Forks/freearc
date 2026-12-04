#!/bin/bash
# Check that the OutputByteStream anchor fix in Compression/Tornado/EntropyCoder.cpp keeps tor:N output byte-identical.
# Runs inside freearc-dev: builds fazip (makefile flags) from /src = "new", and from a copy with the fix reverted = "old",
# compresses with both and compares, then decompresses the new output and compares with the original file.
#   bash /s/tor-anchor.sh            (env: D = data dir, FILES, METHODS)
set -u
D=${D:-/tmp/s2/src/d}; FILES=${FILES:-"rand.bin text.txt s16.wav bmp24.bmp raw16s.bin nums.txt ls.bin f32.wav"}
METHODS=${METHODS:-"tor:1 tor:2 tor:3 tor:4 tor:5 tor:6 tor:7 tor:8 tor:9 tor:10 tor:11 tor:12"}
N=/tmp/fzn; O=/tmp/fzo; TN=/tmp/out/fzn; TO=/tmp/out/fzo
mk() { local dir=$1 T=$2; shift 2; (cd $dir && make TEMPDIR=$T "$@") > $T.$(basename $dir).log 2>&1 || { echo "FAIL $dir"; tail -5 $T.$(basename $dir).log; return 1; }; }
rm -rf $N $O $TN $TO; cp -a /src $N && mkdir -p $TN && cp $N/unix-common.mak $N/common.mak || exit 1
mk $N/Compression $TN $TN/Common.o $TN/CompressionLibrary.o & pids="$!"
for d in LZ4 LZP REP Delta MM Tornado Dict DisPack PPMD GRZip LZMA2 External 4x4 CLS; do mk $N/Compression/$d $TN & pids="$pids $!"; done
fail=0; for p in $pids; do wait $p || fail=1; done; [ $fail = 0 ] || { echo BUILD_FAIL; exit 1; }
mk $N/Compression/_Examples $TN fazip.exe || exit 1
cp -a $N $O && cp -a $TN $TO || exit 1
sed -i -e '/anchor = NULL;    \/\/ only LZ77_ByteCoder/d' -e 's/if (anchor)  anchor -= n; /anchor -= n; /' $O/Compression/Tornado/EntropyCoder.cpp
grep -q "if (anchor)" $O/Compression/Tornado/EntropyCoder.cpp && { echo "REVERT_FAIL"; exit 1; }
rm -f $O/Compression/_Examples/fazip.exe; mk $O/Compression/Tornado $TO && mk $O/Compression/_Examples $TO fazip.exe || exit 1
FN=$N/Compression/_Examples/fazip.exe; FO=$O/Compression/_Examples/fazip.exe
W=/tmp/tor-anchor; rm -rf $W; mkdir -p $W; cd $W || exit 1
n=0; bad=0
for m in $METHODS; do for f in $FILES; do
  timeout 120 $FN -i1 "compress:$m" "$D/$f" cn >/dev/null 2>&1; a=$?
  timeout 120 $FO -i1 "compress:$m" "$D/$f" co >/dev/null 2>&1; b=$?
  timeout 120 $FN -i1 "decompress:$m" cn dn >/dev/null 2>&1; c=$?
  same=$(cmp -s cn co && echo same || echo DIFF); rt=$(cmp -s dn "$D/$f" && echo rt-ok || echo RT-BAD)
  n=$((n+1)); [[ $a$b$c == 000 && $same == same && $rt == rt-ok ]] || { bad=$((bad+1)); echo "!! $m $f: rc=$a/$b/$c $same $rt"; }
  rm -f cn co dn
done; done
echo "tor-anchor: $n cases, $bad bad"; [ $bad = 0 ] && echo TOR_ANCHOR_OK
