#For Unix:
# -fno-strict-aliasing: the codecs (PPMd, LZMA, Tornado, ...) rely on type punning everywhere, and
# modern GCC miscompiles them under strict aliasing (PPMd, for example, writes output forever).
# -fwrapv: the codecs (TTA filters, hash functions, ...) assume that signed integer overflow wraps around.
# Both live in DEFINES because every makefile puts $(DEFINES) after its own -fstrict-aliasing.
DEFINES  = -DFREEARC_UNIX -DFREEARC_INTEL_BYTE_ORDER -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -Wno-write-strings -fno-strict-aliasing -fwrapv
TEMPDIR  = /tmp/out/FreeArc
GCC      = g++
