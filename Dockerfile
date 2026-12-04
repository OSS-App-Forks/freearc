# syntax=docker/dockerfile:1
#
# FreeArc 0.67 for modern x86_64 Linux.
#
#   docker build -t freearc .                          # runtime image (arc, unarc, SFX modules)
#   docker build --target toolchain -t freearc-tc .    # just the build environment
#   docker run --rm -v "$PWD:/data" -w /data freearc arc a test.arc somefiles
#
# The Haskell front end needs GHC 6.10.4 (the compiler FreeArc 0.67 was written for).
# It is installed from the upstream binary distribution; everything else (GCC, binutils,
# gmp, ncurses, curl) comes from the distribution.  BASE can be switched, e.g. to
# ubuntu:24.04 (GCC 13); the default debian:trixie-slim ships GCC 14.

ARG BASE=debian:trixie-slim

############################################################################################
FROM ${BASE} AS toolchain
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential ca-certificates curl bzip2 perl patchelf \
      libgmp-dev libncurses-dev libcurl4-openssl-dev \
 && rm -rf /var/lib/apt/lists/*

# GHC 6.10.4 generates non-PIC code, while modern GCC builds PIE executables by default.
# Give GHC its own gcc wrapper (passed via -pgmc/-pgma/-pgml in the ghc driver script below)
# instead of touching the system compiler.
RUN mkdir -p /opt/ghc/libexec && cat > /opt/ghc/libexec/gcc-nopie <<'EOF' && chmod +x /opt/ghc/libexec/gcc-nopie
#!/bin/sh
exec gcc -fno-PIE -no-pie "$@"
EOF

# The 2009 binaries are linked against libgmp.so.3 and libncurses.so.5; point them at the
# ABI-compatible libraries of the base system (only the GHC executables are patched).
ARG GHC_URL=https://downloads.haskell.org/~ghc/6.10.4/ghc-6.10.4-x86_64-unknown-linux-n.tar.bz2
ARG GHC_SHA256=b6e869602dc3eed25b926631c3f88cac700b8cd9927be502a71f02a6b7e0cc68
RUN set -eux; \
    curl -fsSL -o /tmp/ghc.tar.bz2 "$GHC_URL"; \
    echo "$GHC_SHA256  /tmp/ghc.tar.bz2" | sha256sum -c -; \
    tar xjf /tmp/ghc.tar.bz2 -C /tmp; \
    cd /tmp/ghc-6.10.4; \
    for f in $(find . -type f -perm -u+x); do \
      if head -c4 "$f" | grep -q ELF; then \
        patchelf --replace-needed libgmp.so.3 libgmp.so.10 \
                 --replace-needed libncurses.so.5 libncursesw.so.6 "$f"; \
      fi; \
    done; \
    ./configure --prefix=/opt/ghc; \
    make install; \
    cd /; rm -rf /tmp/ghc-6.10.4 /tmp/ghc.tar.bz2; \
    GCCW=/opt/ghc/libexec/gcc-nopie; \
    sed -i "s|-dynload wrapped|-dynload wrapped -pgmc $GCCW -pgma $GCCW -pgml $GCCW|" /opt/ghc/bin/ghc-6.10.4; \
    grep -q -- "-pgml $GCCW" /opt/ghc/bin/ghc-6.10.4; \
    /opt/ghc/bin/ghc --version
ENV PATH=/opt/ghc/bin:$PATH

# p7zip 9.04 sources: Client7z.cpp compiles parts of them in to drive an optional 7z.so
# (zip/7z/rar... support).  The 7z.so itself is not built or shipped: p7zip 9.04 is
# unmaintained and has many known vulnerabilities.  Without it arc handles only .arc archives
# (arc only looks for 7z.so in ~/.FreeArc, /usr/lib/FreeArc and /usr/local/lib/FreeArc).
ARG P7ZIP_URL=https://downloads.sourceforge.net/project/p7zip/p7zip/9.04/p7zip_9.04_src_all.tar.bz2
ARG P7ZIP_SHA256=ddfbb6795a14bcab1f9622096fe9385c239b43c3f6a9a80d85021849f738f9ab
RUN set -eux; \
    curl -fsSL -o /tmp/p7zip.tar.bz2 "$P7ZIP_URL"; \
    echo "$P7ZIP_SHA256  /tmp/p7zip.tar.bz2" | sha256sum -c -; \
    tar xjf /tmp/p7zip.tar.bz2 -C /opt; \
    rm /tmp/p7zip.tar.bz2

############################################################################################
FROM toolchain AS build
COPY . /src/freearc
WORKDIR /src/freearc
RUN set -eux; \
    rm -rf 7zip && ln -s /opt/p7zip_9.04 7zip; \
    # Setup.hs is compiled rather than run with runhaskell: GHCi 6.10 would dlopen("libdl.so"),
    # which no longer exists now that libdl is part of glibc.
    (cd HsLua && ghc --make Setup.hs -o /tmp/hslua-setup && /tmp/hslua-setup configure \
              && /tmp/hslua-setup build && /tmp/hslua-setup install); \
    ./compile-O2; \
    (cd Unarc && make unix); \
    test -x Tests/arc; \
    for f in unarc arc.linux.sfx arc-mini.linux.sfx arc-tiny.linux.sfx; do test -s Unarc/$f; done; \
    # quick self-test: arc and unarc must agree on a fresh archive
    Tests/arc a -m4 /tmp/selftest.arc readme.txt Files.hs; \
    Tests/arc t /tmp/selftest.arc; \
    Unarc/unarc t /tmp/selftest.arc; \
    rm /tmp/selftest.arc
RUN set -eux; \
    R=/stage; \
    install -D -m755 Tests/arc            $R/usr/local/bin/arc; \
    install -D -m755 Unarc/unarc          $R/usr/local/bin/unarc; \
    install -D -m644 Unarc/arc.linux.sfx  $R/usr/local/lib/FreeArc/freearc.sfx; \
    install -D -m644 Unarc/arc-mini.linux.sfx $R/usr/local/lib/FreeArc/freearc-mini.sfx; \
    install -D -m644 Unarc/arc-tiny.linux.sfx $R/usr/local/lib/FreeArc/freearc-tiny.sfx; \
    install -D -m644 config/arc.ini       $R/etc/FreeArc/arc.ini; \
    install -D -m644 config/arc.groups    $R/etc/FreeArc/arc.groups; \
    install -D -m644 -t $R/usr/local/share/doc/freearc LICENSE License.txt Contributors.txt readme.txt

############################################################################################
FROM ${BASE} AS runtime
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends libgmp10 libncurses6 \
      $(apt-cache show libcurl4t64 >/dev/null 2>&1 && echo libcurl4t64 || echo libcurl4) \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /stage/ /
CMD ["arc"]
