# unarc hardening: issues, fixes, verification

Written during the port. The fixes are in commits `37fc8cb` (Unarc), `669d2f9` (REP, encryption, Delta, Tornado and CompressionLibrary), `b40c938` (C_External) and `0d3c3ef` (4x4).
Scope: `Unarc/*`, plus the decoder side of `REP/rep.cpp`, `_Encryption/C_Encryption.cpp`, `External/C_External.cpp`, `Delta/Delta.cpp`, `4x4/C_4x4.cpp`, `Tornado/{Tornado,EntropyCoder,LZ77_Coder,DataTables}.cpp` and the size guards in `CompressionLibrary.cpp` (all under `Compression/`).
Line numbers refer to commit `c3f60a2`. Errors go through the codebase's `CHECK(FREEARC_ERRCODE_*, cond, (s,"..."))` or through codec error codes. No C++ exceptions are used (`-D_NO_EXCEPTIONS`).
Signed `FILESIZE` (off_t) values are checked as `x>=0 && x<=LIMIT`. `MAX_CONTROL_BLOCK_SIZE` is 1 GiB, for both packed and unpacked control blocks. The compressed formats and the encoder output are unchanged.

Severity: **C** = critical (memory corruption, or escaping the destination directory), **H** = high, **M** = medium, **L** = low.

## Archive structure parsing: `Unarc/ArcStructure.h`

| # | Location | Issue | Sev | Fix |
|---|----------|-------|-----|-----|
| 0 | DIRECTORY_BLOCK ctor (CHECK in Common.h:564) | **Regression found on Linux:** unarc segfaulted on every archive. The Unix `CHECK()` declared `char s[256 KB]` at every use; GCC 14 -O2 doesn't share those slots, so the ctor frame reached about 7.3 MB against an 8 MB stack. | C | Fixed in `Compression/Common.h` (`669d2f9`): the buffer is now malloc'ed. Frames afterwards: `main` 512 KB, DIRECTORY_BLOCK 2.2 KB. |
| 1 | `MEMORY_BUFFER::open` L91-106 | Block pos and size came straight from the archive. A negative or huge size made `malloc(size+8)` wrap, and `file.read` then overflowed the heap. The malloc result was never checked. | C | pos and size must be >= 0, size <= 1 GiB and `size <= filesize-pos`. The malloc result is checked and the 8 padding bytes are zeroed. |
| 2 | `openCompressedCheckCRC` L109-124 | origsize unchecked (malloc wrap, NULL not checked). The buffer leaked when a CHECK fired. | H | Range check and malloc check. The decompressed buffer is handed to the MEMORY_BUFFER before the CHECKs that follow, so it is freed even if one fails. The compressor name is bounded. |
| 3 | `openWithCRCAtEnd` L127-136 | size < 4 gave a negative length. The CRC was loaded from an unaligned address. | H | Require `size>=4`. Load the CRC with `memcpy`. |
| 4 | `ARRAY::setsize` L36-40 | `new T[n]` with a negative or huge n, never checked. | H | Reject n < 0. Use nothrow `new` plus CHECK. The object stays consistent if the CHECK longjmps. |
| 5 | `skip/left/check_count` L143-147, array reads L180-202 | Reads past the buffer end. A negative or huge count became a huge allocation. | H | Every read is bounds-checked. A count must be at most `left()/min_encoded_size`. |
| 6 | loads and `readInteger` L150-168 | Unaligned `*(uint32*)` and `*(uint64*)` loads. UBSan reports them on the sample archives with the original code. | L | `memcpy` loads and 8 zero padding bytes. |
| 7 | string read L218-225 | An unterminated name made `strlen` run off the end of the buffer. | H | `memchr` for the NUL, and a CHECK if it is missing. |
| 8 | `LOCAL_BLOCK_DESCRIPTOR` L296-314 | Descriptor pos and sizes were not validated, so the block position could go negative. | H | Check the signature, 0 < sizes <= 1 GiB and `compsize <= descr_pos`. Sanitize the compressor name. |
| 9 | `FindFooterDescriptor` L328-341 | Files smaller than the 4 KiB scan window, and signature matches at the end of the buffer, caused out-of-bounds reads. | M | Clamp the window, check bounds, use an unaligned-safe compare. |
| 10 | `ARCHIVE::read_structure` L364-402 | A block count of 0 or less. `relpos > footer pos` gave negative positions. Comment lengths were unchecked (overflow). Compressor names could hold terminal escapes. | H | Count > 0, relpos range checked, comment lengths checked against `left()`, names sanitized. |
| 11 | `DIRECTORY_BLOCK` ctor L512-583 | Several problems: `total_files` was summed in an `int` (overflow); per-file arrays could be shorter than the count; an out-of-range `dir_number` read `dirs[]` out of bounds; a solid block's offset or size could lie outside the file; file counts could be negative. | C | 64-bit sum <= `left()`, array lengths checked, `dir_number < num_dirs`, block must lie inside the archive, sizes >= 0. |
| 12 | `fullname` L587-596 | `strcpy`/`strcat` of dir + name overflowed a `MY_FILENAME_MAX` stack buffer. | C | Lengths are checked once in the ctor (L577) and again in fullname, with a safe fallback. |
| 13 | sanitizers L244-284, L409-475 | Directory names were sanitized but **file names were not**, so `../../x` and `/etc/x` escaped the destination. On Windows, `C:`, `\`, device names (CON, COM1, ...) and an overlong-UTF-8 `..` did too. Control characters and C1 bytes reached the terminal. | C | `unarc_sanitize_path()` runs on every dir and file name: it drops `.`/`..` components, leading `/`, drive letters and device names, and turns control characters into `_`. `unarc_is_safe_path()` is checked again at extraction time. |

## Extraction and decryption: `Unarc/ArcProcess.h`

| # | Location | Issue | Sev | Fix |
|---|----------|-------|-----|-----|
| 14 | `outfile_open` L67-127 | The `-ap` prefix was stripped by `strlen(base)` even when the name was shorter, which read past the end, and a partial match could produce `../`. There was no final safety or length check. Some `if/else` chains had dangling-else ambiguity (-Wdangling-else). | C | Strip only at a component boundary, and strip leading delimiters. CHECK the length and `unarc_is_safe_path` (except for `t`). Return as soon as a CHECK fails (DLL mode). Explicit braces, with the behaviour unchanged. |
| 15 | `outfile_close` L141-165 | `t` set file times on a file that was never extracted. | L | Times are set only for extracted files. |
| 16 | `DecompressCallback` L167-200 | A negative or zero size from a codec gave a negative `memcpy` length or a busy loop. | M | Reject size < 0 and handle 0. |
| 17 | `InsertTempfile` L204-292 | `free()` on `new[]` memory. Fixed-size buffers overflowed on long method strings. | H | `delete[]` and bounded string building. |
| 18 | `GenerateDecryption` L312-402 | The key, salt and check-code hex strings from the archive went into fixed stack buffers **before any CRC or password check**. keySize was unchecked, and the number of PBKDF2 iterations was unbounded (DoS). | C | keySize 1..MAXKEYSIZE. Salt and check code at most 2*MAXKEYSIZE hex digits. Iterations 1..10M (`MAX_PBKDF2_ITERATIONS`, L295). Length CHECKs on every join. |
| 28 | `valid_cipher_params` L303-311, used at L344 | Key sizes and round counts from the archive reached the ciphers unchecked. `aes-8` gave SIGFPE (`i % 0`) or SIGBUS in `Aes_SetKey_Enc`, and a failed LibTomCrypt setup left the cipher state uninitialized (fuzz run 1). | C | Only supported values are accepted: blowfish 8..56 bytes with 0/16 rounds; twofish 16/24/32 with 0/16 rounds; serpent 16..32; aes 16/24/32 with 0 or 10/12/14 rounds. Defence in depth, alongside #30. |
| 19 | `ExtractFiles` L415-450 | A truncated solid block (the decompressor stopped early) was silently reported as success. | M | `CHECK(BAD_COMPRESSED_DATA, curfile > extractUntil)` (L449). |
| 20 | `quit` L548-561, ctors L458/L513 | `MYFILE::close` could CHECK, call quit and recurse. `included` was uninitialised. | L | `::close` plus removal of the partially written file. Fields are initialised. |

## Other Unarc files

| # | Location | Issue | Sev | Fix |
|---|----------|-------|-----|-----|
| 21 | `CUI.h` L44-55 (+L87, L104, L114) | `gets()` can overflow and was removed in C11/C++14. The prompts looped forever on EOF. | H | `cui_read_line()` uses `fgets`, strips `\n`/`\r`, drains overlong lines and returns FALSE on EOF. On EOF the overwrite prompt answers `q`, the password prompt `n` and the SFX prompt "no". |
| 22 | `CUI.h` L57-97, L150 | The archive comment was printed raw (terminal escape injection). The Windows conversion could overflow. Empty-block loop. | M | Sanitized copy (keeps `\t\n\r`), bounded conversion, `while` loop. |
| 23 | `ArcCommand.h` L220/L232-233, L293/L301-304 | Long `-ap`, `-p` and archive-name arguments overflowed fixed buffers through `strcpy`. | M | Length check plus `strncopy`. |
| 24 | `unarc.cpp` L19-20 | `UnarcQuit` re-entered itself and dereferenced NULL. | L | `quitting` guard and NULL check. |
| 25 | `unarcdll.cpp` | Four bugs: a CHECK from a codec callback longjmp'd at the wrong time; `errmsg` leaked; `outdir` could overflow through `strcpy`; the argv array could overflow. | M | longjmp only when not decompressing; free `errmsg`; `strncopy`; `i<999`. |
| 26 | `FarPlugin.cpp` | A long file name overflowed `cFileName` (Windows only). | C | Bounded copy. |
| 27 | `gui/gui.cpp` | Comment and password buffers overflowed, malloc was unchecked, and there was a case-label bug (Windows only). | M | Bounded copies and checks. |

## Codec fixes (decompression side)

| # | Location | Issue | Sev | Fix |
|---|----------|-------|-----|-----|
| 29 | `REP/rep.cpp` `rep_decompress` L552-675 | Sizes, counts, lengths and offsets from the stream were trusted, which gave negative and out-of-bounds `memcpy` (fuzz runs 2-3, 75 cases). | C | Several checks, all returning `BAD_COMPRESSED_DATA`: BlockSize != 0; `8 <= ComprSize <= min(INT_MAX-1024, 16*BlockSize+1MB)`; `num >= 0` with the lens/offsets/datalens tables fitting into the block; each literal length inside the block; match `len >= 0` and `0 < offset <=` data decoded so far (BlockSize once the dictionary has wrapped, tracked by a `wrapped` flag). |
| 30 | `_Encryption/C_Encryption.cpp` L129-133, L238-241, L309/L319, L365-368 | AES-CTR accepted any key size and overran `aesbuf`. `docrypt` ignored a failed `start()` and went on with an uninitialized cipher. `parse_ENCRYPTION` didn't check keySize. | C | AES-CTR accepts only 16/24/32 bytes (`CRYPT_INVALID_KEYSIZE` otherwise). `docrypt` returns `INVALID_COMPRESSOR` when `start()` fails. The key and IV buffers are zero-initialized. keySize must lie within the cipher_descriptor min..max. |
| 31 | `External/C_External.cpp` | **(a)** `prepare_cmd` L26-96: `strcat` into a fixed `param_str[MAX_METHOD_STRLEN]` with options from the method string, and unbounded copies of before/after. **(b)** ASan alloc-dealloc-mismatch, reachable from archives through the built-in `tempfile` method (container fuzz run 9): `delete` was applied to `strdup_msg` (malloc) memory and to `str_replace` (new[]) memory. **(c)** L208-210, L336: `checked_write(Buf, x)` expands to `(x = callback(..., x, ...)) != x`, an unsequenced read/write (-Wsequence-point UB) that can miss write errors. **(d)** `parse_PPMONSTR` L434-439: `%d` was given a size_t, and `sprintf` of user file names into `char cmd[100]` could overflow. | H | **(a)** before/after bounded to MAX_METHOD_STRLEN; `param_str` is `new char[]` sized from the actual lengths; the quoting semantics are unchanged. **(b)** `str_replace_new()` helper (L16-23) and `new[]` copies, so `prepare_cmd` always returns `new[]` memory, freed with `delete[]` (L93-94, L341). **(c)** A separate `len` variable. After an error, the reader thread keeps draining the pipe so the external program can't block forever. **(d)** `int(p->cmem>>20)`, and `snprintf` into cmd/ucmd[100]; on truncation the method is rejected (`delete p; return NULL`). |
| 32 | `Delta/Delta.cpp` `delta_decompress` L612-650, `unreorder_table` L338-355 | DataSize and TableSize were trusted, the table type indexed `doDiff[]/immutable[]`, skip and rows were unbounded (out-of-bounds writes, fuzz run 4), and the `reserve()` result was unchecked. | C | Reject `DataSize<0`, `TableSize<0` and `TableSize%4`. NULL checks after `reserve` (`NOT_ENOUGH_MEMORY`). `type < 2<<MAX_ELEMENT_SIZE`. `0 <= skip <= DataEnd-p`. `rows >= 0` and `N*rows <= DataEnd-p` (64-bit). `unreorder_table` reports allocation failure. |
| 33 | `4x4/C_4x4.cpp` ReaderThread L99-100, Process L204-209 | Negative InSize/OutSize from the stream. A short decompressed block made `Write()` output stale or uninitialized bytes from OutBuf. | H | Reject `InSize<0` and `OutSize<-1` (-1 marks a stored block). `OutputSize != OutSize` gives `BAD_COMPRESSED_DATA`, and OutSize is clamped to OutputSize. Stored and short last blocks still round-trip. |
| 34 | `Tornado/Tornado.cpp` L102-105, L504-506, L546, L566-567, L595 | The `bufsize` from the stream was trusted: `uint` wrap in `tornado_decompressor_outbuf_size` and in `bufsize+PAD_FOR_TABLES*2`; `2*_bufsize` signed overflow at the old L540; `dist*len` overflow in the table check; table codes looping forever on broken data. | C | Sizes are computed in 64 bits. Only values whose buffer arithmetic would overflow are rejected (`> UINT_MAX-1024`; encoders write multiples of 4 KiB up to 0xFFFFF000, which remain accepted), plus `bufsize==0`. Unsigned 64-bit match and table-size checks, and decoder errors checked after table codes. No hard-coded 1 GB limit. The match and table checks added after fuzzing are in #38. |
| 35 | `Tornado/EntropyCoder.cpp` InputByteStream L120-182 | Input buffer size `_bufsize*1.25` wrapped in 32 bits. A failed allocation was used. EOF made the decoders spin forever over a stale buffer. `get16/24/32/64` were unaligned loads (the old L159). `shifted_out` was uninitialised. | H | 64-bit size clamped to [MAXELEM, INT_MAX-MAXELEM], else `NOT_ENOUGH_MEMORY`. NULL-safe pointers. `read_chunk()`: a second empty read gives `BAD_COMPRESSED_DATA`. `memcpy` loads under FREEARC_INTEL_BYTE_ORDER, which compile to the same single load. `shifted_out = 0`. |
| 36 | `Tornado/EntropyCoder.cpp` L48/L101, L532, L653-664; `LZ77_Coder.cpp` L115 | Several issues: `OutputByteStream::anchor` was uninitialized but shifted on every flush (found by UBSan); the Huffman EOB loop ran forever on errors; `TRangeDecoder::buffer` was uninitialised; `GetCount` called `exit(1)` on bad data; GCC -Wmaybe-uninitialized on `LZ77_ByteDecoder::flags` (a false positive). | M | `anchor = NULL` and `if (anchor) anchor -= n` (output byte-identical: tor:1..12 × 8 files). The EOB loop stops on error. `buffer(0)`, with `getc` only when there is no error. `GetCount` sets the error code and clamps instead of exiting. `flags = 0`. |
| 37 | `CompressionLibrary.cpp` ReadWriteMem L662-672 (+ `multi_de_compress_callback` L470-478) | A negative size computed from broken data reached `memcpy`. | H | `size<0` gives `BAD_COMPRESSED_DATA`, in both places. |
| 38 | `Tornado/Tornado.cpp` `tor_decompress0` L518, L533-534, L546, L564-570; `Tornado/DataTables.cpp` L144-148, L172-201 | Found by the ASan fuzz campaign SEED=12 (a corrupted `-m4x4:tor` archive), then by reading the code. **(a)** A match with `len==0` (possible with `minlen==0` in the header, or with a wrapped length) made `do ... while(--len)` copy 2^32 bytes: heap overflow write. **(b)** `dist==0` on the slow route in compress_all_at_once mode let `p` step past the `p==outbuf+bufsize` wrap check: heap over-read. **(c)** Table rows of 172..256 bytes passed the old checks, but `DataTables::diff_tables`/`shift` keep up to 3 rows minus 1 byte before `outbuf`, which has only `PAD_FOR_TABLES`=512 bytes of padding: heap underflow write in the memcpy of `shift()`. Rows over 256 bytes hit an INTERNAL CHECK. **(d)** The `MidAlloc` results in the DataTables ctor and in `add()` were unchecked (NULL dereference), and `ENTRIES*=2` could overflow. In compress_all_at_once mode the list is never flushed, so table codes, which produce no output, could grow it without bound. | C | Reject `len==0`. The slow route rejects `dist==0`. A table code needs `1 <= row <= (PAD_FOR_TABLES+1)/3` (171), `1 <= rows <= INT_MAX`, `rows*row <= 2*bufsize` (64-bit), and must not overlap the previous table (`DataTables::overlaps()`). Encoders emit only 2- and 4-byte rows (`CHECK_FOR_DATA_TABLE(2/4)`, `N < MAX_TABLE_ROW`=64) and look for a new table only when `p > table_end`, so legitimate streams are unaffected, and the list grows by at most one entry per output byte. `add()` returns FALSE on allocation failure or overflow (`NOT_ENOUGH_MEMORY`), and a failed ctor allocation is detected. **Test:** a proof-of-concept script (not included) built the c7ce7a7 decoder and the new one with ASan+UBSan and fed both 5 crafted streams. The old decoder had 4 heap-buffer-overflows (len==0, 256-byte rows, dist==0, 172-byte rows); the new one rejects all 4 with -7 (`BAD_COMPRESSED_DATA`) and still decodes the stream with 171-byte rows. The SEED=12 case now fails with "archive data corrupted". |

## Verification

During the work, on the tree at the time:
- **Build:** a clean container build (Debian, g++ 14.2, makefile flags) produced unarc and the 3 .sfx modules. g++-16 and clang++ `-fsyntax-only` passed for all 4 unarc.cpp variants.
- **Round trips** (archives made by the port's `arc`, extracted with the hardened unarc):
  - [unarc-smoke.sh](harness/unarc-smoke.sh): 7 methods, l/t/x/compare, plus the stack check;
  - [unarc-rep.sh](harness/unarc-rep.sh): 5 rep variants;
  - [unarc-enc.sh](harness/unarc-enc.sh): 20 cases (aes/aes-128/aes-192/blowfish/... with and without `-hp`); a wrong password gives "wrong password", exit 2;
  - [unarc-codecs.sh](harness/unarc-codecs.sh): 31 methods (-m0..-m5, -mx, tor:1..11, delta, delta+lzma, delta+tor:5, 4x4:tor, 4x4:lzma, 4x4:b512k:grzip, 4x4:b256k:tor:3, ppmd, lzma, rep:256kb, rep:256kb+tor:3, lz4, grzip);
  - Tornado `tor:1..12` x 8 files encode byte-identically with and without the anchor fix (#36), and the new decoder (including #38) restores every file exactly ([tor-anchor.sh](harness/tor-anchor.sh), 96 cases).
- **ASan+UBSan fazip** ([final-checks.sh](harness/final-checks.sh) step 2, re-run after #38): 98 round trips (`tor`, `tor:1/2/3/5/7/9/11/12`, `4x4:tor`, `4x4:b256k:tor:3`, `delta`, `rep`, `rep:64m` x 7 files) all decoded exactly. There were **no reports on the decompression side**. Reports appeared only in the encoders (82 of the 98 runs), all pre-existing misaligned accesses that are harmless on x86: `MatchFinder.cpp:467` (`value32`), `EntropyCoder.cpp:66` (`put32`/`setvalue32`) and `Delta.cpp:511` (`delta_process`).
- **Stack:** `-fstack-usage` at the makefile flags: `main` 512 KB, `InsertTempfile` 6 KB, `GenerateDecryption` 5 KB, DIRECTORY_BLOCK ctor 2.2 KB (more than 7.3 MB before #0).
- **Windows-only files** (FarPlugin.cpp, gui/gui.cpp, unarcdll.cpp) could not be compiled at the time. They were syntax-checked later with MinGW-w64 (report §7.4).

In the final run on the committed tree (report §2.3):
- smoke-all.sh section 8 runs the unarc codec, encryption and REP suites again, and section 1 the unarc smoke test ([smoke-all.log](logs/final/smoke-all.log)).
- The ASan fuzz campaign ran once more with seed 14 (see below).
- The build's compiler warnings are listed, with counts, in [docker-final.log](logs/final/docker-final.log). The `-Wrestrict` warning that the SFX builds used to show (an overlapping `strcpy` in `MYFILE::setname`, see below) is gone. The `dbase` may-be-uninitialized warning at LZ77_Coder.cpp:503 remains; it is on the encoder side and harmless, because `dbits==0` then.

## Fuzzing

[fuzz-unarc.sh](harness/fuzz-unarc.sh) (bash + python3 stdlib) mutates archives made by the port's `arc`. There are 17 inputs: `-m0..-m4`, `-mx`, `-mppmd`, `-mlzma`, `-mrep:256kb`, `-mdelta`, `-m4x4:tor`, `-m4x4:lzma`, `-m4x4:b512k:grzip`, `-mtor:3/5/11` and an encrypted `-hp` archive. It also builds about 1,300 synthetic archives: valid ones, fixed edge cases, and random structure-aware mutations with the CRCs recomputed.
Every case runs `unarc l` and `unarc t` under a timeout; synthetic cases also run `x`/`e` into a sandbox. A case fails on a crash, a sanitizer report, a hang, path traversal, raw control characters in the output, or a wrong result for a valid archive.
[fuzz-run.sh](harness/fuzz-run.sh) builds the inputs in the container. [final-checks.sh](harness/final-checks.sh) rebuilds the ASan+UBSan unarc ([unarc-asan.sh](harness/unarc-asan.sh)), runs the campaign with the suppressions in [ubsan.supp](harness/ubsan.supp), and triages the saved cases.

| Run | Binary | Result | Follow-up |
|-----|--------|--------|-----------|
| 1 | local | 12 crashes in AES key setup (SIGFPE/SIGBUS) | #28, #30 |
| 2-3 | release | 75 REP cases (negative or out-of-bounds `memcpy`), plus `time_based_random` UB | #29; `time_based_random` was fixed in `669d2f9` |
| 4 | release | 3 crashes (Delta, Tornado/4x4) | #32-#34, #37 |
| 5, 6, container 5 and 8 | release | PASS (about 7,500-9,000 unarc runs each) | |
| container 7 | release | 29 crashes, all in GRZip | the GRZip hardening (`51ec89c`) |
| container 9 | ASan+UBSan | 225 reports in 3 classes: an alloc-dealloc mismatch in C_External, `memcpy(NULL,..,0)` at CompressionLibrary.cpp:450, and a misaligned LTC_FAST access at tomcrypt `ctr_encrypt.c:93` | #31b. The other two are outside unarc and were suppressed in `ubsan.supp`; the `memcpy(NULL,..,0)` was fixed later (see below). |
| SEED=10 | ASan+UBSan | PASS (3,280 cases, 7,448 runs) | |
| SEED=12 | ASan+UBSan | 1 crash: Tornado heap overflow (`len==0`) | #38; re-run after the fix: PASS (7,448 runs) |
| SEED=13 | ASan+UBSan | PASS (3,280 cases, 7,482 runs) | after #38 |
| SEED=14 | ASan+UBSan | PASS (3,280 cases, 7,472 runs) | final run on the committed tree ([final-checks.log](logs/final/final-checks.log)) |

## Issues found outside unarc and the decoders

Fixed later in the port (all in `669d2f9`):
- **`MYFILE::setname`** (Compression/Common.h:887): `change_executable_ext()`, called from ArcProcess.h:503, ended with `setname(utf8lastname)`, an overlapping `strcpy` (UB) that GCC reported as `-Wrestrict` in the SFX builds. `setname` now skips the copy in that case, and `change_executable_ext` checks the length before its two `strcat`s (L911). The name comes from the command line, not from the archive.
- **`Channels::Read`** (CompressionLibrary.cpp:84): the zero-size `Read(NULL,0)` probe at L450 reached `memcpy(NULL, src, 0)` (UBSan). The copy is now skipped for size 0. (The `Channels::Read` entry in `ubsan.supp` predates this fix.)
- **`compressorIsEncrypted`** (CompressionLibrary.cpp:761) copies the method with a bounded `strncopy` instead of `strcpy` into a fixed buffer.
- **`Buffer::reserve`** (Compression.h, CELS.h): the new size is computed as `size_t`, and a failed `realloc` no longer leaks or leaves dangling pointers.
- **`time_based_random`** (Common.cpp): the double-to-unsigned conversion no longer has undefined behaviour (found by UBSan in fuzz runs 2-3).

Not fixed (see also report §8):
- **`Common.h` `value16/32/64` and `setvalue*`:** misaligned loads and stores. UBSan reports them in the encoders (`MatchFinder.cpp:467`, `EntropyCoder.cpp:66`, `Delta.cpp:511`). `memcpy` versions would compile to the same instructions on x86.
- **tomcrypt `LTC_FAST`** (`ctr_encrypt.c:93`): misaligned `LTC_FAST_TYPE` accesses. Use a `may_alias`/`aligned(1)` typedef, or build with `LTC_NO_FAST`.
- **`Common.cpp` `subst`/`str_replace`:** they mix allocators (`new[]` and `malloc`/`free`). C_External works around this with `str_replace_new()`.
- **`tryRead`** (Common.h:976) truncates sizes to `int`. **`MYFILE::close`** runs its CHECK before resetting the handle, so an error recurses through `quit`. (unarc avoids this with `::close`, #20.)
- **`CompressionLibrary.cpp`:** unbounded building of method strings (about L571-589); `compressorGetDecompressionMem` (L772) modifies its argument.
- **`utf8_to_utf16`** accepts overlong forms, and can read past the end of a truncated sequence.
- **`Environment.cpp:606`:** the `localtime()` result is not checked for NULL.
- **Threads:** a codec `CHECK()` longjmps to a `jmp_buf` that belongs to another thread, and some worker threads call `exit()`.
- **Portability:**
  - `FREEARC_64BIT` is not defined on aarch64.
  - `_SC_AVPHYS_PAGES` and `RUSAGE_THREAD` are Linux-only.
  - DisPack includes `<malloc.h>`.
  - `CPU_Is_Aes_Supported`.
  - `C_LZMA.cpp:344` has a narrowing conversion.

## Remaining risks and behaviour changes

- **Not audited:** the LZMA, PPMd, LZP, Dict, MM/TTA, DisPack, LZ4 and CLS decoders. The fuzzer reaches only those used by the input archives.
- **Resource use (DoS) is still possible by design:**
  - control blocks up to 1 GiB
  - PBKDF2 up to 10M iterations
  - decompression bombs
  - the buffer sizes a Tornado/4x4 header asks for (up to about 4 GiB for Tornado; only values that overflow are rejected)
  - in Tornado compress_all_at_once mode, a table list of at most 24 bytes per output byte
- **Tornado internals:**
  - DataTables computes `N*table_len` in `int`. That overflows only for a single table over 2 GiB; the result is wrong output, not memory corruption, under `-fwrapv`.
  - The `realloc` in `HuffmanTree::build_tree` (EntropyCoder.cpp:451) is unchecked, so out-of-memory gives a NULL dereference.
  - The fast match path still accepts `dist==0`. That is a memory-safe self-copy, and checking for it would add a branch to the hot loop.
- **Extraction:**
  - unarc follows symlinks that already exist in the destination directory. It never creates symlinks itself.
  - Invalid UTF-8 in names is printed as-is; only control characters are replaced.
  - An archive whose check code is empty skips password verification, which the format allows. A wrong password then shows up as corrupted data.
- **External codecs:** the `{options}` of external codecs from arc.ini still go into a shell command; the quoting is unchanged.
- **Behaviour changes:**
  - control characters in names become `_`
  - `.`, `..`, absolute and drive components are dropped
  - EOF at a prompt aborts: overwrite answers `q`, password answers `n`
  - truncated solid blocks are now an error
  - the GUI password is limited to 666 characters
  - LSan reports the process-lifetime COMMAND buffers (ArcCommand.h:164) at exit; this is harmless, and the fuzzer runs with `detect_leaks=0`
- **Windows:** the Windows-only code (FarPlugin.cpp, gui/gui.cpp, unarcdll.cpp, and the Windows branch of the path sanitizer) was only syntax-checked with MinGW-w64 (report §7.4), never built or run.
- **Changes that go beyond the minimum fix, or tighten checks based on what 0.67's encoders write** (worth a closer look in review):
  - the `multi_de_compress_callback` guard (#37)
  - Tornado EOF-replay detection, `GetCount` returning an error instead of calling `exit`, the Huffman EOB check, and the `shifted_out`/`flags` initialisation (#35, #36)
  - the 171-byte table-row limit and `overlaps()` rejection (#38)
  - the `str_replace_new()` helper (#31)
  - the dangling-else braces (#14)
