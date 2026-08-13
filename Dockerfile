FROM ubuntu:24.04

# Avoid prompt questions
ENV DEBIAN_FRONTEND=noninteractive

# Install all the necessary packages for compiling FreeArc (modernized)
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    cmake \
    curl \
    ca-certificates \
    wget \
    bzip2 \
    perl \
    libgmp-dev \
    libncurses-dev \
    libcurl4-openssl-dev \
    pkg-config \
    python3 \
    && rm -rf /var/lib/apt/lists/*

# Fix libgmp link so that GHC 6.10.4 looks for libgmp.so.3 and finds it
RUN ln -sf /usr/lib/x86_64-linux-gnu/libgmp.so.10 /usr/lib/x86_64-linux-gnu/libgmp.so.3

# Fix libncurses link so that GHC 6.10.4 looks for libncurses.so.5 and finds it
RUN ln -sf /usr/lib/x86_64-linux-gnu/libncursesw.so.6 /usr/lib/x86_64-linux-gnu/libncurses.so.5 \
    && ln -sf /usr/lib/x86_64-linux-gnu/libtinfo.so.6 /usr/lib/x86_64-linux-gnu/libtinfo.so.5

# Fix libdl link so GHC can find it
RUN ln -sf /usr/lib/x86_64-linux-gnu/libdl.so.2 /usr/lib/x86_64-linux-gnu/libdl.so

# Fix libutil link so GHC can find it
RUN ln -sf /usr/lib/x86_64-linux-gnu/libutil.so.1 /usr/lib/x86_64-linux-gnu/libutil.so

# Fix librt link so GHC can find it
RUN ln -sf /usr/lib/x86_64-linux-gnu/librt.so.1 /usr/lib/x86_64-linux-gnu/librt.so

# Fix libpthread link so GHC can find it
RUN ln -sf /usr/lib/x86_64-linux-gnu/libpthread.so.0 /usr/lib/x86_64-linux-gnu/libpthread.so

# Create gcc/g++ wrappers to automatically append -no-pie when linking
RUN mv /usr/bin/gcc /usr/bin/gcc.real \
    && mv /usr/bin/g++ /usr/bin/g++.real

RUN python3 -c 'f=open("/usr/bin/gcc","w"); f.write("#!/bin/sh\nhas_shared=0\nhas_c=0\nfor arg in \"$@\"; do\n  if [ \"$arg\" = \"-shared\" ] || [ \"$arg\" = \"-fPIC\" ] || [ \"$arg\" = \"-fpic\" ]; then has_shared=1; fi\n  if [ \"$arg\" = \"-c\" ]; then has_c=1; fi\ndone\nif [ $has_shared -eq 0 ] && [ $has_c -eq 0 ]; then\n  exec /usr/bin/gcc.real -no-pie \"$@\"\nelse\n  exec /usr/bin/gcc.real \"$@\"\nfi\n"); f.close()' && chmod +x /usr/bin/gcc

RUN python3 -c 'f=open("/usr/bin/g++","w"); f.write("#!/bin/sh\nhas_shared=0\nhas_c=0\nfor arg in \"$@\"; do\n  if [ \"$arg\" = \"-shared\" ] || [ \"$arg\" = \"-fPIC\" ] || [ \"$arg\" = \"-fpic\" ]; then has_shared=1; fi\n  if [ \"$arg\" = \"-c\" ]; then has_c=1; fi\ndone\nif [ $has_shared -eq 0 ] && [ $has_c -eq 0 ]; then\n  exec /usr/bin/g++.real -no-pie \"$@\"\nelse\n  exec /usr/bin/g++.real \"$@\"\nfi\n"); f.close()' && chmod +x /usr/bin/g++

# Create target directories for the compilation process
RUN mkdir -p /tmp/out/FreeArc /tmp/out/FreeArc-unarc

# Download GHC 6.10.4 binary release for x86_64
WORKDIR /tmp
RUN wget --no-check-certificate https://downloads.haskell.org/ghc/6.10.4/ghc-6.10.4-x86_64-unknown-linux-n.tar.bz2 \
    && tar -xf ghc-6.10.4-x86_64-unknown-linux-n.tar.bz2 \
    && cd ghc-6.10.4 \
    && ./configure \
    && make install \
    && cd /tmp \
    && rm -rf ghc-6.10.4*

# Verify that GHC is installed and works
RUN ghc --version

# Set up the source code directory
WORKDIR /freearc
COPY . .

# Download and merge p7zip 9.04 source code to provide missing headers
RUN mkdir -p /tmp/p7zip && cd /tmp/p7zip \
    && wget -O p7zip_9.04.tar.bz2 "https://downloads.sourceforge.net/project/p7zip/p7zip/9.04/p7zip_9.04_src_all.tar.bz2" \
    && tar -xf p7zip_9.04.tar.bz2 \
    && mkdir -p /freearc/7zip \
    && cp -r p7zip_9.04/CPP /freearc/7zip/ \
    && cp -r p7zip_9.04/C /freearc/7zip/ \
    && cp -r p7zip_9.04/CPP/7zip/* /freearc/7zip/ \
    && mkdir -p /freearc/7zip/UI/Common \
    && cp p7zip_9.04/CPP/myWindows/StdAfx.h /freearc/7zip/UI/Common/StdAfx.h \
    && ln -sf 7zip/CPP/Common /freearc/Common \
    && ln -sf 7zip/CPP/Windows /freearc/Windows \
    && ln -sf 7zip/CPP/myWindows /freearc/myWindows \
    && ln -sf /freearc/7zip/C /C \
    && rm -rf /tmp/p7zip

# Run preparation: copy makefile template
RUN cp unix-common.mak common.mak

# Build and install the modernized C++ unarc, /etc/FreeArc configs, and license docs using CMake
RUN mkdir -p build && cd build \
    && cmake -DCMAKE_BUILD_TYPE=Release .. \
    && make -j$(nproc) \
    && make install

# Compile HsLua (using ancient GHC)
RUN cd HsLua && runhaskell Setup.hs configure && runhaskell Setup.hs build && runhaskell Setup.hs install

# Compile the console version of FreeArc and install to PATH while keeping Tests/arc
RUN chmod +x compile* \
    && ./compile-O2 \
    && install -m 0755 Tests/arc /usr/local/bin/arc
