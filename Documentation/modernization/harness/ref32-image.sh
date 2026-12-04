#!/bin/bash
# Runs on the test host: i386 toolchain image for the 32-bit reference build.
#   bash ~/work/scripts/ref32-image.sh
set -eu
mkdir -p ~/work/empty
docker build --platform linux/386 -t freearc-tc32 -f ~/work/scripts/ref32.Dockerfile ~/work/empty
docker run --rm --platform linux/386 freearc-tc32 bash -c 'uname -m; getconf LONG_BIT; ghc --version; gcc --version | head -1; echo "int main(){return sizeof(long);}" > /tmp/t.c && gcc /tmp/t.c -o /tmp/t; /tmp/t; echo "sizeof(long)=$?"'
