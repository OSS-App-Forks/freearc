#!/bin/bash
# Extra matrix cases (matrix-x.sh with CASES_ONLY) for one build, same corpora as mx-run.sh.
#   bash ~/work/scripts/mx-extra.sh <port|port-ubuntu|port-user|final|ref> <quick|full> "case1|case2"
# Results: ~/work/mx/<which>-<mode>-extra/summary.txt (port-user: ~/work/mx/user/..., ref: ~/work/cmp/mx-ref-<mode>-extra)
set -u
WHICH=${1:?which}; MODE=${2:-full}; CASES_ONLY=${3:?cases}
MX=~/work/mx; mkdir -p $MX/user; chmod 777 $MX/user
C=~/work/mcorpus-$MODE
[ -d $C/src/corpus ] || { echo "missing corpus $C"; exit 1; }
VOLS=(-v ~/work/scripts:/s:ro -v $C:/mc:ro -v $MX:/out)
M="bash /s/matrix-x.sh $MODE"
E=(-e "CASES_ONLY=$CASES_ONLY")
case $WHICH in
  port)        docker run --rm "${VOLS[@]}" "${E[@]}" --user 0:0 freearc-port bash -c "ulimit -c 0; CORPUS_SRC=/mc/src/corpus OUT=/out/port-$MODE-extra $M" ;;
  final)       docker run --rm "${VOLS[@]}" "${E[@]}" --user 0:0 freearc-final bash -c "ulimit -c 0; CORPUS_SRC=/mc/src/corpus OUT=/out/final-$MODE-extra $M" ;;
  port-ubuntu) docker run --rm "${VOLS[@]}" "${E[@]}" --user 0:0 freearc-port-ubuntu bash -c "ulimit -c 0; CORPUS_SRC=/mc/src/corpus OUT=/out/port-ubuntu-$MODE-extra $M" ;;
  port-user)   docker run --rm "${VOLS[@]}" "${E[@]}" --user 4242:4242 -e HOME=/nonexistent freearc-port bash -c \
                 "ulimit -c 0; NO_MKDIR_FREEARC=1 CORPUS_SRC=/mc/src/corpus OUT=/tmp/mx $M; rc=\$?; D=/out/user/port-user-$MODE-extra; rm -rf \$D; mkdir -p \$D && cp -r /tmp/mx/summary.txt /tmp/mx/logs \$D/; exit \$rc" ;;
  ref)         [ -d ~/work/cmp/mcorpus-$MODE ] || cp -a $C ~/work/cmp/ || exit 1
               docker exec -e "CASES_ONLY=$CASES_ONLY" freearc-ref32 bash -c "ulimit -c 0; mkdir -p /etc/FreeArc && cp /src/config/arc.ini /src/config/arc.groups /etc/FreeArc/; CORPUS_SRC=/cmp/mcorpus-$MODE/src/corpus ARC=/src/Tests/arc UNARC=/src/Unarc/unarc OUT=/cmp/mx-ref-$MODE-extra $M" ;;
  *) echo "unknown: $WHICH"; exit 1 ;;
esac
