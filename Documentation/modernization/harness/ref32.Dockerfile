# i386 toolchain for the 32-bit REFERENCE build only (test fixture, not part of the deliverable).
# Same as the toolchain stage of the main Dockerfile, except that the GHC binaries are not patchelf'ed
# (patchelf 0.14 corrupts these old i386 binaries: "undefined symbol: , version GLIBC_2.0");
# libgmp.so.3 is provided as a private symlink to libgmp.so.10 and libncurses.so.5 by bookworm's libncurses5.
FROM debian:bookworm-slim
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential ca-certificates curl bzip2 perl \
      libgmp-dev libncurses-dev libncurses5 libcurl4-openssl-dev \
 && rm -rf /var/lib/apt/lists/*
RUN set -eux; mkdir -p /opt/ghc/libexec /opt/ghc/compat; \
    printf '#!/bin/sh\nexec gcc -fno-PIE -no-pie "$@"\n' > /opt/ghc/libexec/gcc-nopie; chmod +x /opt/ghc/libexec/gcc-nopie; \
    ln -s "$(ls /usr/lib/i386-linux-gnu/libgmp.so.10)" /opt/ghc/compat/libgmp.so.3
ENV LD_LIBRARY_PATH=/opt/ghc/compat
ARG GHC_URL=https://downloads.haskell.org/~ghc/6.10.4/ghc-6.10.4-i386-unknown-linux-n.tar.bz2
ARG GHC_SHA256=b276028254090cc89d8b3b3e6b09807b479ae634909f699f906f36290eff0352
RUN set -eux; \
    curl -fsSL -o /tmp/ghc.tar.bz2 "$GHC_URL"; \
    echo "$GHC_SHA256  /tmp/ghc.tar.bz2" | sha256sum -c -; \
    tar xjf /tmp/ghc.tar.bz2 -C /tmp; \
    cd /tmp/ghc-6.10.4; ./configure --prefix=/opt/ghc; make install; \
    cd /; rm -rf /tmp/ghc-6.10.4 /tmp/ghc.tar.bz2; \
    GCCW=/opt/ghc/libexec/gcc-nopie; \
    sed -i "s|-dynload wrapped|-dynload wrapped -pgmc $GCCW -pgma $GCCW -pgml $GCCW|" /opt/ghc/bin/ghc-6.10.4; \
    grep -q -- "-pgml $GCCW" /opt/ghc/bin/ghc-6.10.4; \
    /opt/ghc/bin/ghc --version
ENV PATH=/opt/ghc/bin:$PATH
ARG P7ZIP_URL=https://downloads.sourceforge.net/project/p7zip/p7zip/9.04/p7zip_9.04_src_all.tar.bz2
ARG P7ZIP_SHA256=ddfbb6795a14bcab1f9622096fe9385c239b43c3f6a9a80d85021849f738f9ab
RUN set -eux; \
    curl -fsSL -o /tmp/p7zip.tar.bz2 "$P7ZIP_URL"; \
    echo "$P7ZIP_SHA256  /tmp/p7zip.tar.bz2" | sha256sum -c -; \
    tar xjf /tmp/p7zip.tar.bz2 -C /opt; \
    rm /tmp/p7zip.tar.bz2
