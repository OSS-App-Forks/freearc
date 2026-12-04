#!/bin/bash
# Method matrix (matrix.sh) for every build on identical pre-generated corpora (runs on the test host).
#   bash ~/work/scripts/mx-run.sh <port|port-ubuntu|port-user|final|final-ubuntu|final-user|ref> <quick|full>
# Results: ~/work/mx/<which>-<mode>/summary.txt (port-user: ~/work/mx/user/port-user-<mode>/)
set -u
WHICH=${1:?which}; MODE=${2:-quick}
MX=~/work/mx; mkdir -p $MX/user; chmod 777 $MX/user
C=~/work/mcorpus-$MODE
[ -d $C/src/corpus ] || { echo "missing corpus $C"; exit 1; }
VOLS=(-v ~/work/scripts:/s:ro -v $C:/mc:ro -v $MX:/out)
M="bash /s/matrix.sh $MODE"
case $WHICH in
  port)        docker run --rm "${VOLS[@]}" --user 0:0 freearc-port bash -c "ulimit -c 0; CORPUS_SRC=/mc/src/corpus OUT=/out/port-$MODE $M" ;;
  port-ubuntu) docker run --rm "${VOLS[@]}" --user 0:0 freearc-port-ubuntu bash -c "ulimit -c 0; CORPUS_SRC=/mc/src/corpus OUT=/out/port-ubuntu-$MODE $M" ;;
  port-user)   # unprivileged user without a home directory: config from /etc/FreeArc, no ~/.FreeArc
               docker run --rm "${VOLS[@]}" --user 4242:4242 -e HOME=/nonexistent freearc-port bash -c \
                 "ulimit -c 0; NO_MKDIR_FREEARC=1 CORPUS_SRC=/mc/src/corpus OUT=/tmp/mx $M; rc=\$?; D=/out/user/port-user-$MODE; rm -rf \$D; mkdir -p \$D && cp -r /tmp/mx/summary.txt /tmp/mx/logs \$D/; exit \$rc" ;;
  final)        docker run --rm "${VOLS[@]}" --user 0:0 freearc-final bash -c "ulimit -c 0; CORPUS_SRC=/mc/src/corpus OUT=/out/final-$MODE $M" ;;
  final-ubuntu) docker run --rm "${VOLS[@]}" --user 0:0 freearc-final-ubuntu bash -c "ulimit -c 0; CORPUS_SRC=/mc/src/corpus OUT=/out/final-ubuntu-$MODE $M" ;;
  final-user)   docker run --rm "${VOLS[@]}" --user 4242:4242 -e HOME=/nonexistent freearc-final bash -c \
                 "ulimit -c 0; NO_MKDIR_FREEARC=1 CORPUS_SRC=/mc/src/corpus OUT=/tmp/mx $M; rc=\$?; D=/out/user/final-user-$MODE; rm -rf \$D; mkdir -p \$D && cp -r /tmp/mx/summary.txt /tmp/mx/logs \$D/; exit \$rc" ;;
  ref)         [ -d ~/work/cmp/mcorpus-$MODE ] || cp -a $C ~/work/cmp/ || exit 1
               docker exec freearc-ref32 bash -c "ulimit -c 0; mkdir -p /etc/FreeArc && cp /src/config/arc.ini /src/config/arc.groups /etc/FreeArc/; CORPUS_SRC=/cmp/mcorpus-$MODE/src/corpus ARC=/src/Tests/arc UNARC=/src/Unarc/unarc OUT=/cmp/mx-ref-$MODE $M" ;;
  *) echo "unknown: $WHICH"; exit 1 ;;
esac
