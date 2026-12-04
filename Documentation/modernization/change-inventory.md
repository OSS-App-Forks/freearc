# FreeArc 64-bit port: change inventory

This document lists every change of the port, file by file, with the commit that contains it. It is meant to be read next to the diff. The reasoning behind the changes, and how they were tested, are in the [report](README.md).

- **Range:** base `c7ce7a7`, commits `5dfc449` to `c3f60a2` (report §4.3).
- **Size:** 76 files, +1596/−571. 74 files are modified (+1474/−571, or +1432/−529 with `git diff -w`); `Dockerfile` (107 lines) and `.dockerignore` (15 lines) are new.
- **Tags:**
  - [build]: needed to compile, link or package;
  - [ffi64]: Haskell FFI types that must match the C types on LP64;
  - [64bit]: LP64 types and undefined behaviour in the C/C++ code;
  - [harden]: checks against malformed or malicious input, and memory safety;
  - [behavior]: other bug fixes and behaviour changes;
  - [docs]: documentation.
- Each file name is followed by its commit. Six files contain changes of several kinds; §2 says which part is which.

## 1. Per-file inventory

### Build scripts, makefiles, Docker

**`compile`** (`5dfc449`)
- [build] Adds a `#!/bin/bash` shebang and changes `rm` to `rm -f`, so cleaning a fresh tree doesn't fail.
- [build] Adds the missing `C_LZ4.o` and `C_DisPack.o` to `c_modules`. Without them, linking arc hits unresolved symbols.
- [build] Links with `-optl-Wl,-z,noexecstack`. The script now exits with ghc's status, so a failed build no longer looks successful.

**`compile-GUI`** (`5dfc449`)
- [build] Adds a `#!/bin/bash` shebang, so the script runs under bash whatever `/bin/sh` the caller uses.

**`compile-GUI-O2`** (`5dfc449`)
- [build] Adds a `#!/bin/bash` shebang.

**`compile-O2`** (`5dfc449`)
- [build] Adds a `#!/bin/bash` shebang, plus the final newline the file lacked.

**`makefile`** (`5dfc449`)
- [build] Drops `-march=i486 -mtune=pentiumpro`.
- [build] Builds `Client7z.o` with `-std=gnu++98`. The p7zip 9.04 sources it includes have narrowing `HRESULT` case labels, which are errors in C++11 and later.

**`unix-common.mak`** (`5dfc449`)
- [build] Adds `-fno-strict-aliasing -fwrapv` to `DEFINES`. DEFINES comes after the makefiles' `-fstrict-aliasing`, so it wins. The codecs type-pun and rely on signed wraparound, both UB that modern GCC optimizes on.

**`Compression/_Examples/makefile`** (`5dfc449`)
- [build] On non-Windows, `BUILD_FLAGS = -lstdc++ -lrt -lpthread -s`, dropping the Windows-only `-lole32` and `--large-address-aware`.

**`Compression/GRZip/makefile`** (`5dfc449`)
- [build] `C_GRZip.o` now depends on the files it `#include`s (`BWT.c`, `ST4.c`, `MTF_Ari.c`, `WFC_Ari.c`, `WFC_MTF.h`), so edits to them trigger a rebuild.

**`Unarc/makefile`** (`5dfc449`)
- [build] `UNIX_LINK_FLAGS` drops `-L$(LIBDIR)`; `OPT_FLAGS` drops `-march=i486`/`-mtune`.
- [build] `arc-mini.linux.sfx` now links `ArcMiniSFX.o`. It used to link `ArcSFX.o`, so the "mini" SFX was really the full one.
- [build] Adds the GRZip sources as `C_GRZip.o` dependencies.

**`Client7zUpdate.cpp`** (`5dfc449`)
- [build] Adds `#include "StdAfx.h"` on non-Windows, for the p7zip source layout.

**`URL.cpp`** (`5dfc449`)
- [build] With libcurl ≥ 7.55 (`LIBCURL_VERSION_NUM >= 0x073700`), uses `CURLINFO_CONTENT_LENGTH_DOWNLOAD_T` with `curl_off_t` instead of the deprecated `double` `CURLINFO_CONTENT_LENGTH_DOWNLOAD`.

**`Compression/CLS/C_CLS.cpp`** (`5dfc449`)
- [build] Wraps the `HMODULE` statics, `CLS_BeforeUnloadDLL` and the body of `AddClsCompressors` in `#ifdef FREEARC_WIN`; non-Windows returns 0. The Win32 DLL loading code didn't compile on Linux.

**`Dockerfile`** (new; `5dfc449`)
- [build] **Toolchain stage**, `ARG BASE` (default `debian:trixie-slim`; ubuntu:24.04 also works):
  - GHC 6.10.4 bindist pinned by sha256, with sonames patched by patchelf: `libgmp.so.3` → `.so.10`, `libncurses.so.5` → `libncursesw.so.6`.
  - A `gcc-nopie` wrapper wired into the GHC driver (`-pgmc/-pgma/-pgml`, via sed).
  - p7zip 9.04 sources pinned by sha256, needed to compile Client7z (`7z.so` itself is not built).
- [build] **Build stage**:
  - Symlinks `7zip`.
  - Compiles HsLua's `Setup.hs` (runhaskell fails because GHCi dlopens libdl.so).
  - Runs `./compile-O2` and `cd Unarc && make unix`.
  - Self-test: `arc a`, `arc t`, `unarc t`, plus `test -s` on unarc and the three `.linux.sfx` files.
- [build] **Runtime stage** (libgmp10, libncurses6, `libcurl4t64|libcurl4`) installs:
  - `arc` and `unarc`.
  - `/usr/local/lib/FreeArc/freearc.sfx`, `freearc-mini.sfx` and `freearc-tiny.sfx`. The names match arc's `default_sfx` and the dir is in its `libraryFilePlaces`.
  - `/etc/FreeArc/arc.ini` and `arc.groups`.
  - The docs.

**`.dockerignore`** (new; `5dfc449`)
- [build] Excludes host artefacts from the image build:
  - `.git`, `.buildlogs`, `7zip`, `HsLua/dist`
  - `*.o`, `*.hi`, stub files, `*.exe`
  - the generated `common.mak`
  - build outputs: `Tests/arc`, `Tests/freearc`, `Unarc/unarc`, `Unarc/*.sfx`

### Haskell front end

**`Arhive7zLib.hs`** (`dad1474`)
- [ffi64] `c_szCheckType` result type becomes `CInt`, matching the C `int`.

**`ArhiveDirectory.hs`** (`dad1474`)
- [ffi64] `archiveWriteDir` writes `fileTimeToInt32 . fiTimeInternal` and `archiveReadDir` maps `int32ToFileTime`. `CTime`/`time_t` is 8 bytes on LP64, which made directory-block times 8 bytes; this restores the 4-byte on-disk field.

**`FileInfo.hs`** (`dad1474`)
- [ffi64] New `fileTimeToInt32` (clamped) and `int32ToFileTime` for the 32-bit archive time field.
- [ffi64] `fiTimeCorrect` clamps times above `aMAXIMUM_POSSIBLE_FILETIME`, so post-2038 times saturate instead of wrapping.

**`Compression.hs`** (`dad1474`)
- [ffi64] `c_UpdateCRC` length argument changes from `CUInt` to `CSize`; the C side takes `size_t`.

**`Errors.hs`** (`dad1474`)
- [ffi64] `c_exit` takes `CInt`, with an `Int` wrapper. Adds `import Foreign.C.Types (CInt)`.

**`Compression/CompressionLib.hs`** (`dad1474`)
- [ffi64] All C imports use `CInt`/`CSize` instead of `Int`, with `Int` wrappers (`cint2int`). This includes `c_Set_debug_mode`/`setDebugMode`.
- [ffi64] `MemSize` is `CUInt` in Haskell but `size_t` in C (Common.h). It now crosses the FFI via `toCMemSize`/`fromCMemSize`, and `fromCMemSize` saturates at `maxBound::CUInt`.

**`Compression/HsCELS.hs`** (`dad1474`)
- [ffi64] The `GetCompressionThreads`/`SetCompressionThreads` imports use `CInt` behind `Int` wrappers. `c_AddExternalCompressor` returns `CInt` and gets an explicit type signature.

**`Compression/_TABI/TABI.hsc`** (`dad1474`)
- [ffi64] `instance Value Bool` peeks and pokes through `Ptr CLong`, because `TABI_VALUE.bool_value` is a C `long` (8 bytes on LP64).

**`HsLua/src/Scripting/Lua.hs`** (`dad1474`)
- [ffi64] Matches C `size_t`, which fixes Lua scripts failing with "attempt to call a nil value":
  - the `LuaAlloc`, `LuaReader` and `LuaWriter` callback types use `CSize`/`Ptr CSize`;
  - `lua_tolstring` takes `Ptr CSize`;
  - `lua_objlen` returns `CSize`;
  - `lua_pushlstring` and `lua_newuserdata` take `CSize`.

**`Files.hs`** (`dad1474`)
- [build] Imports `CStat, c_stat, sizeof_stat, st_mode, st_size, st_mtime` from `System.Posix.Internals`. The Unix code in `stat_mode`, `stat_size`, `raw_stat_mtime` and `fileWithStatus` used them without importing them.
- [behavior] `findFiles` skips nonexistent directories (`dirExist (takeDirectory name)`). A missing `~/.FreeArc` or `/etc/FreeArc` made loading the config (`--`) and the `arc.*.lua` scripts fail.
- [ffi64] Other FFI type fixes:
  - `pthread_self` uses `ccall` instead of `stdcall` and returns `CULong`;
  - the `url_read` wrapper uses `CInt`;
  - `memset`'s fill argument is `CInt`;
  - the `memxor` wrapper uses `CUInt`.

**`ArcvProcessExtract.hs`** (`0d3c3ef`; several kinds of change, see §2)
- [behavior] `decompress_PROCESS` can find that a solid block ended before all its files were produced (`x>=0`). It now calls `registerThreadError DATA_ERROR` and sets `operationTerminated`. Before, it restarted decompression forever, hanging on short or truncated solid blocks.
- [ffi64] The `Begin/EndCompressionThreadPriority` imports use `CInt` instead of `Int`.

### Front-end C++ (top level)

**`Client7z.cpp`** (`b40c938`; several kinds of change, see §2)
- [build] `#include "../C/Threads.c"` becomes `"../C/Threads.h"`. Threads.c duplicates the ThreadsUnix code already linked via `C_LZMA.o`, which gave duplicate symbols.
- [harden] New `szFindLibrary` looks for `7z.so` only in `~/.FreeArc/`, `/usr/lib/FreeArc/` and `/usr/local/lib/FreeArc/`, and sets `P7ZIP_HOME_DIR`. `szInitLibrary` skips `codecs->Load()` when the file is absent. Before, p7zip defaulted to `./` and dlopen'ed `./7z.so`, `./Codecs/*` and `./Formats/*` from the CWD, loading code from an untrusted directory.

**`Environment.cpp`** (`b40c938`; several kinds of change, see §2)
- [64bit] The debug-only `LargestMemoryBlock::test` passes `int(size>>20)` to `%d`; it used to pass a `size_t`.
- [behavior] `PowerOffComputer` returns `system("shutdown now")==0` instead of always `TRUE`.

### Compression core

**`Compression/Common.cpp`** (`669d2f9`; several kinds of change, see §2)
- [behavior] Two fixes:
  - New `MyAllocZeroed` (calloc on Unix) backs `MidAlloc`/`BigAlloc`.
  - `RunCommand` sets `olddir=""` if `getcwd` fails. If `chdir(curdir)` fails, it frees and returns -1 instead of running the command in the wrong directory. It restores `olddir` only when it is non-empty.
- [64bit] `time_based_random` avoids the UB of a double→unsigned conversion: `fmod` by 2^64, and `t<=0` or NaN become 0.
- [build] Two fixes:
  - `GetTempDir` uses `$TMPDIR` if it is writable, else `P_tmpdir`, strips the trailing `/`, and replaces `tempnam` (which caused a linker warning).
  - A Unix no-op stub `Taskbar_SetWindowProgressValue(void*,uint64,uint64)`, the C side of the `UIBase.hs` FFI import. Without it, arc doesn't link.

**`Compression/Common.h`** (`669d2f9`; several kinds of change, see §2)
- [behavior] Two Unix allocation changes:
  - `CHECK` mallocs its message buffer instead of using a 256 KB stack array. GCC doesn't share stack slots between many inlined CHECKs, which overflowed the 8 MB stack. It uses plain `malloc`, because `malloc_msg` itself uses CHECK.
  - `MidAlloc`/`BigAlloc` map to `MyAllocZeroed`, matching VirtualAlloc's zero-fill; the TTA bit writer relies on it.
- [harden] Two string-safety fixes:
  - `MYFILE::setname` skips `strcpy` when `_filename == utf8lastname` (overlapping-strcpy UB, flagged by `-Wrestrict`).
  - `change_executable_ext` checks `strlen(utf8name)+1+strlen(ext) < MY_FILENAME_MAX*4` before its `strcat`s.
- [build] Unix declaration of `Taskbar_SetWindowProgressValue`, for the stub above.

**`Compression/CELS.h`** (`669d2f9`)
- [64bit] `Buffer::reserve` computes `newsize` as `size_t`; the old `uint` truncated it.
- [harden] If `realloc` fails, it frees `buf` and NULLs `buf/p/end/bufend`. Before, this leaked and left dangling pointers.

**`Compression/Compression.h`** (`669d2f9`)
- [64bit] Same `Buffer::reserve` `uint`→`size_t` change as CELS.h.
- [harden] Same `realloc`-failure cleanup in `Buffer::reserve` as CELS.h.
- [build] The `PROGRESS` macro casts `(int64)(insize),(int64)(outsize)` to avoid brace-init narrowing.

**`Compression/CompressionLibrary.cpp`** (`669d2f9`)
- [harden] Three input-safety fixes:
  - Skips `memcpy` when the size is 0; `memcpy(NULL,…,0)` is UB (reported by UBSan).
  - Rejects `size<0` in `multi_de_compress_callback` and in the `ReadWriteMem` read and write paths.
  - `compressorIsEncrypted` uses a bounded `strncopy`.

**`Compression/MultiThreading.h`** (`669d2f9`)
- [behavior] On an error code, the `MTCompressor` worker thread sets `OutBuf=NULL` and `result=ErrCode`, keeps draining jobs, and signals `ReadyToWrite`. The writer thread stops on a NULL `OutBuf`. This fixes a hang when a codec fails on corrupt data.

**`Compression/Delta/Delta.cpp`** (`669d2f9`)
- [harden] `unreorder_table` returns `bool`, so OOM is reported instead of the NULL being used.
- [harden] `delta_decompress` validates `DataSize`/`TableSize`, NULL buffers, `type < 2<<MAX_ELEMENT_SIZE` and `skip`, and checks that `rows*N` stays within `DataEnd`.

**`Compression/LZ4/lz4.c`** (`669d2f9`)
- [behavior] Endianness detection now trusts `FREEARC_INTEL_BYTE_ORDER`/`__BYTE_ORDER__`. glibc and BSD headers always define `__BIG_ENDIAN`/`_BIG_ENDIAN` as constants, so x86 Linux took the big-endian path. That byte-swapped offsets and miscounted match lengths, corrupting LZ4 output.
- [build] `dec2table` becomes `static const ptrdiff_t` instead of `size_t`, with `<stddef.h>` added. The constant `-1` is a narrowing error in C++11+, and the file is compiled as C++ via `C_LZ4.cpp`. Also drops `register` from `LZ4_NbCommonBytes` (not allowed in C++17).

**`Compression/LZ4/lz4hc.c`** (`669d2f9`)
- [behavior] Same endianness-detection fix as `lz4.c`.

**`Compression/LZMA2/C/LzmaEnc.c`** (`669d2f9`)
- [64bit] `GetOptimum` sets `posSlot=0` and calls `GetPosSlot2` only when `curBack >= kNumFullDistances`. The BSR-based `GetPosSlot2` is UB for values < 2. `posSlot` is only used in that range, so the output is unchanged.

**`Compression/MM/C_MM.cpp`** (`669d2f9`)
- [behavior] `parse_MM` rejects a nonzero `:r`. Byte reordering was never finished: `mm_decompress` rejects reordered streams, and `reorder_bytes` divided by zero.

**`Compression/MM/entropy.h`** (`669d2f9`)
- [64bit] The bit-coder declarations use `sint32`/`uint32` instead of `long`. `long` is 64-bit on LP64, but the codec assumes 32 bits.

**`Compression/MM/filters.h`** (`669d2f9`)
- [64bit] The filter declarations use 32-bit types instead of `long`.

**`Compression/MM/ttaenc.h`** (`669d2f9`)
- [64bit] The TTA declarations use `sint32`/`uint32` instead of `long`.

**`Compression/MM/entropy.cpp`** (`669d2f9`)
- [64bit] Bit-buffer words are `uint32` instead of `long`.
- [harden] Adds 8 zero pad bytes after the input, bounds-checks `get_binary`/`get_unary`, and requires the Rice parameters `k0`/`k1` to be < 31.

**`Compression/MM/filters.cpp`** (`669d2f9`)
- [64bit] `fltst` `shift`/`round` (and the other `long` values) become `sint32`. `filter_init` uses `round = shift>0 ? 1<<(shift-1) : 0`, because unused filters have `shift==0` and `1<<-1` is UB.

**`Compression/MM/mmdet.cpp`** (`669d2f9`)
- [64bit] Zero-initializes `Model`, removes a signed overflow in `count()`, and uses `uint32` instead of `long` in the WAV header structs, which broke header parsing on LP64.

**`Compression/MM/mm.cpp`** (`669d2f9`)
- [harden] Adds OOM checks, uses the `realloc` result, handles `N==0`, and validates `offset`.

**`Compression/MM/tta.cpp`** (`669d2f9`)
- [64bit] `long` becomes a 32-bit type; `malloc2d` pointer arithmetic is pointer-sized.
- [harden] `tta_decompress` validates `num_chan`, `byte_size` and `offset`, and returns error codes instead of calling `tta_error()`, which exits. The block header is read with `READ4_OR_EOF`.

**`Compression/PPMD/SubAlloc.hpp`** (`669d2f9`)
- [64bit] New `HREF<T>`, a 32-bit offset from `HeapBase`, replaces raw pointers in heap structures (e.g. `BLK_NODE.next`). This keeps `UNIT_SIZE` at 12, so the model and the stream match the 32-bit build.
- [64bit] `StartSubAllocator` lays the heap out as `[unused unit][t][zeroed guard]`, so offset 0 means NULL, and fails when `t` is outside `MIN_MEM..MAX_MEM`.

**`Compression/PPMD/Model.cpp`** (`669d2f9`)
- [64bit] The `PPM_CONTEXT`/`STATE` fields `Successor`, `Stats` and `Suffix` become `HREF`s, with explicit casts where they are compared with `UnitsStart`. Static asserts check `sizeof(PPM_CONTEXT)==UNIT_SIZE`, `sizeof(STATE)==6` and `sizeof(MEM_BLK)==UNIT_SIZE`.

**`Compression/PPMD/PPMdType.h`** (`669d2f9`)
- [64bit] `const DWORD MAX_MEM=0xFFFFFFFF-12*3`, because heap offsets are 32-bit.

**`Compression/PPMD/C_PPMD.cpp`** (`669d2f9`)
- [64bit] For `mem > MAX_MEM`: `routine()` returns `NOT_ENOUGH_MEMORY`, `SetCompressionMem` clamps, and `parse_PPMD` rejects.

**`Compression/REP/rep.cpp`** (`669d2f9`)
- [harden] `rep_decompress` rejects `BlockSize==0`, and a `ComprSize` that is < 8, > `INT_MAX-1024` or > `16*BlockSize+1mb`.
- [harden] The table count, literal lengths (checked against `bufend`), and match offset and length (new `wrapped` flag) must stay inside the block and dictionary.

**`Compression/Tornado/DataTables.cpp`** (`669d2f9`)
- [harden] `add()` returns `bool`, with overflow-safe growth and an allocation check. The constructor sets `ENTRIES=0` if allocation fails. New `overlaps()` is used by the decoder.

**`Compression/Tornado/LZ77_Coder.cpp`** (`669d2f9`)
- [64bit] The `LZ77_ByteDecoder` constructor initializes `flags=0`; it was read uninitialized.

**`Compression/Tornado/Tornado.cpp`** (`669d2f9`)
- [harden] `tornado_decompressor_outbuf_size` returns `uint64`.
- [harden] `tor_decompress0` returns an error on:
  - `bufsize64 > UINT_MAX-PAD_FOR_TABLES*2`, or table allocation failure;
  - `len==0`;
  - slow-path matches with `dist==0`, `dist>bufsize` or `len>2*bufsize` (computed in uint64);
  - table codes with `len>(PAD_FOR_TABLES+1)/3` (=171), `dist==0`, `dist>INT_MAX`, `dist*len` overflow, or `tables.overlaps(output)`;
  - a decoder error inside table codes, or a failed `tables.add`.
- [harden] `tor_decompress` rejects `bufsize==0`.

**`Compression/Tornado/EntropyCoder.cpp`** (`669d2f9`)
- [harden] `InputByteStream` computes the buffer size in `uint64`, clamps it to `MAXELEM..INT_MAX-MAXELEM`, and is NULL-safe. New `read_chunk()` sets `BAD_COMPRESSED_DATA` after a second empty read, so stale data can't loop forever.
- [harden] `HuffmanDecoder` breaks on error. `TRangeDecoder` initializes its buffer, and `GetCount` sets an error instead of calling `exit(1)`.
- [64bit] `OutputByteStream` sets `anchor=NULL` and guards `if (anchor) anchor -= n` (no arithmetic on NULL). `get16..get64` use `memcpy` on Intel to avoid unaligned-access UB. `shifted_out` is now initialized.

**`Compression/_Encryption/C_Encryption.cpp`** (`669d2f9`)
- [harden] `EncryptionMode::start` rejects AES-CTR key sizes other than 16/24/32 (`aesctr=NULL`), and `docrypt` returns `INVALID_COMPRESSOR` when `start()` fails. Key and IV buffers are zero-initialized. `parse_ENCRYPTION` rejects key sizes outside the cipher's min/max.

**`Compression/_Examples/fazip.cpp`** (`669d2f9`)
- [behavior] `if (!use_header) checksum_update = none_update;`, because raw mode called a NULL checksum function pointer.

**`Compression/_TABI/tabi.h`** (`669d2f9`)
- [behavior] The `TABI_MAP::dump`/`memory_dump` loop bound changes from `i<n?n:100` to `i<(n?n:100)`. Operator precedence made the loop unbounded (debug-only code).

### GRZip

**`Compression/GRZip/BWT.c`** (`51ec89c`)
- [harden] `GRZip_BWT_Decode` validates `FBP`: fast mode requires `0≤FBP<Size`, strong mode `0≤FBP≤Size`. `StrongBWT_Decode` zero-inits `T[FBP]`.

**`Compression/GRZip/LZP.c`** (`51ec89c`)
- [64bit] `LZP_AllocHashTable` sizes the pointer hash table with `sizeof(uint8*)` instead of `sizeof(uint32)`. The old size was a heap overflow on 64-bit.
- [harden] `GRZip_LZP_Decode` takes a new `OutputSize` parameter and bounds input reads, length bytes and match copies, returning `GRZ_CRC_ERROR` or `GRZ_UNEXPECTED_EOF`.

**`Compression/GRZip/MTF_Ari.c`** (`51ec89c`)
- [harden] The decoder now takes `InputSize`/`OutputSize`:
  - `ARI_InTgtByte` returns 0 past the end;
  - it rejects `Frq>=TotFreq`, `Log2RunSize>=GRZ_Log2MaxBlockSize`, and a `RunSize` larger than the remaining output;
  - the `corrupted:` path frees the models.

**`Compression/GRZip/WFC_Ari.c`** (`51ec89c`)
- [harden] Same checks as `MTF_Ari.c`, plus an `Output>=OutputEnd` check before writing `WFCBuf`.

**`Compression/GRZip/ST4.c`** (`51ec89c`)
- [harden] `GRZip_ST4_Decode` validates `FBP` and every `Table` index (`k`, `j` ≤ `Size`).

**`Compression/GRZip/libGRZip.h`** (`51ec89c`)
- [harden] New limits `GRZ_LZP_MaxHashLog` (29) and `GRZ_LZP_MaxMinMatchLen` (32766), used by the parser and decoder checks.

**`Compression/GRZip/C_GRZip.cpp`** (`51ec89c`)
- [harden] `GRZip_DecompressBlock` now wraps a new `GRZip_DecompressBlockBounded(Input,Size,Output,OutputSize,Depth)`. That function:
  - validates `PackedSize`/`OrigSize`, stored blocks and LZP-stored blocks;
  - accepts `RecMode` 1..4, with no nested delta (`Depth`);
  - checks sub-block sizes (they must fill exactly) and `TSize`;
  - checks the LZP hash log: `(Mode/256%256)&31` emulates x86's 5-bit shift, and >29 is rejected;
  - uses `BWTSize=(TSize+7)&~7` and checks exact sizes at each stage.

  `GRZipMTDecompressor::ReaderThread` checks `PackedSize ≤ BlockSize+LZP_MaxMatchLen-28` and `OrigSize ≤ BlockSize`, and maps errors to `BAD_COMPRESSED_DATA` instead of `GENERAL`.
- [behavior] `GRZipMTCompressor` sets `AdaptiveBlockSize` from the method (it was uninitialized). `parse_GRZIP` clamps `:l` to 32766 and `:h` to 29, keeping the encoder within the decoder's limits.
- [64bit] The LZP part of the compression-memory estimate uses `sizeof(uint8*)`.

### Unarc

**`Unarc/ArcStructure.h`** (`37fc8cb`)
- [harden] Bounded primitives:
  - new `MAX_CONTROL_BLOCK_SIZE` (1 GiB);
  - `ARRAY::setsize` requires size ≥ 0 and uses nothrow `new` plus a CHECK;
  - `MEMORY_BUFFER::open` checks pos, size (≤ 1 GiB and ≤ the rest of the file) and `malloc`, and adds 8 zero pad bytes;
  - `skip()`, `left()` and `check_count()` run before reads;
  - `load16/32/64` use `memcpy`, so they are unaligned-safe;
  - `openWithCRCAtEnd` requires size ≥ sizeof(CRC).
- [harden] Range checks in the structure readers:
  - `openCompressedCheckCRC`: compressor length and origsize.
  - `LOCAL_BLOCK_DESCRIPTOR`: `descr_pos` < arcsize, and both sizes ≤ `MAX_CONTROL_BLOCK_SIZE`.
  - `FindFooterDescriptor`: `arcsize ≥ 4`.
  - `read_structure`: descriptor count, `relpos` range (checked before the subtraction), and both comment lengths.
  - `DIRECTORY_BLOCK`: type CHECK before `GenerateDecryption`; offsets/compsizes against arcsize; a 64-bit `total_files` against `buffer.left()`; `dir_numbers` range; `size≥0`; dir+name length < `MY_FILENAME_MAX`.
  - Every compressor string is length-checked and sanitized.
- [harden] Name sanitizing and path-traversal defence:
  - `unarc_sanitize_chars` replaces C0 controls (except \t\n\r), DEL and C1 with `_`, plus invalid UTF-8 on Windows.
  - `unarc_sanitize_path` also handles Windows `:`, dot/space-only components and device names (`unarc_is_device_name`), and strips leading delimiters. It is applied to all dir and file names.
  - `unarc_is_safe_path` rejects absolute paths, `..` components, and on Windows `:` and dot/space-only components.
  - `fullname()` CHECKs its length.

**`Unarc/ArcProcess.h`** (`37fc8cb`)
- [harden] **`outfile_open`**:
  - strips the `-ap` prefix only at a component boundary and never past the end of the name, then strips leading path chars;
  - CHECKs that the name is shorter than `MY_FILENAME_MAX`;
  - runs a final `unarc_is_safe_path` CHECK (except in `t` mode);
  - bails out if `!cmd->ok`, and sets `included=FALSE` on early return;
  - braces a dangling `else`.

  **`InsertTempfile`/`GenerateDecryption`**:
  - build strings bounded by `MAX_COMPRESSOR_STRLEN`;
  - new `valid_cipher_params` checks key size and rounds for aes, blowfish, twofish and serpent;
  - `keySize ≤ MAXKEYSIZE`, salt/checkcode lengths are checked, and `numIterations ≤ MAX_PBKDF2_ITERATIONS` (10M);
  - use `delete method` instead of `free`, and abort if `LimitDecompressionMem` fails.

  **`DecompressCallback`** "read" rejects `size<0`.
- [behavior] Extraction, test and quit fixes:
  - in `t` mode, `outfile_close` no longer closes or calls `SetFileDateTime` (it used to touch same-named files in CWD); `e` mode skips directory times;
  - `ExtractFiles` CHECKs `curfile > extractUntil` after `Decompress` (a truncated solid block used to skip files silently);
  - new `decompressing` flag; constructors init `included` and `decompressing`;
  - `~PROCESS` clears `CurrentProcess`;
  - `quit()` uses `::close(handle)` to avoid a recursive CHECK;
  - `AllowProcessing` gets `arcComment.data`.
- [64bit] `DecompressCallback` "read" uses a `FILESIZE` `mymin`; the size used to be truncated to `int`.

**`Unarc/ArcCommand.h`** (`37fc8cb`; several kinds of change, see §2)
- [behavior] In a Linux SFX (`FREEARC_SFX` + `__linux__`), when `argv[0]` has no `/`, the code resolves `readlink("/proc/self/exe")`. An SFX started via `$PATH` can now find itself.
- [harden] SFX/unarc options and the archive name with `strlen ≥ MY_FILENAME_MAX` set `ok=FALSE`. Both `-ap` copies use `strncopy` instead of `strcpy`.

**`Unarc/CUI.h`** (`37fc8cb`)
- [harden] New `cui_read_line` (a bounded `fgets`) replaces `gets()` in three prompts. This is also a compile fix: glibc doesn't declare `gets` for C++14+. On EOF:
  - the SFX prompt answers "no";
  - `AskOverwrite` answers `q`;
  - `AskPassword` answers `n`.
- [harden] `AllowProcessing` uses `strncopy` for outdir, and passes a NUL-terminated copy of the comment through `unarc_sanitize_chars`. `printf("%s",help)` replaces a non-literal format string.
- [harden] `ListFiles` loops (`while`) over empty solid blocks, bounded by `num_of_blocks-1`.

**`Unarc/FarPlugin.cpp`** (`37fc8cb`; Windows-only)
- [harden] `GetArcItem` adds NULL `arcinfo`/`dirblock` checks, a `current_block` clamp, a `while` loop over empty blocks, and static name buffers.
- [harden] `WideCharToMultiByte` with a size limit replaces `CharToOemW`, which overflowed `cFileName[MAX_PATH]`. `CloseArchive` checks `arcinfo`.

**`Unarc/gui/gui.cpp`** (`37fc8cb`; Windows-only)
- [harden] `SetComment` adds malloc NULL checks and `unarc_sanitize_chars`; `AllowProcessing` checks for a NULL `msg`.
- [harden] `PasswordDialogProc` limits input to `(pwdSize-1)/3` (666) chars, so `utf16_to_utf8` fits. It uses a braced case scope, which reindents 11 lines.

**`Unarc/unarc.cpp`** (`37fc8cb`)
- [harden] `UnarcQuit` guards against a NULL `CurrentProcess` and against re-entry (static `quitting`).

**`Unarc/unarcdll.cpp`** (`37fc8cb`; Windows DLL)
- [harden] `UnarcQuit`:
  - is NULL-safe;
  - frees `errmsg`, which the DLL's CHECK mallocs;
  - unless `decompressing`, `longjmp`s to `dll_jumper` in `decompress_thread`;
  - calls `tryClose` on the archive.

  `decompress_thread` calls `setjmp` and then clears `CurrentProcess` (8 lines reindented).
- [harden] `DLLUI::AllowProcessing` uses `strncopy`. The `FreeArcExtract` argument loop stops at `i<999`, so `argv` stays NULL-terminated.

### Plugin and process fixes

**`Compression/External/C_External.cpp`** (`b40c938`)
- [harden] New `str_replace_new` keeps `new[]`/`delete[]` paired; `str_replace` mixes allocators. `prepare_cmd` clamps `param_str` and sizes it on the heap. `parse_PPMONSTR` uses `snprintf`.
- [behavior] After an error, `ReadFromExternalProgram` keeps draining the pipe; otherwise the external program can block forever on a full pipe.
- [behavior] Write errors were ignored, because `checked_write(Buf,x)` expanded to a check of `x!=x`. `ReadFromExternalProgram` now checks the callback result itself, and `DeCompress` uses `int len=x; checked_write(Buf,len)`.

### 4x4

**`Compression/4x4/C_4x4.cpp`** (`0d3c3ef`)
- [behavior] **Data-loss fix.** Before, with no `:b` and a dictionary-less inner method (ppmd, delta, mm, tta…), `BlockSize` was 0 and compression produced an empty stream: silent data loss.
  - New `_4x4_DEFAULT_BLOCK_SIZE` is 7mb, as in upstream's `xppmd = 4x4:b7mb:ppmd`.
  - New `_4x4_compression_block_size()` picks `:b`, else the inner method's dictionary, else the default. `GetSetDeCompressionMem` uses the same size.
  - The format is unchanged, because the decoder reads block sizes from the stream.
- [behavior] `BlockSize` becomes -1 if it doesn't fit in `INT_MAX-_4x4_HEADER_SIZE`, and compression refuses `BlockSize ≤ 0` (`INVALID_COMPRESSOR`) instead of losing data.
- [harden] Adds `<limits.h>` for `INT_MAX`.
  - The reader rejects `InSize<0` or `OutSize<-1` read from the stream.
  - `Process` sets `BAD_COMPRESSED_DATA` when `OutputSize != job.OutSize` and never writes more than was decoded. This replaces the upstream `//// check that OutputSize==job.OutSize` TODO.

### Docs

**`readme.txt`** (`c3f60a2`)
- [docs] New section "ON MODERN x86_64 LINUX (Docker)". It covers:
  - build and run commands, installed paths, and manual (non-Docker) toolchain steps;
  - archives are byte-identical to the 32-bit builds;
  - `7z.so` is not built and is loaded only from `~/.FreeArc`, `/usr/lib/FreeArc` or `/usr/local/lib/FreeArc`, never from CWD;
  - post-2038 timestamps are clamped.

## 2. How the commits were split

The changes are split into 8 commits by area (report §4.3). Every file is changed in exactly one commit.

| Commit | Area | Files |
|---|---|---|
| `5dfc449` | Build system and Docker | 14: the four compile scripts, four makefiles, `unix-common.mak`, `Client7zUpdate.cpp`, `URL.cpp`, `Compression/CLS/C_CLS.cpp`, and the new `Dockerfile` and `.dockerignore` |
| `dad1474` | Haskell FFI | 10: the Haskell sources under "Haskell front end" in §1, except `ArcvProcessExtract.hs` |
| `669d2f9` | Compression core | 31: the C/C++ files under `Compression/`, except those of GRZip, 4x4, `CLS/` and `External/` |
| `51ec89c` | GRZip | 7: the sources in `Compression/GRZip/` (its makefile is in `5dfc449`) |
| `37fc8cb` | Unarc | 8: the sources in `Unarc/` (its makefile is in `5dfc449`) |
| `b40c938` | `7z.so` lookup and external processes | 3: `Client7z.cpp`, `Compression/External/C_External.cpp`, `Environment.cpp` |
| `0d3c3ef` | 4x4 data loss, arc's short-solid-block hang | 2: `Compression/4x4/C_4x4.cpp`, `ArcvProcessExtract.hs` |
| `c3f60a2` | Docs | 1: `readme.txt` |

**Files with changes of several kinds.** Six files mix changes that belong to different areas. Each went whole into one commit, so these commits contain a few changes from another area:

| File | Commit | Changes from another area |
|---|---|---|
| `ArcvProcessExtract.hs` | `0d3c3ef` | the `CInt` types of the `Begin/EndCompressionThreadPriority` imports (FFI) |
| `Client7z.cpp` | `b40c938` | `Threads.c` → `Threads.h`, a build fix |
| `Environment.cpp` | `b40c938` | the `%d` argument of a debug-only `printf` (64-bit) |
| `Compression/Common.cpp` | `669d2f9` | the `RunCommand` `getcwd`/`chdir` checks (process handling); the Unix `Taskbar_SetWindowProgressValue` stub, which is the C side of an FFI import |
| `Compression/Common.h` | `669d2f9` | the declaration of that stub |
| `Unarc/ArcCommand.h` | `37fc8cb` | the `/proc/self/exe` lookup for an SFX started via `$PATH` |

Where each change is, by hunk of `git diff c7ce7a7 c3f60a2 -- <file>` (old-file line numbers):
- `ArcvProcessExtract.hs`: `-54` short-solid-block hang; `-347` thread-priority `CInt` imports.
- `Client7z.cpp`: `-67` `Threads.h` include; `-178` and `-190` `szFindLibrary` (no loading from the current directory).
- `Environment.cpp`: `-243` debug `printf`; `-593` `PowerOffComputer` return value.
- `Compression/Common.cpp`: `-41` `MyAllocZeroed`; `-452` `GetTempDir`; `-699` and `-712` `RunCommand`; `-934` `time_based_random`; `-1112` Taskbar stub.
- `Compression/Common.h`: `-561` Unix `CHECK` heap buffer; `-636` `MidAlloc`/`BigAlloc` → `MyAllocZeroed`; `-866` `setname` overlap; `-900` `change_executable_ext` length check; `-1034` Taskbar declaration.
- `Unarc/ArcCommand.h`: `-175` `/proc/self/exe`; `-208` and `-280` option and archive-name length checks; `-220` and `-287` `-ap` `strncopy`.

**Intermediate commits don't build.** Only the complete series was built and tested; the intermediate commits were not built. `c7ce7a7` itself doesn't compile with current toolchains, and the compile fixes are spread over several commits. For example:
- arc needs the `Files.hs` imports (`dad1474`), the Taskbar stub and the LZ4 `dec2table` fix (`669d2f9`), and the `Client7z.cpp` include fix (`b40c938`), without which it has duplicate symbols;
- unarc and the SFX modules need the `gets()` replacement in `Unarc/CUI.h` (`37fc8cb`).

## 3. Unfinished, accidental or risky items

**Unfinished or accidental: none found.**
- No TODO, FIXME, XXX, `#if 0`, commented-out code or debug output was added. C_4x4 replaces an upstream `//// check` TODO with the actual check.
- Whitespace: 42 changed lines differ only in whitespace (the difference between the plain and the `-w` counts above): 41 reindented lines, all inside hunks with real changes, and the final newline that `compile-O2` lacked. No hunk is whitespace-only.

  | File | Reindented lines |
  |---|---|
  | `gui.cpp` | 11 |
  | `unarcdll.cpp` | 8 |
  | `C_GRZip.cpp` | 6 |
  | `ArcProcess.h` | 3 |
  | `Client7z.cpp` | 3 |
  | `CompressionLib.hs` | 2 |
  | `EntropyCoder.cpp` | 2 |
  | `C_External.cpp`, `HsCELS.hs`, `LzmaEnc.c`, `Errors.hs`, `Files.hs`, `unarc.cpp` | 1 each |
- `git diff --check` flags only "space before tab" at `Compression/MM/entropy.cpp` +278/+284. That indentation is copied from the original lines. All files use LF line endings.
- Nits:
  - `MyAllocZeroed`'s `alloc_debug_printf` prints a `size_t` with `%10d`. This is copied from `MyAlloc` and compiled out by default.
  - The new Unix `CHECK` never frees its message buffer (it exits right after), and prints nothing if that `malloc` fails.

**Worth a closer look in review.**
1. **Intermediate commits don't build** (§2). Only the complete series was built and tested.
2. **Output and compatibility changes:**
   - 4x4 with no `:b` over a dictionary-less method now compresses in 7mb blocks. Before, it wrote empty, data-losing streams. The decoder format is unchanged.
   - Method strings with a nonzero `mm:r` now fail to parse.
   - GRZip `:h>29` and `:l>32766` are silently clamped.
   - The 64-bit LZP memory estimate (`sizeof(uint8*)`) is twice the 32-bit one. Under memory limits (`-lc`/`-ld`), the auto-tuning can pick different GRZip parameters than the 32-bit build, so output may not be byte-identical in that edge case. The two memory-limited command lines that were compared gave identical archives (report §7.3).
   - LZ4 data written by Linux builds with the old byte-order test was corrupt. With the fix, LZ4 output matches the 32-bit reference byte for byte (report §2.2).
   - Directory times clamp at the 32-bit limit. PPMd memory above `MAX_MEM` (~4 GiB) is rejected or clamped.
3. **Decoder checks that rely on what 0.67's encoders write.** Any of them could reject a valid archive from an encoder that behaves differently (report §8). Most are also listed at the end of [unarc-security.md](unarc-security.md) as going beyond the minimum fix:
   - the `multi_de_compress_callback` guard;
   - Tornado: EOF-replay detection, `GetCount` returning an error instead of exiting, the Huffman EOB check, `shifted_out`/`flags` initialization, the 171-byte table-row limit and `overlaps()`;
   - `str_replace_new`;
   - the ArcProcess dangling-else braces;
   - the exact-size checks in GRZip (`PackedSize ≤ BlockSize+LZP_MaxMatchLen-28`) and 4x4 (`OutputSize==OutSize`).
4. **User-visible unarc/arc behaviour changes:**
   - control chars in names become `_`;
   - `.`, `..`, absolute and drive components are dropped;
   - EOF at a prompt aborts;
   - truncated solid blocks are an error, in unarc (`37fc8cb`) and in arc (`0d3c3ef`);
   - control blocks over 1 GiB and PBKDF2 counts over 10M are refused;
   - GUI passwords are limited to 666 chars;
   - `7z.so` in CWD or next to the binary is no longer loaded.
5. **Not compiled by the Linux build, so never run:**
   - `Unarc/FarPlugin.cpp` and `Unarc/gui/gui.cpp`;
   - `Unarc/unarcdll.cpp`, including the new `setjmp`/`longjmp` path in `UnarcQuit`/`decompress_thread`;
   - the Windows branches of `unarc_sanitize_chars`, `unarc_sanitize_path`, `unarc_is_device_name` and `unarc_is_safe_path`;
   - the Windows side of `C_CLS.cpp`.

   All of them except `C_CLS.cpp` were compiled syntax-only with MinGW-w64; no unit has more errors than in the original (report §7.4).
6. **Performance.** Global `-fwrapv -fno-strict-aliasing`, and `calloc` for every `MidAlloc`/`BigAlloc`. Large callocs are usually fresh zero pages, so the cost is probably small, but it hasn't been measured.
7. **Dockerfile:**
   - The patchelf soname remaps (`libncurses.so.5` → `libncursesw.so.6`, `libgmp.so.3` → `.so.10`) are ABI shims for the GHC executables only, not for the binaries they produce. Nothing tests them directly; they are exercised by GHC building the whole tree, on both base images.
   - arc is linked non-PIE through the `gcc-nopie` wrapper.
