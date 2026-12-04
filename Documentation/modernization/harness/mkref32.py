#!/usr/bin/env python3
"""Build the source tree of the 32-bit reference build.

Reference = original FreeArc 0.67 (commit c7ce7a7) + only what a modern GCC/glibc needs to build it,
plus fixes that make it behave like the original Windows build (zeroed big allocations, LZ4 byte order)
or deterministic (uninitialised fields), plus error-path-only fixes.
No 64-bit ports, no FFI changes, no decoder hardening: on i386 the original code is already 32-bit clean.

usage: mkref32.py PORT_DIR OUT_DIR      (OUT_DIR must already hold `git archive c7ce7a7`)
"""
import shutil
import sys
from pathlib import Path

port, out = Path(sys.argv[1]), Path(sys.argv[2])

# Taken whole from the port: build-system fixes, plus the small runtime fixes listed in the docstring
WHOLE = """
Client7zUpdate.cpp
Compression/CLS/C_CLS.cpp
Compression/GRZip/makefile
Compression/LZ4/lz4.c
Compression/LZ4/lz4hc.c
makefile
Unarc/makefile
Compression/_Examples/makefile
unix-common.mak
compile
compile-O2
compile-GUI
compile-GUI-O2
Compression/Common.h
Compression/Common.cpp
Compression/MultiThreading.h
Compression/_TABI/tabi.h
Compression/_Examples/fazip.cpp
URL.cpp
""".split()

for f in WHOLE:
    shutil.copy2(port / f, out / f)

# Single hunks taken from the port, applied as exact text replacements
EDITS = {
    "Client7z.cpp": [
        # duplicate Thread_*/Event_* symbols: they are already linked in from C_LZMA.o
        ('#ifndef FREEARC_WIN\n#include "../C/Threads.c"\n#endif',
         '#ifndef FREEARC_WIN\n#include "../C/Threads.h"\n#endif'),
    ],
    "Files.hs": [
        # st_mode & co. are used below but were never imported on Unix
        ("import System.Posix.Files hiding (fileExist)\n#endif",
         "import System.Posix.Files hiding (fileExist)\n"
         "import System.Posix.Internals (CStat, c_stat, sizeof_stat, st_mode, st_size, st_mtime)\n#endif"),
    ],
    "Compression/MM/mmdet.cpp": [
        # uninitialised fields
        ("    Model (void *_buf=0, unsigned _bufsize=0) {buf=_buf, bufsize=_bufsize;};",
         "    Model (void *_buf=0, unsigned _bufsize=0) {buf=_buf, bufsize=_bufsize;\n"
         "                                               channels=bitwidth=offset=diff=0; bits=0; xbits=0; result=0; stats=NULL;};"),
    ],
    "Compression/GRZip/C_GRZip.cpp": [
        # uninitialised field (":a" option)
        ("        Mode += method->DeltaFilter? GRZ_Enable_DeltaFlt : GRZ_Disable_DeltaFlt;\n"
         "        BlockSize = mymin (method->BlockSize, GRZ_MaxBlockSize);\n    }",
         "        Mode += method->DeltaFilter? GRZ_Enable_DeltaFlt : GRZ_Disable_DeltaFlt;\n"
         "        BlockSize = mymin (method->BlockSize, GRZ_MaxBlockSize);\n"
         "        AdaptiveBlockSize = method->AdaptiveBlockSize;\n    }"),
    ],
    "Unarc/CUI.h": [
        # gets() no longer exists in C++14 and later
        ("bool CUI::AllowProcessing (",
         "static bool cui_read_line (char *buf, int size)\n"
         "{\n"
         "  if (size<=0)  return FALSE;\n"
         "  fflush (stdout);\n"
         "  buf[0] = '\\0';\n"
         "  if (fgets (buf, size, stdin) == NULL)  {buf[0] = '\\0';  return FALSE;}\n"
         "  size_t len = strlen(buf);\n"
         "  if (len>0 && buf[len-1]=='\\n')  buf[--len] = '\\0';\n"
         "  else {int c;  while ((c=getchar())!='\\n' && c!=EOF);}\n"
         "  if (len>0 && buf[len-1]=='\\r')  buf[--len] = '\\0';\n"
         "  return TRUE;\n"
         "}\n"
         "\n"
         "bool CUI::AllowProcessing ("),
        ("    gets (answer);\n",
         "    if (!cui_read_line (answer, sizeof(answer)))  answer[0] = '\\0';\n"),
        ("  char answer[256];  gets (answer);  *answer = tolower(*answer);",
         "  char answer[256];  if (!cui_read_line (answer, sizeof(answer)))  strcpy (answer, \"q\");  *answer = tolower(*answer);"),
        ("  gets (pwd);\n",
         "  if (!cui_read_line (pwd, pwdbuf_size))  return 'n';\n"),
    ],
}

for f, edits in EDITS.items():
    p = out / f
    with open(p, encoding="latin-1", newline="") as fh:   # latin-1 + newline="": keep the bytes exactly
        text = fh.read()
    for old, new in edits:
        n = text.count(old)
        if n != 1:
            sys.exit(f"{f}: expected exactly one match, found {n}: {old[:60]!r}")
        text = text.replace(old, new)
    with open(p, "w", encoding="latin-1", newline="") as fh:
        fh.write(text)

print(f"reference tree ready: {len(WHOLE)} whole files, {sum(len(e) for e in EDITS.values())} edits in {len(EDITS)} files")
