# FreeArc 0.67 on 64-bit Linux: modernization report

This report describes the port of FreeArc 0.67 to 64-bit Linux: what was changed and why, how the result was tested, what the tests showed, and what was learned along the way. It is meant to let a reviewer check the work without repeating it. The supporting documents, the test scripts and the logs are in this directory (§9).

- **Repository:** `OSS-App-Forks/freearc`, branch `modernize-64bit`.
- **Base:** `c7ce7a7`, "Restore licenses, modernize arc.groups/arc.ini, and add Unix config fallback". This is the FreeArc 0.67 alpha source release (2014) with UTF-8 text and LF line endings.
- **Code changes:** 8 commits, `5dfc449` to `c3f60a2`: 76 files, +1596/−571 (§4.3). This documentation was added afterwards, in a commit that changes no code.
- **Links:** links to source files are relative, and their line numbers are those of `c3f60a2`.

## 1. Summary

FreeArc 0.67 was written for 32-bit Windows and 32-bit Linux, with GHC 6.10 for the Haskell front end and the GCC of its time for the C++ compression library. With a current x86_64 toolchain it doesn't compile. Making it compile is the smaller part of the work: a build that only fixes the compile errors can't test or extract the archives it writes, and it crashes on most methods. The reason is that the Haskell–C interface, several codecs and the archive directory assume 32-bit types.

The port:
- **builds** arc, unarc and the three Linux SFX modules natively for x86_64, with GHC 6.10.4 and the distribution's GCC: GCC 14 on Debian 13 and GCC 13 on Ubuntu 24.04. The Docker build uses pinned, checksummed downloads, and the runtime image is 144 MB;
- **passes 61 of 62 cases** of the test matrix on both distributions, and as an unprivileged user without a home directory. The one failure is a malformed method string, which the original rejects too;
- **keeps the archive format.** Its archives are byte-identical to those of a 32-bit build of the original in all 53 comparable cases, and each build reads the other's archives;
- **fixes about 20 bugs of the original 0.67** that the testing turned up, including:
  - silent data loss with `4x4`;
  - path traversal in `unarc`;
  - loading `7z.so` from the current directory;
- **hardens** unarc and the decoders against malformed archives. unarc was fuzzed under AddressSanitizer.

What the port had to deal with is collected in the porting notes (§5). In short:
- 50 of the 266 Haskell `foreign import`s had types that are wrong on LP64;
- the PPMd model keeps pointers in structures sized for 4-byte pointers;
- MM and TTA use `long`;
- GRZip sizes a table of pointers with `sizeof(uint32)`;
- the archive directory would have been written with 8-byte file times;
- the code relies on undefined behaviour that current GCC optimises on.

## 2. Results at a glance

### 2.1 Test matrix

The matrix has 62 cases: 55 method/option strings and 7 encryption setups. Each case runs these steps on a 14-file, 25.6 MB corpus (§3.2):
1. `arc a`, `arc t`, and `arc x` with a comparison against the input;
2. `unarc t`, and `unarc x` with a comparison against the input.

| Build | Pass | Fail | Log |
|---|---|---|---|
| Port, Debian 13 / GCC 14 | **61** | 1 | [mx-final.log](logs/final/mx-final.log) |
| Port, Ubuntu 24.04 / GCC 13 | **61** | 1 | [mx-final-ubuntu.log](logs/final/mx-final-ubuntu.log) |
| Port as uid 4242 with `HOME=/nonexistent` | **61** | 1 | [mx-final-user.log](logs/final/mx-final-user.log) |
| 32-bit reference build of the original (§3.1) | 59 | 3 | [mx-ref-full.log](logs/ref32/mx-ref-full.log) |

- **The port's failure** is `-mppmd:o16:m192`. That string is invalid syntax, and every build rejects it. The valid form, `-mppmd:16:192mb`, passes in both the port and the reference, with 8,282,173 bytes in each ([mx-final-extra.log](logs/final/mx-final-extra.log), [mx-ref-full-extra.log](logs/ref32/mx-ref-full-extra.log)).
- **The reference's three failures** are that same invalid string plus two upstream bugs:
  - `-m4x4:ppmd` hangs.
  - `-mmm+tta` writes an archive that the reference's own `arc t`/`arc x` reject with "read error (bad media?) in compression algorithm tta". The port reads that archive and reports "All OK".

### 2.2 Compatibility with the original

| Check | Result |
|---|---|
| Archive bytes, port vs the 32-bit reference (matrix) | **53 / 53 identical**. Two kinds of case are left out: encryption (the salt is random) and `-m4x4:ppmd` (the reference hangs). |
| Archive bytes, Debian/GCC 14 build vs Ubuntu/GCC 13 build | 54 / 54 identical |
| Archive bytes, second corpus: 52 arc command lines, including the `-lc`/`-ld` memory limits | 51 identical; 1 reference hang |
| Raw codec streams via fazip (86 methods × 11 files = 946 streams) | 852 identical. 61 differ and 33 have different exit codes; all are explained in §7.3. |

fazip is the standalone codec driver in `Compression/_Examples`. It compresses and decompresses a file with any FreeArc method, without the archive layer.

In the cross-reading check, each build decodes the other build's output. A single check is one of:
- a fazip decode;
- an `arc t`, `arc x`, `unarc t` or `unarc x` of one archive, with contents and mtimes compared;
- an SFX run (cross-build only).

| Decoder ← encoder | OK | Fail | What the failures are |
|---|---|---|---|
| 64-bit port ← port | 1183 | 0 | — |
| 32-bit reference ← port | 1169 | 16 | the original's TTA decoder bug (10); `grzip:h29` and `grzip:h30` (which the port clamps to `h29`) need more memory than a 32-bit process has (6) |
| 64-bit port ← reference | 1115 | 50 | empty streams that the reference wrote for 4x4 (44, the upstream data-loss bug); undecodable `mm:r1` streams (6) |
| 32-bit reference ← reference | 1103 | 60 | the original can't decode its own output: the same 44 + 6, plus its TTA bug (10) |

The totals differ between rows because the two encoders don't produce the same set of outputs (§7.3). The reference can't run `tor:9`/`tor:10`, crashes on some `mm:r1` streams and hangs on `-m4x4:ppmd`. The port rejects `mm:r1`.

Every failure comes from a bug in the original or from a documented, deliberate difference. None is a decoding bug in the port. The logs are [ref-compare.log](logs/final/ref-compare.log) and the step logs in [logs/final/cmp](logs/final/cmp).

### 2.3 Final run on the committed tree

All checks were repeated on a `git archive` export of the committed tree (`4050237`, the tree of `c3f60a2`).

| Check | Result | Log |
|---|---|---|
| Docker build, Debian 13 and Ubuntu 24.04 | OK. The build-stage self-test (`arc a`, `arc t`, `unarc t`) prints "All OK". | [docker-final.log](logs/final/docker-final.log), [docker-final-ubuntu.log](logs/final/docker-final-ubuntu.log) |
| Docker build with `--no-cache` (fresh downloads) | OK. The GHC and p7zip sha256 checks pass. | [nocache-build-excerpt.log](logs/final/nocache-build-excerpt.log) |
| Image binaries vs a separate build of the same tree | arc, unarc and arc.linux.sfx are identical | [final-verify.out](logs/final-verify.out) |
| Non-executable stack (`GNU_STACK`) | RW, not RWX, on arc, unarc and all 3 SFX modules | [final-verify.out](logs/final-verify.out) |
| Matrix: Debian, Ubuntu, unprivileged user | 61 / 1 each; `-mppmd:16:192mb` passes | §2.1 |
| Archive bytes vs the 32-bit reference; Debian vs Ubuntu | 53 identical (1 missing in the reference); 54 identical. The reference's `-mmm+tta` archive reads "All OK" with both arc and unarc. | [cmp-arcs.log](logs/final/cmp-arcs.log) |
| smoke-all (9 sections, listed below the table) | all OK | [smoke-all.log](logs/final/smoke-all.log) |
| Determinism under malloc perturbation | 5 / 5 identical | [det2.log](logs/final/det2.log) |
| fazip under ASan + UBSan | round trips: 550 OK, 0 bad. 480 corrupted streams: 0 hangs, 0 crashes, 0 ASan reports. Perturbation: 256 / 0. | [verify3.log](logs/final/verify3.log) |
| 4x4 suite | 61 / 0 | [x4verify.log](logs/final/x4verify.log) |
| unarc fuzzing under ASan (seed 14: 3,280 cases, 7,472 runs) | PASS: no crashes, hangs, path traversals, control characters or wrong output | [final-checks.log](logs/final/final-checks.log) |
| Reference comparison (§2.2) | Same as §2.2, line for line: 51 identical archives plus the reference's `-m4x4:ppmd` hang; 852 identical fazip streams; cross-reading 1183/0, 1169/16, 1115/50 and 1103/60 | [ref-compare.log](logs/final/ref-compare.log) |

The 9 smoke-all sections are:
1. unarc smoke test.
2. Per-method round trips with arc and unarc.
3. The same round trips under glibc malloc perturbation.
4. Encryption, including a wrong password, which must fail.
5. Determinism: the same input archived twice gives identical archives.
6. Timestamps, including the 2038 clamp.
7. SFX modules. The mini and tiny modules must reject methods they don't include, and they do.
8. unarc codec, encryption and REP suites.
9. 7z.so lookup.

## 3. How it was tested

### 3.1 Builds

| Build | How it was built | Image size |
|---|---|---|
| Port | The branch's [Dockerfile](../../Dockerfile), with `BASE=debian:trixie-slim` (the default, GCC 14) and with `BASE=ubuntu:24.04` (GCC 13) | 144 MB / 135 MB |
| 32-bit reference | The original `c7ce7a7` compiled as an i386 program, which is the platform FreeArc 0.67 was written for | — |

The reference is the yardstick for "the format is unchanged".
- **How it's made:** [mkref32.py](harness/mkref32.py) takes 19 whole files from the port and applies 8 edits in 5 files. The tests used the result recorded in [ref32.patch](harness/ref32.patch) (24 files). Run on `c3f60a2`, the script adds one hunk to that patch: error checks in `RunCommand` that reached the port after the reference was built and that only matter when `getcwd` or `chdir` fails ([harness/README.md](harness/README.md)).
- **What the patch contains:**
  - build fixes;
  - two fixes that make it behave like the original Windows build: zero-filled big allocations (Windows' VirtualAlloc zero-fills) and the LZ4 byte order (§5.4);
  - determinism fixes, and fixes that touch only error paths.
- **What it doesn't contain:** 64-bit ports, FFI changes or hardening.
- **Toolchain:** GHC 6.10.4 i386 on `debian:bookworm-slim` i386 ([ref32.Dockerfile](harness/ref32.Dockerfile)).

### 3.2 Corpora and cases

**Matrix corpus:** 14 files and an empty directory, 25,637,519 bytes, with fixed mtimes:
- text: 18 MB of random words, a list of numbers and repetitive prose;
- an empty file, a Unicode name (`юникод-ñ-日本.txt`) and a directory name with spaces;
- two ELF binaries (one named `ls.exe`), a 16-bit stereo WAV and a 24-bit BMP;
- random data, zeros, long-distance repeats and table-like records.

**Matrix cases** (55 method strings and 7 encryption setups; script: [matrix.sh](harness/matrix.sh)):
- Presets (20): `-m0`…`-m9`, `-mx`, `-m1x`…`-m9x`.
- Single methods (20): storing; lzma, `lzma:max` and `lzma:mfbt4:d64m`; ppmd and the malformed `ppmd:o16:m192`; lz4 and `lz4:hc`; lzp; grzip and `grzip:m4`; tor levels 1, 3, 5, 7, 9, 11, 12 and 16; tta.
- Combinations (12): lzp+ppmd, rep+lzma, rep:1g+tor, delta+lzma, exe+lzma, dict+lzp+ppmd, mm+tor, mm+tta, dispack+lzma, 4x4:lzma, 4x4:tor:3, 4x4:ppmd.
- Solid-block options (3): `-mx -s-`, `-m4 -s-` and `-m4 -s1m`.
- Encryption (7), all over `-m3`: default, aes, blowfish, twofish, serpent, aes+serpent, and encrypted headers (`-hp`).

**Reference-comparison corpus:** 15 files, 9,986,906 bytes, with fixed mtimes:
- 11 files that every codec is run on: text (numbers, prose, Haskell source), random data, an ELF binary, WAV in four sample formats, raw 16-bit audio and a 24-bit BMP;
- a subdirectory with an empty file, a Unicode name and a nested directory, and an empty directory.

All codec parameters are given explicitly, so neither build can pick a memory-dependent default. The script is [ref-compare.sh](harness/ref-compare.sh).

### 3.3 Other checks

- **unarc fuzzing under AddressSanitizer:** mutated and crafted archives. It checks for crashes, hangs, path traversal, control characters in names and wrong output ([unarc-security.md](unarc-security.md)).
- **Codec robustness:** fazip under ASan + UBSan, with round trips, corrupted streams and random perturbation.
- **Uninitialised memory:** glibc malloc perturbation (`MALLOC_PERTURB_`) catches reads of uninitialised memory. The determinism checks run under it too.
- **4x4 regression suite:** includes an archive written by the unfixed `4x4:ppmd`.
- **Windows-only code:** compiled in syntax-only mode with MinGW-w64 GCC 14, original vs port. The Windows build itself is out of scope.

The scripts, and how they were run, are described in [harness/README.md](harness/README.md).

## 4. The port

### 4.1 Goals and decisions

**Goals:**
- native x86_64 builds of arc, unarc and the SFX modules with the toolchain of current distributions;
- no change to the archive format or to the compressed output: a 64-bit build must write the same bytes as the 32-bit FreeArc 0.67, and each must read the other's archives;
- safe handling of untrusted archives in the code that reads them.

**Decisions:**
- **GHC 6.10.4, not a current GHC.** The Haskell front end was written for GHC 6.10. For example, it uses `threadsafe` foreign imports and the GHC 6.10 base library. Moving it to a current GHC would be a project of its own. The x86_64 binary distribution of GHC 6.10.4 still runs on current distributions with two adjustments (§5.6).
- **A real LP64 port, not `-m32`.** 32-bit binaries would avoid the type problems. But they need an i386 userland, and they keep the 32-bit address space, which some FreeArc methods outgrow (§7.3). So instead:
  - types are fixed at the FFI boundary and in the C++ codecs;
  - every on-disk field keeps its width;
  - the result is checked byte for byte against a 32-bit build of the original.
- **The upstream build system.** The existing compile scripts and makefiles build arc, unarc, the SFX modules and fazip. They were fixed, not replaced.
- **Undefined behaviour:** UB that GCC 13/14 exploits is fixed where it was found. Everything is also compiled with `-fwrapv -fno-strict-aliasing`, because the code relies on signed wraparound and type punning.
- **Hardening:** the decoders and unarc are hardened against malformed and malicious archives. Errors are reported through the code base's own `CHECK` macro and error codes; the code is compiled without C++ exceptions.
- **Docker as the reference build:** three stages: toolchain, build with a self-test, and runtime.
  - The GHC 6.10.4 and p7zip 9.04 downloads are pinned by sha256 ([lines 33–67](../../Dockerfile#L33-L67)).
  - patchelf remaps sonames only inside the GHC binaries.
  - A non-PIE gcc wrapper is passed to GHC with `-pgm*` options; the system compiler is not replaced.
  - The runtime stage installs arc, unarc, `freearc{,-mini,-tiny}.sfx`, `/etc/FreeArc/arc.{ini,groups}` and the docs ([lines 88–107](../../Dockerfile#L88-L107)).

### 4.2 How the work went

The problems came up roughly in this order:

1. **Build.** A toolchain image with the GHC 6.10.4 x86_64 binary distribution and the distribution's GCC. The sources needed:
   - bash shebangs on the compile scripts, and no `-march=i486`;
   - `C_LZ4.o` and `C_DisPack.o` in arc's link list;
   - `Client7z.o` compiled as gnu++98, because the p7zip 9.04 headers have narrowing `HRESULT` case labels;
   - Threads.h instead of Threads.c in Client7z.cpp, which gave duplicate symbols;
   - the libcurl ≥ 7.55 API in URL.cpp;
   - a Unix stub for `Taskbar_SetWindowProgressValue`;
   - `System.Posix.Internals` imports in Files.hs, and `ccall` instead of `stdcall`, which GHC rejects on x86_64;
   - a replacement for `gets()`, which C++14 no longer declares.

   The `compile` script also had to stop hiding GHC's exit status (§5.6).
2. **The FFI boundary.** The first binaries that linked:
   - failed every `arc t` and `arc x` with "unknown (de)compression error 4294967287";
   - reported "attempt to call a nil value" from the Lua layer;
   - crashed with `-m2` and higher;
   - couldn't load their configuration when `~/.FreeArc` or `/etc/FreeArc` didn't exist.

   An audit of all 266 live `foreign import`s against their C prototypes found 50 wrong types ([ffi-audit.md](ffi-audit.md), §5.1). After those fixes, every tested method round-tripped except PPMd.
3. **The codecs.** PPMd keeps pointers in 12-byte heap units, so it crashed on 64-bit; its links became 32-bit offsets (§5.3). MM and TTA had `long` in sample code and in the WAV header structures. GRZip's LZP table overflowed its allocation. `Buffer::reserve` truncated sizes.
4. **The archive format.** The FFI audit also showed that file times would be written as 8 bytes into a 4-byte field (§5.2). A 64-bit build reads such archives back without complaint, so round-trip tests can't catch format changes. That is why the 32-bit reference build was made (§3.1). The port's archives and raw codec streams were compared with the reference's byte for byte (§2.2).
5. **Bugs of the Linux build.** Two bugs affect the 32-bit Linux build of 0.67 as well, so they aren't LP64 problems (§5.4):
   - LZ4's byte-order test took the big-endian path on x86 Linux;
   - Linux allocations weren't zero-filled the way Windows' `VirtualAlloc` allocations are, and the TTA bit writer relies on that.
6. **Hardening and fuzzing.** unarc's archive parsing and the decoders were hardened ([unarc-security.md](unarc-security.md)).
   - A fuzzer for unarc, run under ASan, found heap overflows in the Tornado decoder (seed 12).
   - A corruption test of fazip crashed 5 times in GRZip before its decoder was bounded.
   - While unarc gained checks, it started to crash on every archive: the Unix `CHECK` macro put a 256 KB buffer on the stack at every use (§5.4).
7. **Determinism and upstream bugs.**
   - glibc malloc perturbation made 15 of 256 round trips differ. The causes were GRZip's uninitialised `AdaptiveBlockSize` and the allocations of step 5.
   - The matrix case `-m4x4:ppmd` exposed two upstream bugs at once. 4x4 wrote empty streams over methods without a dictionary, which is silent data loss. And arc then looped forever on the resulting short solid block.
   - Reading the code showed that `7z.so`, `Codecs/*` and `Formats/*` were loaded from the current directory, and that write errors to external compressors were ignored.
8. **Packaging.** The Dockerfile (§4.1, §5.7) and the readme.txt section. The images were also tested as an unprivileged user without a home directory.
9. **Commits and final run.** The work was split into 8 commits by area (§4.3), and the committed tree was verified end to end in one run of 42 minutes (§2.3, §7.1).

### 4.3 Commits

| Commit | Subject | Files | +/− |
|---|---|---|---|
| `5dfc449` | Build: compile arc, unarc and the SFX modules on 64-bit Linux with GCC 13/14; add Docker build | 14 | +169/−15 |
| `dad1474` | Haskell FFI: match the C types on LP64 | 10 | +135/−62 |
| `669d2f9` | Compression core: LP64 ports, undefined-behaviour fixes and decoder hardening | 31 | +457/−268 |
| `51ec89c` | GRZip: fix the 64-bit LZP heap overflow and harden the decoder | 7 | +205/−99 |
| `37fc8cb` | Unarc: harden archive parsing, prevent path traversal, replace gets() | 8 | +473/−97 |
| `b40c938` | 7z.so lookup, external compressors: stop loading code from CWD, fix error handling | 3 | +81/−24 |
| `0d3c3ef` | 4x4: fix silent data loss with dictionary-less methods; arc: stop hanging on short solid blocks | 2 | +35/−6 |
| `c3f60a2` | Docs: document the x86_64 Linux (Docker) build in readme.txt | 1 | +41 |

Only the complete series is build- and run-tested. `c7ce7a7` itself doesn't compile with current toolchains, so the intermediate commits aren't bisectable. Files that mixed several concerns went whole into a single commit. For example, the Threads.h include fix in Client7z.cpp is in `b40c938`, and the `CInt` fix for the thread-priority imports in ArcvProcessExtract.hs is in `0d3c3ef`. [change-inventory.md](change-inventory.md) lists every change in every file, and the commit it is in.

### 4.4 Changes by area

**Build (`5dfc449`)**
- `compile`:
  - links `C_LZ4.o` and `C_DisPack.o`;
  - links with `-z noexecstack`;
  - exits with GHC's status.
- All compile scripts get bash shebangs.
- `-fwrapv -fno-strict-aliasing` are added in `unix-common.mak`, and `-march=i486` is dropped.
- `Client7z.o` is built as gnu++98, because p7zip 9.04 has narrowing `HRESULT` case labels.
- `arc-mini.linux.sfx` now links the mini SFX object. Before, it was the full SFX.
- Compile fixes in Client7zUpdate.cpp, URL.cpp (curl ≥ 7.55 API) and C_CLS.cpp. The Threads.h include in Client7z.cpp is also a build fix, but it is in `b40c938`, which took the whole file.
- Dockerfile and .dockerignore.

**Haskell FFI (`dad1474`)**

This is based on an audit of all 266 live `foreign import`s ([ffi-audit.md](ffi-audit.md)). 50 were fixed, 47 of them in the Linux arc.
- C `int` ↔ `CInt` in 33 imports. `Int` wrappers keep the old names and types, so callers didn't change.
- Lua binding: `size_t` ↔ `CSize` in the reader, writer and allocator types and in 4 functions ([Lua.hs:197–204](../../HsLua/src/Scripting/Lua.hs#L197-L204)).
- `MemSize` is `size_t` in C. It now crosses the boundary through `toCMemSize`/`fromCMemSize` ([CompressionLib.hs:158–160](../../Compression/CompressionLib.hs#L158-L160)).
- File times are written and read as 32-bit values and clamped at 2038-01-19 ([FileInfo.hs:191–202](../../FileInfo.hs#L191-L202), [ArhiveDirectory.hs:174](../../ArhiveDirectory.hs#L174), [:262](../../ArhiveDirectory.hs#L262)).
- The TABI `Bool` is read and written as a `long`; `c_UpdateCRC` takes `CSize`; `pthread_self` is `ccall` and returns `CULong`.
- `findFiles` skips missing directories, so a missing `~/.FreeArc` no longer breaks config loading.

**Compression core (`669d2f9`)**
- **PPMd:** heap links become 32-bit offsets (`HREF`, [SubAlloc.hpp:19](../../Compression/PPMD/SubAlloc.hpp#L19)). That keeps `UNIT_SIZE` at 12, so models and streams match the 32-bit build. Static asserts check the struct sizes.
- **MM/TTA:** `long` becomes a 32-bit type throughout, and WAV header parsing is fixed on LP64. The decoders validate their input instead of calling `exit()`.
- **LZ4:** byte-order detection is fixed ([lz4.c:72–78](../../Compression/LZ4/lz4.c#L72-L78)).
- **Allocations:** `MidAlloc` and `BigAlloc` zero-fill memory like Windows' VirtualAlloc ([Common.h:642–648](../../Compression/Common.h#L642-L648)). The TTA bit writer relies on that.
- **`CHECK`:** it no longer puts a 256 KB buffer on the stack for every inlined use. With GCC 14 those buffers overflowed the 8 MB stack.
- **`MTCompressor`:** it no longer hangs when a codec fails.
- **Decoder hardening:** Tornado (including heap overflows found by fuzzing), REP, Delta, MM, TTA and the encryption parameters.
- **UB fixes:** LzmaEnc `posSlot`, `memcpy` with a NULL pointer, `time_based_random`, uninitialised Tornado fields, and size truncation in `Buffer::reserve`.

**GRZip (`51ec89c`)**
- The LZP hash table is now sized with `sizeof(uint8*)` ([LZP.c:45](../../Compression/GRZip/LZP.c#L45)). Before, it was a heap overflow on 64-bit.
- Bounded decoders for BWT, ST4, MTF/WFC arithmetic coding and LZP, with exact size checks.
- `AdaptiveBlockSize` is initialised.
- `:h` and `:l` are clamped to the values the decoder accepts.

**Unarc (`37fc8cb`)**
- Every structure read is bounds-checked, and control blocks are limited to 1 GiB.
- File names:
  - control characters become `_`;
  - `..`, absolute and drive components are dropped;
  - a final `unarc_is_safe_path` check runs before any file is written ([ArcStructure.h:453](../../Unarc/ArcStructure.h#L453), [ArcProcess.h:87](../../Unarc/ArcProcess.h#L87)).
- `gets()` is replaced by a bounded reader, and EOF at a prompt aborts ([CUI.h:44](../../Unarc/CUI.h#L44)).
- Encryption parameters are validated, and PBKDF2 is limited to 10 million iterations.
- A truncated solid block is now an error. Before, the remaining files were silently skipped.
- `unarc t` no longer touches same-named files in the current directory.
- The Windows-only code (FAR plugin, GUI, DLL) is hardened the same way.

**7z.so and external compressors (`b40c938`)**
- `7z.so` is loaded only from `~/.FreeArc`, `/usr/lib/FreeArc` or `/usr/local/lib/FreeArc` ([Client7z.cpp:192](../../Client7z.cpp#L192)), never from the current directory.
- External compressors:
  - write errors are now detected (the old check compared `x!=x`);
  - the pipe is drained after an error;
  - allocations and frees are paired.
- A Linux SFX started through `$PATH` finds itself through `/proc/self/exe`.
- `RunCommand` and power-off report failures.

**4x4 and the arc hang (`0d3c3ef`)**
- Without `:b` and over a method that has no dictionary (ppmd, delta, mm, tta), `4x4` used a block size of 0 and wrote empty streams. It now uses 7 MB blocks, as upstream's own `xppmd = 4x4:b7mb:ppmd` does ([C_4x4.cpp:20–25](../../Compression/4x4/C_4x4.cpp#L20-L25)). The format is unchanged.
- On a short solid block, `arc t`/`arc x` now report a data error instead of restarting forever ([ArcvProcessExtract.hs:64](../../ArcvProcessExtract.hs#L64)).

**Docs (`c3f60a2`)**

A new readme.txt section ([readme.txt:3](../../readme.txt#L3)) covers:
- the Docker build and the installed paths;
- compatibility with the 32-bit builds;
- the 7z.so lookup;
- the 2038 clamp.

### 4.5 Behaviour changes users can see

- **File times:** times after 2038-01-19 03:14:07 UTC are stored as that time, because the format has 32 bits.
- **Method strings:**
  - a non-zero `mm:r` is rejected (it never worked);
  - GRZip `:h` > 29 and `:l` > 32766 are clamped;
  - 4x4 without `:b` over a method with no dictionary uses 7 MB blocks.
- **7z.so** is loaded only from `~/.FreeArc`, `/usr/lib/FreeArc` or `/usr/local/lib/FreeArc`.
- **unarc:**
  - unsafe names are sanitised;
  - EOF at a prompt aborts;
  - truncated solid blocks are errors;
  - control blocks over 1 GiB and PBKDF2 counts over 10 million are refused;
  - GUI passwords are limited to 666 characters.
- **Unchanged upstream behaviour:** encrypted archives differ between runs (random salt), and archive bytes depend on the order in which directories are read.

## 5. Porting notes

These notes collect what the port ran into, for anyone who ports or maintains code of this kind. Most of them apply to any 32-bit code base that meets an LP64 platform and a current compiler.

### 5.1 The Haskell FFI on LP64

On x86_64 Linux, Haskell `Int`, C `long` and pointers are 8 bytes, while C `int` is 4. The FFI checks nothing. A `foreign import` whose types don't match the C prototype compiles and links, and fails only at run time.

1. **Import a C `int` as `CInt`, never as `Int`.**
   - A C function that returns `int` sets only the low 32 bits of `rax`, and an `Int` import reads all 64. In practice the upper half is zero. So −9 (`FREEARC_ERRCODE_NO_MORE_DATA_REQUIRED`, the normal "enough data" result) arrives as 4294967287, and every error check misses it.
   - Symptom: every `arc t` and `arc x` failed with "unknown (de)compression error 4294967287".
   - Fix: 33 imports now use `CInt`/`CUInt`. Wrappers keep the old Haskell names and `Int` types, so no caller had to change ([CompressionLib.hs](../../Compression/CompressionLib.hs#L214-L248)).
   - `int` arguments declared as `Int` happen to work, because the callee reads only the low half. They were changed too.
2. **A pointer to a size must point to the right size.**
   - `lua_Reader` returns the chunk length through a `size_t *`, but the binding declared `Ptr CInt`. The Haskell reader wrote 4 bytes into an uninitialised 8-byte variable in `luaZ_fill`, so the upper half of the length was stack garbage.
   - Symptom: Lua chunks failed to load, including the event dispatchers that FreeArc defines itself. Their load errors are ignored, so the failure showed up later, as "attempt to call a nil value".
   - Fix: the reader, writer and allocator types and four functions use `CSize` ([Lua.hs](../../HsLua/src/Scripting/Lua.hs#L197-L204)).
   - A `size_t` passed by value to a GHC "wrapper" callback declared with `CInt` is the latent form of the same bug.
3. **A `size_t` result must not be read as 32 bits.** `MemSize` is `size_t` in C, but the Haskell side read it as `CUInt`. 4 GiB then truncates to 0, which FreeArc takes to mean "unlimited". Values now cross the boundary through `toCMemSize`/`fromCMemSize`, which saturate instead of wrapping ([CompressionLib.hs](../../Compression/CompressionLib.hs#L158-L160)).
4. **Error codes hide in size results.** The `*Mem` functions return either a byte count or a negative error code, as an `int`. Read as a 64-bit `Int`, an error became a huge positive size, which was then used as a buffer length. Rule 1 fixes this.
5. **`long` in shared structures.** TABI's `bool_value` is a C `long`, but the Haskell side poked 4 bytes into it. The upper half kept whatever was there, so a Haskell `False` could read as true in C. It now goes through `CLong`.
6. **Calling conventions.** GHC rejects `stdcall` on x86_64. The one Unix import that used it, `pthread_self`, is now `ccall` and returns `CULong`.
7. **How to audit.**
   - List every `foreign import` and `foreign export`: 270 here, 266 of them live.
   - Find the C prototype of each, and note in which builds it is compiled (Unix, Windows, GUI, DLL, CELS).
   - Compare the types one by one.

   The tables in [ffi-audit.md](ffi-audit.md) are the result: 50 declarations were wrong.

### 5.2 On-disk fields keep their width

- **File times.**
  - `FileTime = CTime` is 8 bytes on LP64, and the archive directory was written through the generic `Storable` instance, so each time took 8 bytes. The format's field is 4 bytes, and unarc reads 4.
  - A 64-bit build reads its own archives back without complaint, so round-trip tests can't catch this. Only reading the archives with a 32-bit build or with unarc does.
  - Fix: times are written and read as 32-bit values and clamped at 2038-01-19 03:14:07 UTC ([FileInfo.hs](../../FileInfo.hs#L191-L202), [ArhiveDirectory.hs](../../ArhiveDirectory.hs#L174), [:262](../../ArhiveDirectory.hs#L262)).
- **The other directory fields** were checked and are fine. Sizes use a variable-length encoding, CRCs are `CUInt`, and no other `Int`, `CLong` or `CTime` value reaches the archive.
- **Codec state.** In the C++ codecs, structures whose size determines the model, such as PPMd's, must keep their 32-bit size. Otherwise the compressed stream changes (§5.3).

### 5.3 C and C++ on LP64

- **PPMd.**
  - The model's heap is divided into 12-byte units, and the structures in it hold pointers. With 8-byte pointers the structures no longer fit, and PPMd crashed.
  - Bigger units would change how many fit within the memory limit, and with that the model and the compressed stream.
  - Instead, links inside the heap are 32-bit offsets from the heap base (`HREF<T>`). So `UNIT_SIZE` stays 12, and the stream is identical to the 32-bit build's. Static asserts check the sizes ([SubAlloc.hpp](../../Compression/PPMD/SubAlloc.hpp#L11-L24)).
  - The cost is that the PPMd heap is limited to about 4 GiB.
- **`long`.** MM and TTA use `long` for 32-bit quantities, including in the WAV header structures that the detector parses. On LP64 a `long` is 8 bytes. They now use `sint32`/`uint32`.
- **`sizeof` of the wrong type.** GRZip's LZP hash table holds pointers but was sized with `sizeof(uint32)`, which is a heap overflow on 64-bit ([LZP.c](../../Compression/GRZip/LZP.c#L45-L49)). The memory estimate had the same mistake ([C_GRZip.cpp](../../Compression/GRZip/C_GRZip.cpp#L685)).
- **Sizes in `int`.** `Buffer::reserve` computed sizes in `int`, and unarc's `DecompressCallback` truncated sizes to `int`. Both now use `size_t`, and the compression callbacks reject negative sizes.
- **Signed `off_t`.** `FILESIZE` is the signed 64-bit `off_t`. So a constant such as `(FILESIZE)((size_t)-9)` is −9, not a large number, and a range check against it is always true. unarc's checks are written as `x>=0 && x<=LIMIT`. Errors go through `CHECK`, because the code is compiled with `-D_NO_EXCEPTIONS` and nothing would catch a C++ exception.

### 5.4 Bugs that 32-bit Linux builds have too

- **LZ4 byte order.**
  - lz4.c chose big-endian mode when `__BIG_ENDIAN` was defined. But glibc's `<endian.h>` defines `__BIG_ENDIAN` as a constant on every platform. So on x86 Linux, LZ4 wrote byte-swapped offsets, which is corrupt output.
  - The test now uses the build's `FREEARC_*_BYTE_ORDER` define or the compiler's `__BYTE_ORDER__` ([lz4.c](../../Compression/LZ4/lz4.c#L72-L78)).
- **Zero-filled memory.**
  - On Windows, `MidAlloc` and `BigAlloc` are `VirtualAlloc`, which returns zero-filled memory. On Linux they were `malloc`.
  - The TTA bit writer relies on zeroed buffers, so Linux builds could write nondeterministic output.
  - They now return zero-filled memory ([Common.h](../../Compression/Common.h#L642-L648)).
- **Stack use.**
  - The Unix `CHECK` macro declared a 256 KB message buffer at every use. With GCC 14 `-O2`, the copies inlined into one constructor of unarc added up to a stack frame of about 7.3 MB, against an 8 MB stack, and unarc crashed on every archive.
  - The buffer is now allocated only when a check fails ([Common.h](../../Compression/Common.h#L567)).

### 5.5 Undefined behaviour and current compilers

- **Compiler flags.** The codecs rely on signed overflow wrapping around (TTA filters, hash functions) and on type punning. Both are undefined behaviour, and current GCC optimises on them. Everything is compiled with `-fwrapv -fno-strict-aliasing` ([unix-common.mak](../../unix-common.mak#L4-L6)).
- **UBSan findings.** UBSan found more on fazip, and each case was fixed at the source:
  - LzmaEnc called `GetPosSlot2` where it isn't defined;
  - `memcpy` was called with a NULL pointer;
  - a loop bound in tabi.h was wrong.
- **Other UB fixes:** a `double`→`unsigned` overflow in `time_based_random`, and uninitialised fields in Tornado.
- **`gets()`** is gone from C++14. The replacement has to handle EOF. unarc's prompts now read with a bounded `fgets()` and treat EOF as "no" or "quit", instead of asking again forever ([CUI.h](../../Unarc/CUI.h#L44)).
- **Narrowing.** The p7zip 9.04 headers have narrowing conversions in `case` labels, which C++11 rejects. So `Client7z.o` is compiled as gnu++98.

### 5.6 GHC 6.10.4 on a current distribution

- **Old sonames.** The x86_64 binaries of GHC 6.10.4 (2009) need `libgmp.so.3` and `libncurses.so.5`.
  - patchelf rewrites the `NEEDED` entries of GHC's own executables to `libgmp.so.10` and `libncursesw.so.6`, which are ABI-compatible for what GHC uses.
  - Nothing outside GHC is changed; there are no compatibility symlinks in system directories ([Dockerfile](../../Dockerfile#L33-L55)).
- **PIE.**
  - GHC 6.10 generates non-PIC code, but current GCC links PIE executables by default.
  - GHC gets its own wrapper, `gcc -fno-PIE -no-pie`, through `-pgmc`, `-pgma` and `-pgml` in the `ghc` driver script ([Dockerfile](../../Dockerfile#L25-L31)). The system compiler stays as it is.
  - As a consequence, arc is linked non-PIE.
- **runhaskell.** `runhaskell Setup.hs` fails, because GHCi 6.10 opens `libdl.so`, which no longer exists now that libdl is part of glibc. HsLua's `Setup.hs` is compiled with `ghc --make` instead.
- **The i386 GHC for the reference.** patchelf corrupts the old i386 GHC binaries ("undefined symbol: , version GLIBC_2.0"). So the reference toolchain gives GHC a private `libgmp.so.3` symlink through `LD_LIBRARY_PATH`, and it uses Debian 12's `libncurses5` ([ref32.Dockerfile](harness/ref32.Dockerfile)).
- **Build scripts.**
  - `compile` ended with an `rm`, so its exit status was that of `rm`, and a failed GHC build looked successful. It now exits with GHC's status ([compile](../../compile#L21-L24)).
  - The link list lacked `C_LZ4.o` and `C_DisPack.o`.
- **Stack marking.** arc, unarc and the SFX modules are linked with `-z noexecstack`. The final run checks `GNU_STACK`.

### 5.7 Docker packaging

- Every download is pinned by sha256 (GHC and p7zip) and fetched over HTTPS with certificate checks.
- The build has three stages:
  - **toolchain:** also usable on its own, for development;
  - **build:** the build, plus a self-test (`arc a`, `arc t`, `unarc t`);
  - **runtime:** only the binaries, the SFX modules, the config files and the docs. The image is 144 MB on Debian and 135 MB on Ubuntu.
- `ARG BASE` selects the distribution. The runtime stage installs `libcurl4t64` or `libcurl4`, because the package was renamed in the 64-bit `time_t` transition of Debian 13 and Ubuntu 24.04.
- p7zip 9.04's `7z.so` is not built or shipped, because p7zip 9.04 is unmaintained and has known vulnerabilities. Only the parts that Client7z.cpp compiles in are used.

### 5.8 Testing

- **A 32-bit build of the original is the best oracle.**
  - Comparing bytes against it catches what round trips can't: format changes such as the file times, and changes in codec output.
  - Give every codec parameter explicitly, so that neither build picks a memory-dependent default.
- **Cross-read in all four directions:** 64←64, 32←64, 64←32 and 32←32. The 32←32 direction shows which failures belong to the original.
- **Perturb malloc.** `MALLOC_PERTURB_` exposed code that relied on zero-filled memory (TTA) or read uninitialised fields (GRZip's `AdaptiveBlockSize`). 15 of 256 perturbed round trips differed before the fixes, and none after.
- **Use sanitizers and fuzzing on the decoders:**
  - fazip under ASan + UBSan, with round trips, corrupted streams and perturbation;
  - unarc fuzzed with mutated and crafted archives under ASan.
- **Run as a user without a home directory** (uid 4242, `HOME=/nonexistent`), to catch assumptions about `~/.FreeArc`.
- **Test the committed tree, not the working tree.** The final run used a `git archive` export of the commit.
- **Check the test cases too.** `-mppmd:o16:m192` looks valid and isn't, and the original rejects it as well.

## 6. Upstream bugs fixed

These bugs are in the original 0.67; the port didn't introduce them.

| Bug | Effect | Evidence |
|---|---|---|
| 4x4 over a method without a dictionary | Silent data loss (empty streams), or a hang | The reference hangs on `-m4x4:ppmd` and writes 44 empty streams; the 4x4 suite passes 61/0 |
| Short or truncated solid block | `arc t`/`arc x` loop forever | 4x4 suite: now "Data error", exit code 2 |
| TTA decoder | The original can't decode some of its own TTA streams | The reference fails on its own `-mmm+tta` archive; the port reads it |
| LZ4 byte-order detection on Linux | glibc defines `__BIG_ENDIAN` as a constant, so x86 Linux took the big-endian path and wrote corrupt LZ4 data | Code analysis; with the fix, LZ4 output matches the reference byte for byte |
| `7z.so`, `Codecs/*` and `Formats/*` loaded from the current directory (CWE-427) | Running arc in a directory that contains a planted `7z.so` runs that code | The original prints `Can't load './7z.dll' (./7z.so: cannot open shared object file…)` on every command; smoke-all §9 |
| unarc: path traversal and unchecked header fields | Crafted archives write outside the target directory or crash unarc | Fuzzing (§7.2) |
| Tornado decoder | Heap overflows on crafted input | Found by fuzzing (seed 12) and fixed |
| GRZip decoder | Memory corruption on corrupt input | 5 crashes in the corruption test before the fix, 0 after |
| `mm` | `realloc` use-after-free; `:r` streams are undecodable or crash with SIGFPE | ASan; the reference gets SIGFPE |
| `MTCompressor` | Hangs when a codec fails | Reproduced with corrupt input |
| GRZip `AdaptiveBlockSize` uninitialised; `BigAlloc` not zero-filled on Linux | Nondeterministic output | Determinism and malloc-perturbation tests |
| `gets()` | Buffer overflow; not declared in C++14 | — |
| External compressors | Write errors ignored (`x!=x`); possible deadlock on a full pipe | — |
| `arc-mini.linux.sfx` | Linked the full SFX | — |
| fazip raw mode | Calls a NULL checksum function | — |
| LzmaEnc `posSlot`, the tabi.h loop bound, `memcpy` with a NULL pointer | Undefined behaviour or an unbounded loop | UBSan |
| GUI `PasswordDialogProc` | "jump to case label" compile error | MinGW check |

## 7. Verification details

### 7.1 Final run

The results are in §2.3. The whole run took 42 minutes.
- **Driver script:** [final-verify.sh](harness/final-verify.sh).
- **Logs:** [final-verify.out](logs/final-verify.out), the run's own output with a summary at the end, and one log per step in [logs/final](logs/final). [logs/README.md](logs/README.md) says which log shows what.
- The `--no-cache` build and the MinGW check ran separately, on the same export.

### 7.2 Security and robustness

- **unarc fuzzing under ASan** ([unarc-security.md](unarc-security.md)). Only the final run's log is included.

  | Seed | Size | Result |
  |---|---|---|
  | 10 | 3,280 cases, 7,448 runs | pass |
  | 12 | — | found a Tornado heap overflow, now fixed |
  | 13 | 7,482 runs | pass |
  | 14 (final tree) | 3,280 cases, 7,472 runs | pass |

- **fazip under ASan + UBSan:**
  - round trips: mm/tta/lzma/tor 110/0, grzip 231/0, others 209/0;
  - 480 corrupted streams with 0 hangs, 0 crashes and 0 ASan reports;
  - perturbation 256/0.
- **Before the fixes**, perturbation gave 241/15, and the corruption test crashed 5 times in GRZip.

### 7.3 Differences from the reference, explained

**Streams that differ (61):**
- **44:** the reference's empty 4x4 streams (4x4:ppmd, 4x4:t1:ppmd, 4x4:delta and 4x4:mm, × 11 files). This is the upstream data-loss bug.
- **7:** `grzip:h29`, which needs more address space than a 32-bit process has.
- **10:** deliberate clamps in the port: `grzip:h30` (7) and `grzip:l32767` (3).

**Different exit codes (33):**
- **22:** `tor:9` and `tor:10`, because the 32-bit reference can't allocate the memory.
- **11:** `mm:r1`. The port rejects it; the reference crashes with SIGFPE or writes undecodable streams.

The two memory-limited command lines (`-m5 -lc200 -ld200` and `-m9 -lc1000 -ld1000`) gave identical archives.

### 7.4 Windows-only code

The Windows-only code was compiled syntax-only with MinGW-w64 GCC 14 (i686), original vs port. The script ([mingw-check2.sh](harness/mingw-check2.sh)) uses the Windows build defines plus shims, so that every unit parses fully. The log is [mingw-check2.log](logs/final/mingw-check2.log).

Units checked:
- unarc.exe;
- the console and GUI SFX modules;
- the installer;
- the unarc DLL;
- the FAR plugin;
- Environment, Common, URL and Client7z.

Results:
- No unit has more errors in the port than in the original.
- The port fixes the original's "jump to case label" error in all 5 GUI units.
- These errors remain in both trees:
  - FAR plugin: `jumper` linkage;
  - URL.cpp: `min` is undeclared;
  - Client7z: the p7zip headers are missing.

## 8. Limitations and future work

- **Out of scope:**
  - a current GHC;
  - aarch64 and macOS;
  - the Gtk2Hs GUI;
  - the Windows build (only syntax-checked);
  - facompress.dll and CELS.
- **7-Zip format support:** p7zip's `7z.so` isn't built or shipped, so it needs a separately installed `7z.so`.
- **Decoders not audited for malicious input:** LZMA, PPMd, LZP, Dict, DisPack, LZ4 and CLS. MM and TTA were only partly hardened. Fuzzing covers them only indirectly.
- **Stricter decoder checks:** the new checks in Tornado, GRZip and 4x4 were validated only against 0.67's encoders. An archive from an encoder that behaves differently could be rejected.
- **Byte identity:**
  - archive bytes depend on the order in which directories are read;
  - under `-lc`/`-ld` memory limits, GRZip could pick different parameters than the 32-bit build, because the 64-bit hash-size estimate is twice as large. The two memory-limited cases that were tested were identical.
- **4x4:** blocks of 2 GB or more are refused.
- **Alignment:** misaligned accesses remain on the encoder side. They are harmless on x86 but matter on CPUs that require aligned access.
- **Performance:** the cost of `-fwrapv -fno-strict-aliasing` and of zero-filled allocations wasn't measured.
- **Linking:**
  - arc is linked non-PIE, because GHC 6.10.4 can't produce PIE;
  - the GHC binaries rely on patchelf soname remaps.
- **History:** the commits aren't bisectable.
- **Minor issues left as they are:**
  - the `localtime()` result isn't checked for NULL ([Environment.cpp:606](../../Environment.cpp#L606));
  - in the DLL, `CHECK` uses `longjmp` across threads;
  - overlong UTF-8 forms are accepted;
  - `LTC_FAST` makes alignment assumptions;
  - `_SC_AVPHYS_PAGES` and `RUSAGE_THREAD` are Linux-only;
  - Lua's `tmpnam` warning and other compiler warnings remain.

## 9. Where things are

| Path | Contents |
|---|---|
| [readme.txt](../../readme.txt#L3) | how to build and run (first section) |
| [Dockerfile](../../Dockerfile) | the build |
| [ffi-audit.md](ffi-audit.md) | every Haskell `foreign import`, with its C prototype, the builds it is compiled in, and a verdict |
| [unarc-security.md](unarc-security.md) | the unarc and decoder issues, their fixes, and the fuzzing |
| [change-inventory.md](change-inventory.md) | every change in every file, and the commit it is in |
| [harness/](harness/README.md) | the test scripts, and how they were run |
| [logs/](logs/README.md) | the logs of the final run and of the reference's matrix |

**A suggested review order:**
1. §1 and §2 for the outcome, and §5 for the reasoning behind the less obvious changes.
2. The commits in order (§4.3), with [change-inventory.md](change-inventory.md) next to the diff. The two largest are the compression core (`669d2f9`, 31 files) and unarc (`37fc8cb`, +473 lines).
3. For the FFI commit (`dad1474`), the verdict tables in [ffi-audit.md](ffi-audit.md).
4. For the unarc and decoder hardening, the issue list in [unarc-security.md](unarc-security.md).
5. To repeat the tests, [harness/README.md](harness/README.md).
