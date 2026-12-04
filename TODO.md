# FreeArc 64-bit Modernization: Pending Issues & Remediation TODO

Independent review findings against the post-`c7ce7a7` modernization series (`5dfc449..1427cf8` on `modernize-64bit`), verified by source audit and empirical testing on Debian 13 x86_64 (GCC 14.2, Docker runtime image, and ASan/UBSan builds of `unarc` and `fazip`).

Items marked **Verified** were directly reproduced on x86_64 Linux.

---

## P0 — Critical Security, Crash & Memory-Safety Blockers

### Archive & Config Security

- [ ] **Eliminate CWD `./arc.ini` loading in `unarc` and Linux SFX (CWE-427) *(Verified)***
  - **Where:** [Unarc/ArcCommand.h](Unarc/ArcCommand.h#L87-L106), [Unarc/ArcCommand.h](Unarc/ArcCommand.h#L175-L186), [Compression/CompressionLibrary.cpp](Compression/CompressionLibrary.cpp#L840-L847)
  - **Cause:** `RegisterExternalCompressors` computes the config path from `argv[0]` (`progname`). When invoked via `$PATH`, `argv[0]` has no `/`, so `drop_dirname(name)` resolves to `./arc.ini` in the current working directory and probes it *before* `/etc/FreeArc/arc.ini`. Because `cmExternalTable` is searched ahead of built-in `cmTable`, a local `./arc.ini` can override built-in methods (including `storing`) and execute shell commands via `system()`.
  - **Fix:** Resolve the executable directory via `/proc/self/exe` on Linux (never fall back to bare `"arc.ini"` in CWD), and prevent external compressors from shadowing built-in methods unless explicitly enabled.

- [ ] **Add full path-traversal and symlink protection to Haskell `arc` *(Verified)***
  - **Where:** [ArhiveDirectory.hs](ArhiveDirectory.hs#L255-L265), [ArhiveDirectory.hs](ArhiveDirectory.hs#L282-L317), [Files.hs](Files.hs#L97-L103)
  - **Cause:**
    1. `names` (file basenames) are never sanitized; relative (`../../...`) and absolute (`/tmp/...`) paths in `names` escape `-dp` in both `arc x` and `arc e`.
    2. `storedName` runs `remove_unsafe_dirs` *before* `make_OS_native_path`, allowing backslash traversals (`..\..\`) to bypass sanitization on Linux.
    3. Neither `arc` nor `unarc` defends against pre-existing symlinks inside the extraction directory.
  - **Fix:** Normalize path separators before sanitization, disallow path separators inside `names`, strip roots and `..` components on the combined relative path, enforce an `is_safe_path` invariant matching `unarc`, and open extracted files with `O_NOFOLLOW` / `lstat` checks.

- [ ] **Reject empty sanitized paths and fix `-ap` prefix stripping in `unarc` *(Verified)***
  - **Where:** [Unarc/ArcProcess.h](Unarc/ArcProcess.h#L79-L88)
  - **Cause:** An entry sanitized down to `""` (e.g., `".."`) passes `unarc_is_safe_path("") == TRUE` and fails attempting to open the destination directory itself. `-ap` also advances `xname` by `baselen + 1` on excluded files without confirming prefix match.
  - **Fix:** Reject empty `xname` for file entries in `unarc_is_safe_path` / `outfile_open`, and only strip `-ap` when `xname` actually begins with `arc_base_dir`.

### Haskell Front-End Memory Safety & Parsing Hardening (`arc`)

- [ ] **Fix POSIX `environ` use-after-free in `mySetEnv`**
  - **Where:** [Files.hs](Files.hs#L325-L333), [Arhive7zLib.hs](Arhive7zLib.hs#L240-L241)
  - **Cause:** `mySetEnv` passes a temporary `withCString` buffer to POSIX `putenv()`, which retains the pointer in `environ[]` without copying; `withCString` immediately frees it. Called on archive open (`szOpenArchive`).
  - **Fix:** Replace `putenv` with POSIX `setenv(key, value, overwrite)`.

- [ ] **Fix control-block heap over-read and descriptor scan bounds in `ArhiveStructure.hs`**
  - **Where:** [ArhiveStructure.hs](ArhiveStructure.hs#L69-L70), [ArhiveStructure.hs](ArhiveStructure.hs#L160-L161), [ArhiveStructure.hs](ArhiveStructure.hs#L366-L393)
  - **Cause:**
    - `archiveBlockReadAll` calls `calcCRC origbuf origsize` *before* checking `decompressed_size == origsize`. For uncompressed (`storing`) blocks, `origbuf` is sized `compsize + 8`, so `origsize > compsize` reads past the heap buffer.
    - `archiveFindBlockDescriptor` computes `(size - sizeOf aSIGNATURE) `max` (len - 1)` using `max` instead of `min`, scanning past `size - 4` and risking `bufsize - 4 < 0` (`CSize(-1)` crash in `calcCRC`).
  - **Fix:** Verify `decompressed_size == origsize` before calling `calcCRC`, and change `max` to `min` in `archiveFindBlockDescriptor` while rejecting `bufsize < sizeOf aSIGNATURE + sizeOf (undefined::CRC)`.

- [ ] **Harden `arc` archive structure & encryption parsing to match `unarc`**
  - **Where:** [ByteStream.hs](ByteStream.hs#L357-L366), [ArhiveDirectory.hs](ArhiveDirectory.hs#L246-L265), [Encryption.hs](Encryption.hs#L120-L160)
  - **Cause:** Unlike `unarc` (`37fc8cb`), `arc` does not bound control-block sizes, directory/file list lengths, `dir_numbers` array indices (`!:dir`), or PBKDF2 iteration counts, and `ByteStream.openMemory` does not enforce read bounds.
  - **Fix:** Enforce bounds checks in `ByteStream.openMemory`, cap control-block sizes and PBKDF2 iterations consistently with `unarc`, and validate `dir_numbers` before indexing.

### Method Parsers & Formatters (Reachable in Both `arc` and `unarc`)

- [ ] **Fix stack buffer overflows in `parse_LZ4`, `parse_LZP`, `parse_DICT`, and `parse_REP` *(Verified — ASan & Docker `arc t` SIGSEGV)***
  - **Where:** [Compression/LZ4/C_LZ4.cpp](Compression/LZ4/C_LZ4.cpp#L170-L171), [Compression/LZP/C_LZP.cpp](Compression/LZP/C_LZP.cpp#L304-L305), [Compression/Dict/C_Dict.cpp](Compression/Dict/C_Dict.cpp#L162-L163), [Compression/REP/C_REP.cpp](Compression/REP/C_REP.cpp#L113-L114)
  - **Cause:** All four do `char str[100]; strcpy(str, param);` when `last_char(param) == '%'`, overflowing the stack on parameters of 100–511 bytes. `last_char(param)` also reads `param[-1]` when `param` is empty (`""`).
  - **Fix:** Check `param[0] != '\0'` and length `< sizeof(str)` (or parse without `strcpy`). Guard `last_char()` on empty strings across parsers and `AddExternalCompressor` ([Compression/External/C_External.cpp](Compression/External/C_External.cpp#L498-L534)).

- [ ] **Fix `ShowCompressionMethod` / `CompressionLibrary` buffer overflows and unchecked reads**
  - **Where:** [Compression/_Encryption/C_Encryption.cpp](Compression/_Encryption/C_Encryption.cpp#L328-L341), [Compression/_Encryption/C_Encryption.h](Compression/_Encryption/C_Encryption.h#L7-L12), [Compression/4x4/C_4x4.cpp](Compression/4x4/C_4x4.cpp#L354-L358), [Compression/4x4/C_4x4.cpp](Compression/4x4/C_4x4.cpp#L376), [Compression/CLS/C_CLS.cpp](Compression/CLS/C_CLS.cpp#L18-L63), [Compression/CompressionLibrary.cpp](Compression/CompressionLibrary.cpp#L358-L420), [Compression/CompressionLibrary.cpp](Compression/CompressionLibrary.cpp#L503-L553)
  - **Cause:**
    - Unbounded `sprintf` into `buf[MAX_METHOD_STRLEN]` in `ENCRYPTION_METHOD`, `_4x4_METHOD`, and `CLS_METHOD`; 1-byte overflow in `compressorIsEncrypted_Guess`.
    - `CompressWithHeader` appends `CanonizeCompressionMethod` outputs into `canonical_methods[MAX_COMPRESSOR_STRLEN]` without tracking remaining space.
    - `multi_de_compress` increments `N`, `InChan`, `OutChan`, `LocalInputs`, `LocalOutputs`, and `out_ptr` without checking `MAX_METHODS_IN_COMPRESSOR` / `output_compressors_buf` bounds.
    - `DecompressWithHeader` ignores `callback("read", ...)` return values, reading uninitialized stack bytes on EOF/error.
    - `parse_4x4` reads `param[1]` past NUL on empty parameters (`4x4::...`), and signed `char` is passed directly to `isdigit`/`isspace`/`tolower`.
  - **Fix:** Use `snprintf` with remaining-size tracking, bounds-check `multi_de_compress` arrays, check read returns in `DecompressWithHeader`, and cast to `(unsigned char)` for `<ctype.h>`.

- [ ] **Fix `parse_LZMA` optional `*mf` OOB read *(Verified — Docker `arc`)***
  - **Where:** [Compression/LZMA2/C_LZMA.cpp](Compression/LZMA2/C_LZMA.cpp#L585), [Compression/LZMA2/C_LZMA.cpp](Compression/LZMA2/C_LZMA.cpp#L612-L648)
  - **Cause:** `lzma:*mf=invalid` sets `p->matchFinder = -1`, bypasses the `if (!optional)` error check and `== INT_MAX` default, causing `ShowCompressionMethod` to index `kMatchFinderIDs[-1]` (observed printing `(null)` in Docker `arc`).
  - **Fix:** Restore/ignore invalid optional parameters instead of storing `-1`, and clamp/validate `matchFinder` before returning from `parse_LZMA`.

### Unhardened & Partially Hardened Codec Decoders

- [ ] **Validate `LZMA` `lc`/`lp`/`pb` properties in `parse_LZMA` and `lzma_decompress2` *(Verified — ASan heap-buffer-overflow)***
  - **Where:** [Compression/LZMA2/C_LZMA.cpp](Compression/LZMA2/C_LZMA.cpp#L246-L305), [Compression/LZMA2/C_LZMA.cpp](Compression/LZMA2/C_LZMA.cpp#L619-L621), [Compression/LZMA2/C/LzmaEnc.c](Compression/LZMA2/C/LzmaEnc.c#L93)
  - **Cause:** `lzma_decompress2` bypasses `LzmaProps_Decode` and feeds raw method-string `lc`, `lp`, `pb` directly into `LzmaDec_AllocateUsingProperties`. `lc + lp >= 24` wraps `768U << (lc + lp)` to 0 (32-bit overflow), and `pb >= 5` overflows `probs` tables. `lzma:fb0:mf=ht4` also causes div-by-zero in `LzmaEnc.c`.
  - **Fix:** Reject `lc < 0 || lc > 8`, `lp < 0 || lp > 4`, `lc + lp > 4` (or `<= 12` matching LZMA spec / `LzmaProps_Decode`), `pb < 0 || pb > 4`, and invalid `fb`/`hashSize`.

- [ ] **Harden `LZ4` decompression, `4x4:lz4:hc`, and `lz4.c` *(Verified — ASan heap-buffer-overflow & Docker `arc t` SIGSEGV)***
  - **Where:** [Compression/LZ4/C_LZ4.cpp](Compression/LZ4/C_LZ4.cpp#L30-L34), [Compression/LZ4/C_LZ4.cpp](Compression/LZ4/C_LZ4.cpp#L59-L73), [Compression/LZ4/lz4.c](Compression/LZ4/lz4.c#L730-L780)
  - **Cause:**
    1. `LZ4_METHOD::decompress` never validates `InSize` against `BlockSize` (and `InSize == INT_MIN` triggers `-InSize` UB), directly overflowing `In`.
    2. `LZ4_METHOD::DeCompressMem` calls unbounded `LZ4HC::LZ4_compressHC` into `job.OutBuf` (sized `BlockSize`), overflowing the heap on incompressible blocks (`4x4:lz4:hc`). Also writes `*(char*)output` without checking `*outputSize > 0`.
    3. `LZ4_uncompress_unknownOutputSize` in `lz4.c` is vulnerable to CVE-2014-4611/4715 (signed `int length` overflow rewinding `op` before `dest`) and accepts 0 match offset.
  - **Fix:** Validate `BlockSize` and `InSize` (`InSize != INT_MIN && abs(InSize) <= BlockSize`), use a size-limited LZ4HC compressor (or scratch `LZ4_compressBound` buffer), and patch/update `LZ4_uncompress_unknownOutputSize` to reject integer overflow and zero offsets.

- [ ] **Harden `LZP` decoder and parameter validation *(Verified — ASan heap-buffer-overflow)***
  - **Where:** [Compression/LZP/C_LZP.cpp](Compression/LZP/C_LZP.cpp#L62-L63), [Compression/LZP/C_LZP.cpp](Compression/LZP/C_LZP.cpp#L100-L127), [Compression/LZP/C_LZP.cpp](Compression/LZP/C_LZP.cpp#L172-L202), [Compression/LZP/C_LZP.cpp](Compression/LZP/C_LZP.cpp#L284-L321)
  - **Cause:** `LZPDecode` lacks output bounds checks (`BlockSize` isn't passed), decrements `InEnd` without checking `InEnd > In`, over-reads 12 bytes when `InSize < 12`, wraps `UINT i` to `0xFFFFFFFF` when `MinMatchLen`/`SmallestLen <= 0`, ignores negative `OutSize` (OOM) before `WRITE`, and allows `HashSizeLog < 0 || >= 31`.
  - **Fix:** Validate `parse_LZP` parameters (`BlockSize >= 12`, `MinMatchLen >= 1`, `SmallestLen >= 1`, `HashSizeLog` in `[1..28]`), validate `InSize`, and enforce strict `In < InEnd` and `Out < OutEnd` bounds inside `LZPDecode`.

- [ ] **Harden `Dict` decoder and encoder**
  - **Where:** [Compression/Dict/C_Dict.cpp](Compression/Dict/C_Dict.cpp#L48-L69), [Compression/Dict/dict.cpp](Compression/Dict/dict.cpp#L472), [Compression/Dict/dict.cpp](Compression/Dict/dict.cpp#L829), [Compression/Dict/dict.cpp](Compression/Dict/dict.cpp#L961), [Compression/Dict/dict.cpp](Compression/Dict/dict.cpp#L1181-L1283)
  - **Cause:** `DictDecode` has no input bounds checks, no output bounds checks (`BlockSize` isn't passed), an unbounded word-loading loop into a heuristically sized `words` buffer, unchecked prefix copy lengths, and unchecked `BigAlloc`/`calloc`/`malloc` returns. `dict_decompress` also lacks `InSize == INT_MIN` / `BigAlloc` NULL checks.
  - **Fix:** Pass `OutMax = BlockSize` to `DictDecode`, bounds-check every input/output/dictionary write, check all allocations, and validate `InSize`.

- [ ] **Harden `DisPack` decoder and disable release `assert()` abort**
  - **Where:** [Compression/DisPack/C_DisPack.cpp](Compression/DisPack/C_DisPack.cpp#L29-L63), [Compression/DisPack/C_DisPack.cpp](Compression/DisPack/C_DisPack.cpp#L113), [Compression/DisPack/DisPack.cpp](Compression/DisPack/DisPack.cpp#L701), [Compression/DisPack/DisPack.cpp](Compression/DisPack/DisPack.cpp#L767), [Compression/DisPack/DisPack.cpp](Compression/DisPack/DisPack.cpp#L861)
  - **Cause:** `TAG_DATA` reads `len` with zero validation against `InBufferSize` or `< 0` (direct heap overflow); `CHUNK_SIZE < 4` or negative `InSize`/`OutSize` are accepted; `DisUnFilter` calls `assert(flags != fERR)` (active because `NDEBUG` is not defined) and returns `sTRUE` even when `dest != destEnd` (leaking stale `Out` bytes); encoder underflows `BlockSize - CHUNK_SIZE` when `BlockSize < 16*kb`.
  - **Fix:** Validate `CHUNK_SIZE`, `len`, `InSize`, `OutSize` (`>= 0` and within buffer limits), replace `assert(flags != fERR)` with `return sFALSE`, require `dest == destEnd`, and reject `BlockSize < CHUNK_SIZE`.

- [ ] **Fix `Tornado` `dist == 0` hardening bypass and `HUFCODER` overflows**
  - **Where:** [Compression/Tornado/Tornado.cpp](Compression/Tornado/Tornado.cpp#L471), [Compression/Tornado/Tornado.cpp](Compression/Tornado/Tornado.cpp#L505-L513), [Compression/Tornado/Tornado.cpp](Compression/Tornado/Tornado.cpp#L537-L546), [Compression/Tornado/EntropyCoder.cpp](Compression/Tornado/EntropyCoder.cpp#L391-L466), [Compression/Tornado/MatchFinder.cpp](Compression/Tornado/MatchFinder.cpp#L171-L1022)
  - **Cause:**
    1. `669d2f9` placed the `dist == 0` check inside the `else if` slow path (line 546) *after* the fast path (line 537), which always executes for `dist == 0`.
    2. `HUFCODER` does not cap `maxbits` (`1 << maxbits` wraps at `maxbits >= 31` -> `realloc` heap overflow), does not check `realloc` for `NULL`, and `make_node` overflows `uint32` at `counter[i] >= 2^21`.
    3. `tor_decompress0` permits `bufsize` up to ~4 GiB while `WRITE` and `DataTables` use signed `int` offsets; `tor:l0`/`tor:b32b`/`tor:h0`/`tor:u0` trigger div-by-zero / `lb(0)` / infinite loop.
  - **Fix:** Reject `dist == 0` *before* the fast path at line 537, cap Huffman tree depth (e.g., `<= 24`) and check `realloc`, cap `bufsize` safely below `INT_MAX`, and validate `parse_TORNADO` parameters.

- [ ] **Harden `PPMD` decoder against SIGFPE, hangs, stack overflow, and OOM NULL deref**
  - **Where:** [Compression/PPMD/Coder.hpp](Compression/PPMD/Coder.hpp#L95-L107), [Compression/PPMD/Model.cpp](Compression/PPMD/Model.cpp#L219-L240), [Compression/PPMD/Model.cpp](Compression/PPMD/Model.cpp#L319), [Compression/PPMD/Model.cpp](Compression/PPMD/Model.cpp#L661), [Compression/PPMD/PPMdType.h](Compression/PPMD/PPMdType.h#L53-L68), [Compression/PPMD/C_PPMD.cpp](Compression/PPMD/C_PPMD.cpp#L165-L175)
  - **Cause:** `ariGetCurrentCount` divides by `range /= SubRange.scale` (SIGFPE when `scale > range` or 16-bit wrap to 0) and spins forever when `HighCount == LowCount`; `ps[MAX_O]` is 1 entry too small for order 128 (`MAX_O + 1` needed); `fpOut` OOM leaves `Buf == NULL` and still runs `DecodeFile`; `parse_PPMD` fails to clamp `MRMethod` to `[0..2]`.
  - **Fix:** Guard `scale == 0 || range < scale` and `HighCount <= LowCount` in `Coder.hpp`, size `ps[MAX_O + 1]`, abort immediately when `fpIn`/`fpOut` allocation fails, detect EOF/truncation in `PRIME_STREAM`, and validate `MRMethod` in `[0..2]`.

### Multithreading & Lifecycle Use-After-Free Bugs

- [ ] **Fix `4x4` thread-safety UAFs & data races (`tta`, `dict`, `lzma`, `cls`, `4x4` stale write) *(Verified — ASan UAF on `4x4:tta` and `4x4:dict`)***
  - **Where:** [Compression/MM/entropy.cpp](Compression/MM/entropy.cpp#L64-L68), [Compression/Dict/dict.cpp](Compression/Dict/dict.cpp#L238-L395), [Compression/Dict/dict.cpp](Compression/Dict/dict.cpp#L1174), [Compression/LZMA2/C_LZMA.cpp](Compression/LZMA2/C_LZMA.cpp#L408-L415), [Compression/CLS/C_CLS.h](Compression/CLS/C_CLS.h#L15-L16), [Compression/4x4/C_4x4.cpp](Compression/4x4/C_4x4.cpp#L204-L225), [Compression/MultiThreading.h](Compression/MultiThreading.h#L392-L393)
  - **Cause:** Commit `0d3c3ef` enabled `4x4` over dictionary-less methods; `tta` and `dict` use process-global mutable buffers/tables (immediate heap-use-after-free under `4x4:t4`), `lzma` mutates `this->dictionarySize`/`addtime` across threads, `cls` stores `callback`/`auxdata` on `this`, and `MTCompressor::WriterThread` calls `Write(*job)` before checking `job->result < 0` (writing stale `OutBuf` when codecs like `LZ4`/`LZMA` fail without updating `*outputSize`).
  - **Fix:** Eliminate mutable global state in `tta` and `dict` (pass per-call context structs or use `__thread` TLS), keep `LZMA_METHOD::DeCompressMem` const on `this`, serialize or reject unsafe codecs in `4x4`, and check `job->result < 0` before calling `Write(*job)` (or zero `job.OutSize` on error).

- [ ] **Fix `MTCompressor::Run()` and `rep_compress` thread-join UAFs *(Verified — hang & LeakSanitizer on `grzip:m5` and `4x4:rep`)***
  - **Where:** [Compression/MultiThreading.h](Compression/MultiThreading.h#L265-L266), [Compression/MultiThreading.h](Compression/MultiThreading.h#L279), [Compression/MultiThreading.h](Compression/MultiThreading.h#L302-L328), [Compression/MultiThreading.h](Compression/MultiThreading.h#L400), [Compression/GRZip/C_GRZip.cpp](Compression/GRZip/C_GRZip.cpp#L437), [Compression/REP/rep.cpp](Compression/REP/rep.cpp#L526-L534)
  - **Cause:**
    1. When `ErrCode` is already set before `Run()` (e.g., `grzip:m5`) or `SetSize` fails, `MTCompressor::Init()` spawns worker/writer threads and returns non-zero; `Run()` immediately returns without signalling/joining threads, destroying `this` while threads run. `InputBuffers.Put(NULL)` can also overflow `SyncQueue` sized to `NumBuffers`.
    2. In `rep_compress`, `if (errcode >= 0)` skips `HashingThreads.finish()` on any error (including `OUTBLOCK_TOO_SMALL` under `4x4:rep`), freeing `buf` and destroying `HashingThreads` while worker threads are active.
  - **Fix:** Check `ErrCode` *before* spawning threads in `MTCompressor::Init()` (and join any started threads on cleanup), size `InputBuffers` to `NumBuffers + 1`, reject invalid `:m` and cap `:t`/`:i` in `parse_GRZIP`/`parse_4x4`, and always call `HashingThreads.finish()` before freeing `ht`/`buf` in `rep_compress`.

---

## P1 — Broken Core Functionality, LP64 & Error-Handling Bugs

- [ ] **Fix Linux external compressors, double-free, and shell injection *(Verified)***
  - **Where:** [Compression/External/C_External.cpp](Compression/External/C_External.cpp#L73-L86), [Compression/External/C_External.cpp](Compression/External/C_External.cpp#L110-L131), [Compression/External/C_External.cpp](Compression/External/C_External.cpp#L282-L287), [Compression/External/C_External.cpp](Compression/External/C_External.cpp#L396-L493), [Compression/Common.cpp](Compression/Common.cpp#L713-L735), [Compression/Common.h](Compression/Common.h#L854-L923), [config/arc.ini](config/arc.ini#L21-L72)
  - **Cause:**
    1. Every external compressor in `/etc/FreeArc/arc.ini` fails on Linux (`arc a -mgzip` / `-mbzip2` return `rc=2` and lose stdout) due to: `Common.cpp:721-724` prepending `./` to relative commands in an empty temp dir; `C_External.cpp:120` checking `dup2(fdPipe[mode], fdStd) != 0` (always fails for stdout fd `1`, permanently redirecting stdout); and `Common.cpp:726-729` calling blocking `system()` *before* `WaitThreads` (deadlocking pipes and leaking `SynchronizeConio` lock on `chdir` failure).
    2. `C_External.cpp:283` (`outfile = "data7777";`) invokes compiler-generated shallow copy of `MYFILE` from a temporary whose destructor frees `utf8name`/`oemname`, causing UAF and **double-free** (observed in `unarc t`) and deleting `./data7777` in CWD.
    3. `prepare_cmd` passes unescaped archive `p->options` into `system()` (OS command injection if any `unpackcmd` uses `{options}`).
    4. `parse_EXTERNAL` can overflow `option_strings[MAX_METHOD_STRLEN]`; `parse_PPMONSTR` leaves `solid`/`useHeader`/`defaultopt`/`options[0]` uninitialized; `AddExternalCompressor` truncates sections at 512 bytes instead of `MAX_EXTERNAL_COMPRESSOR_SECTION_LENGTH`.
  - **Fix:** Replace `system()` + stdio-swapping with `fork()`/`execvp()` (setting child stdin/stdout via `dup2(...) == -1` check and running `WaitThreads` concurrently with child, then `waitpid`), remove `./` prefixing for `$PATH` commands, add `outfile.setname(...)` (and delete `MYFILE` copy ctor/assignment), validate/reject shell metacharacters in `{options}`, initialize all `EXTERNAL_METHOD` fields in the constructor, and fix bounds in `parse_EXTERNAL` and `AddExternalCompressor`.

- [ ] **Fix `TTA` `exit(1)` abort, 4 GiB truncation, and `mm`/`tta` empty-file round-trip *(Verified)***
  - **Where:** [Compression/MM/tta.cpp](Compression/MM/tta.cpp#L79-L97), [Compression/MM/tta.cpp](Compression/MM/tta.cpp#L247), [Compression/MM/tta.cpp](Compression/MM/tta.cpp#L281-L486), [Compression/MM/entropy.cpp](Compression/MM/entropy.cpp#L142-L216), [Compression/MM/mm.cpp](Compression/MM/mm.cpp#L152-L254), [Compression/MM/C_MM.cpp](Compression/MM/C_MM.cpp#L59-L97), [Compression/MM/C_TTA.cpp](Compression/MM/C_TTA.cpp#L71-L107)
  - **Cause:** `malloc1d(0, 1)` (reached on 12-byte `bytes_read == 0 && bit_array_size == 0`) or any OOM calls `exit(1)`; `raw_data == 1` truncates `frame_len * sizeof(sint32)` (4 GiB) to `int(0)` in `READ(...)`; `bit_array_read_bits` wraps at 512 MiB; `buf1` leaks on error; `mm_decompress`/`tta_decompress` fail on 0-byte empty inputs produced by their own encoders; `sscanf("%d*%d")` accepts negative channels/widths/modes.
  - **Fix:** Propagate `FREEARC_ERRCODE_NOT_ENOUGH_MEMORY` / `BAD_COMPRESSED_DATA` instead of `exit(1)`, check `frame_len * sizeof(sint32) <= INT_MAX`, use `uint64` bit offsets, use `READ_OR_EOF` for initial headers so empty inputs round-trip cleanly, and validate positive ranges in `parse_MM`/`parse_TTA`.

- [ ] **Fix `grzip:b0b` SIGFPE and second `GRZip_LZP_Encode` error check *(Verified — SIGFPE `rc=136`)***
  - **Where:** [Compression/GRZip/C_GRZip.cpp](Compression/GRZip/C_GRZip.cpp#L174), [Compression/GRZip/C_GRZip.cpp](Compression/GRZip/C_GRZip.cpp#L199-L205), [Compression/GRZip/C_GRZip.cpp](Compression/GRZip/C_GRZip.cpp#L705-L711), [Compression/GRZip/C_GRZip.cpp](Compression/GRZip/C_GRZip.cpp#L751-L788)
  - **Cause:** `BlockSize == 0` makes `imem == 0`, triggering integer divide-by-zero in `GetSetDeCompressionMem` (verified via `arc a -mgrzip:b0b:l -lc2m`). In the encoder, the second `GRZip_LZP_Encode` call checks only `GRZ_NOT_ENOUGH_MEMORY` and misses `GRZ_NOT_COMPRESSIBLE` (`-4`).
  - **Fix:** Reject `BlockSize == 0` in `parse_GRZIP` (and guard `imem > 0`), and handle `Result < 0` after the second `GRZip_LZP_Encode`.

- [ ] **Fix Serpent encryption LP64 bug on ARM64 / non-x86_64 and cipher parameter checks**
  - **Where:** [Compression/_Encryption/headers/tomcrypt_macros.h](Compression/_Encryption/headers/tomcrypt_macros.h#L13-L17), [Compression/_Encryption/ciphers/serpent.c](Compression/_Encryption/ciphers/serpent.c#L465-L507), [Compression/_Encryption/C_Encryption.cpp](Compression/_Encryption/C_Encryption.cpp#L355-L391)
  - **Cause:** `ulong32` is `unsigned long` (64-bit) on LP64 platforms other than x86_64/sparc64; `serpent_setup` assumes 4-byte `ulong32`, over-reading 64 bytes from 32-byte keys and corrupting 32-bit rotations. `serpent_setup` also accepts 0-byte keys, and `parse_ENCRYPTION` lacks strict key/IV hex validation.
  - **Fix:** Typedef `ulong32` to `uint32_t` (via `<stdint.h>`), reject `key_len < 16` / `num_rounds != 0` in `serpent_setup`, and add `"memory"` clobbers to x86_64 `STORE32H`/`LOAD32H`/`STORE64H`/`LOAD64H` inline asm.

- [ ] **Fix remaining LP64 truncations and platform inconsistencies**
  - **Pre-1970 timestamps *(Verified)*:** [Unarc/ArcStructure.h](Unarc/ArcStructure.h#L569) zero-extends `read4()` to 64-bit `time_t` (displaying 1969-12-31 as `2106-02-06`), while [Environment.cpp](Environment.cpp#L604) / [Compression/Common.cpp](Compression/Common.cpp#L703) clamps `< 0` to `INT_MAX` (`2038-01-19`). Make sign handling consistent across `arc` and `unarc`.
  - **`clipToMaxInt`:** [Utils.hs](Utils.hs#L1007) / [ArhiveFileList.hs](ArhiveFileList.hs#L599-L605) clamp to `maxBound :: Int` (`2^63 - 1`) instead of `maxBound :: CInt` (`2^31 - 1`), wrapping 2–4 GiB files negative across `CInt`.
  - **`4x4` `BlockSize` & `mem` underflow:** [Compression/4x4/C_4x4.cpp](Compression/4x4/C_4x4.cpp#L104-L106) truncates 64-bit `_4x4_BUFFER_SIZE` to signed `int BlockSize`; line 331 underflows unsigned `mem` when `mem < 32*kb`.
  - **Codec `MemSize` -> `int`/`unsigned` mismatches:** [Compression/CompressionLibrary.cpp](Compression/CompressionLibrary.cpp#L629-L639) (`doit()` returns `int` for memory queries >= 2 GiB); [Compression/REP/C_REP.h](Compression/REP/C_REP.h#L3-L4) (`unsigned` vs `MemSize` function-pointer cast) and [Compression/REP/rep.cpp](Compression/REP/rep.cpp#L562-L682) (`>= 2 GiB` single-chunk `int` offset overflow); [Compression/LZMA2/C_LZMA.cpp](Compression/LZMA2/C_LZMA.cpp#L425-L427) (`dictionarySize`/`hashSize` truncated to `int`); [Compression/DisPack/C_DisPack.cpp](Compression/DisPack/C_DisPack.cpp#L29) (`InBufferSize` truncated to `int`); [Compression/LZP/C_LZP.cpp](Compression/LZP/C_LZP.cpp#L256-L259) (`lb(mem/16)` assumes 4-byte pointers); [Compression/Common.cpp](Compression/Common.cpp#L244-L264) (`parseMem64` shift `>= 64` UB — verified via UBSan); [Environment.cpp](Environment.cpp#L581-L591) (`GetMaxBlockToAlloc`/`GetTotalMemoryToAlloc` hardcoded to `INT_MAX`).
  - **Colon filenames in `unarc` *(Verified)*:** [Compression/Common.h](Compression/Common.h#L72) lists `:` in `UNSUPPORTED_PATH_DELIMITERS` on Unix, turning valid Unix filenames like `12:00.log` into `12/00.log` in `unarc`.

- [ ] **Fix `URL.cpp`, `Client7z.cpp`, `unarcdll.cpp`, `Files.hs`, and `Common.h` error handling**
  - [URL.cpp](URL.cpp#L346-L352), [URL.cpp](URL.cpp#L386-L428): Bound `WriteMemoryCallback` to caller buffer size (prevents heap overflow if server ignores `Range:`), check `curl_easy_perform` return value, update `url->curpos`, and reject negative `Content-Length`.
  - [Client7z.cpp](Client7z.cpp#L222-L238), [Client7z.cpp](Client7z.cpp#L1568-L1612): Wrap `szInitLibrary()` in `try/catch` inside `c_szCheckType`, `c_szDefaultExtension`, and `c_szFindFormatForArchiveName` (prevents `std::terminate` across `extern "C"` if a broken `7z.so` exists), reset `codecs` on failure, and bound `wcscpy`/`wcscat` against `extensionSize`/`arcTypeSize`.
  - [Unarc/unarcdll.cpp](Unarc/unarcdll.cpp#L142-L145), [Unarc/unarcdll.cpp](Unarc/unarcdll.cpp#L202-L215), [Unarc/CUI.h](Unarc/CUI.h#L107): Align `DLLUI::Abort` event name (`"error"` vs `"quit"`), free `ui` and avoid leaking C++ objects across `longjmp`, and make CUI `'q'` route through `PROCESS::quit()`.
  - [Files.hs](Files.hs#L473-L477) & [Compression/Common.h](Compression/Common.h#L298-L303): Check `c_realpath` for `NULL` before `peekCFilePath`, and check `_tstat()` return value in `dir_exists`.
  - [Compression/Common.cpp](Compression/Common.cpp#L794-L803): Add mutex synchronization and fix off-by-one OOB write at `TemporaryFiles[100]`.

---

## P2 — Build System, Docker Packaging & Test Coverage

- [ ] **Fix Dockerfile runtime gaps *(Verified)***
  - **Where:** [Dockerfile](Dockerfile#L88-L107)
  - Add `ca-certificates` so `libcurl` `https://` URLs work (currently `/etc/ssl/certs/ca-certificates.crt` is missing).
  - Remove unused `libncurses6` (`ldd` confirms neither `arc` nor `unarc` links it).
  - Consider adding a non-root `USER` (or documenting root default) and shipping working Linux external compressor configs in `/etc/FreeArc/arc.ini`.

- [ ] **Harden build scripts and makefiles *(Verified)***
  - **Where:** [unix-common.mak](unix-common.mak#L22), [compile](compile#L1-L25), [compile-O2](compile-O2#L1-L2), [Compression/compile](Compression/compile), [Unarc/makefile](Unarc/makefile#L1-L22), [Documentation/modernization/README.md](Documentation/modernization/README.md#L412)
  - Move `TEMPDIR` from predictable world-writable `/tmp/out/FreeArc` (CWE-377) to a workspace-local directory (e.g., `./build`).
  - Add `set -e` to `compile` and `Compression/compile`, and forward `"$@"` instead of `$1 $2 $3` in `compile-O2`.
  - Make standalone `make -C Unarc unix` work without requiring top-level `./compile` to generate `../common.mak` first (verified failing on clean checkout).
  - Explicitly add `-Wl,-z,noexecstack` to `Unarc/makefile` `UNIX_LINK_FLAGS` (matching the modernization report) and `-DNDEBUG` to release flags.
  - Propagate `-fno-strict-aliasing -fwrapv` to standalone build scripts (`Compression/Tornado/compile.sh`, `Compression/_Examples/compile-FAZip`, `win32-common.mak`).

- [ ] **Expand fuzzing and sanitizer regression harnesses**
  - Extend ASan/UBSan test coverage beyond `GRZip`/`Tornado`/`REP`/`Delta`/`MM`/`TTA` to cover `LZ4`, `LZP`, `Dict`, `DisPack`, `LZMA`, `PPMD`, multithreaded `4x4:<codec>`, method-string parsers (`parse_*` / `ShowCompressionMethod`), external compressors, and Haskell `arc` extraction safety.
