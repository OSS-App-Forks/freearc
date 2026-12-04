# FreeArc 0.67: Haskell <-> C FFI audit for x86_64 Linux (LP64)

Written during the port. The FFI changes are in commit `dad1474`; the two changed lines of ArcvProcessExtract.hs are in `0d3c3ef`, together with the 4x4 fix.
Paths are relative to the repository root, and line numbers refer to commit `c3f60a2`. Every C prototype in the tables was read from the cited file and line.

## 1. Summary

| | count |
|---|---|
| `foreign import`/`foreign export` declarations found in `*.hs`/`*.hsc`, including "wrapper", "dynamic" and `&sym` imports | 270 |
| commented out (`--` or inside `{- -}`) | 4 |
| live declarations audited | 266 |
| inside `#if 0` (dead code) | 8 |
| compiled in at least one configuration | 258 |
| compiled into the Linux console `arc` (scopes `all`, `all/non-CELS`, `Unix`) | 186 |
| compiled into the Windows console build (scopes `all`, `all/non-CELS`, `Win`) | 238 |
| **FIXED** | **50** (45 by changing the declaration, 5 through the HsLua type synonyms) |
| FIXED and compiled into the Linux `arc` | 47 (the other 3 are in the CELS-only `Compression/HsCELS.hs`) |
| OK | 208 |
| N/A (commented or `#if 0`) | 12 |
| NEEDS-C-CHANGE | 0 |
| UNSURE | 0 |

**Scopes:**
- `all`: no CPP guard, compiled on every platform.
- `all/non-CELS`: the `#else` branch of `#ifdef FREEARC_CELS` (the normal build).
- `Unix` / `Win`: guarded by FREEARC_WIN / FREEARC_UNIX.
- `GUI`, `GUI/Win`: GUI build only.
- `DLL`: FREEARC_DLL.
- `CELS`: CELS build only.
- `test`, `example`: the HsLua test program and the TABI example.
- `dead`: `#if 0`.
- `comment`: commented out.

**Files changed:** 11 files, +137/-64.

- [ArcvProcessExtract.hs](../../ArcvProcessExtract.hs) (+2/-2)
- [Arhive7zLib.hs](../../Arhive7zLib.hs) (+1/-1)
- [ArhiveDirectory.hs](../../ArhiveDirectory.hs) (+2/-2)
- [Compression.hs](../../Compression.hs) (+2/-2)
- [Compression/CompressionLib.hs](../../Compression/CompressionLib.hs) (+67/-36)
- [Compression/HsCELS.hs](../../Compression/HsCELS.hs) (+15/-5)
- [Compression/_TABI/TABI.hsc](../../Compression/_TABI/TABI.hsc) (+3/-2)
- [Errors.hs](../../Errors.hs) (+5/-1)
- [FileInfo.hs](../../FileInfo.hs) (+11/-0)
- [Files.hs](../../Files.hs) (+19/-6)
- [HsLua/src/Scripting/Lua.hs](../../HsLua/src/Scripting/Lua.hs) (+10/-7)

All of them are in `dad1474` except ArcvProcessExtract.hs (`0d3c3ef`). The audit changed only Haskell files. The `Files.hs` numbers also include build fixes made earlier in the port: the `System.Posix.Internals` import, the `dirExist` check in `findFiles`, and `ccall` for `pthread_self`.

**Build status at the time of the audit** (GHC 6.10.4 on Linux):
- With the FFI changes in place, all 30 modules compiled and `Tests/arc` linked.
- `-m0`..`-m5`, `-mx`, `-mlzma` and `-mtor` round-tripped (a/t/x, and the extracted files compared equal).
- The `4294967287` error and the Lua nil error were gone.
- `-mppmd` still segfaulted. That was the C++ PPMd memory layout, fixed later by the PPMd port (`669d2f9`, report §5.3).
- The file-time fix in FileInfo.hs and ArhiveDirectory.hs was compiled and tested afterwards (report §2.2 and §5.2). HsCELS.hs belongs to the CELS build only and is not compiled on Linux.

## 2. Root causes

### 2.1 C `int` results declared as Haskell `Int`: "unknown (de)compression error 4294967287"

Under the x86_64 SysV ABI a function returning `int` sets only `eax`. A Haskell import whose result type is `Int` reads all of `rax`, and in practice the upper half is zero, so -9 (FREEARC_ERRCODE_NO_MORE_DATA_REQUIRED) arrives as 0x00000000FFFFFFF7 = 4294967287.

That broke `arc t`: the checks at ArcvProcessExtract.hs:265 (`if res<0`) and ArcvProcessExtract.hs:274 (``result `notElem` [aFREEARC_OK, aFREEARC_ERRCODE_NO_MORE_DATA_REQUIRED]``) never saw the negative value.

Every import that declared a C `int` or `unsigned` as Haskell `Int` now uses CInt/CUInt: 33 imports, 30 of them in the Linux build (the other 3 are in the CELS-only HsCELS.hs).
- `int` results (26 imports): Compress/Decompress, CompressWithHeader/DecompressWithHeader, the four *Mem functions, the Set*/Limit* functions, CanonizeCompressionMethod, AddExternalCompressor, GetCompressionThreads, BeginCompressionThreadPriority, szCheckType and url_read.
- arguments only (7 imports): SetCompressionThreads, Set_debug_mode, EndCompressionThreadPriority, exit, the `int c` fill byte of memset, and the `uint` size of memxor (now CUInt).

`int` arguments declared as `Int` were benign in practice, because the callee reads only the low 32 bits, but they were changed to CInt too, with `fromIntegral` at the boundary. Wrappers keep the old public names and Int types, so no callers had to change.

### 2.2 Lua: "attempt to call a nil value"

The old synonym was `type LuaReader = Ptr () -> Ptr () -> Ptr CInt -> IO (Ptr CChar)`, but the C type is `const char * (*lua_Reader) (lua_State *L, void *ud, size_t *sz)` (HsLua/src/lua.h:58).

1. The string reader behind `loadstring` (HsLua/src/Scripting/Lua.hs:645, used at HsLua/src/Scripting/Lua.hs:663) does `F.poke ps (fromIntegral l)` (HsLua/src/Scripting/Lua.hs:658).
2. That is a 4-byte store into the uninitialised 8-byte `size_t size` local of `luaZ_fill` (HsLua/src/lzio.c:22-29).
3. So the upper half of the chunk length is stack garbage, and `lua_load` fails or parses junk.
4. Every Lua chunk goes through that reader, including the event dispatchers that FreeArc defines itself:
   - `luaInit` (Options.hs:594) calls `addLuaEvent` (Options.hs:610) for each event; it defines the global function `<event>` with `Lua.dostring`, i.e. `loadstring` (HsLua/src/Scripting/Lua.hs:1147).
   - User scripts `arc.*.lua` are loaded with `Lua.dofile` (Options.hs:601), i.e. `loadfile` -> `loadstring` (HsLua/src/Scripting/Lua.hs:642).
   - The load errors are ignored, so the globals stay nil. `luaRun` then calls `Lua.callproc l cmd params` (Options.hs:606), which raises "attempt to call a nil value", even with no user scripts at all.

After the fix the error is gone. Also changed:
- the LuaWriter and LuaAlloc synonyms
- `lua_tolstring` (`size_t*`) and `lua_objlen` (`size_t` result)
- `lua_pushlstring` and `lua_newuserdata` (`size_t` argument)

GHC generates "wrapper" stubs as C functions with typed parameters, so a CInt parameter where C passes a `size_t` by value only sees the low half. That makes LuaWriter and LuaAlloc latent bugs; the `size_t *` out-parameter was the real one.

### 2.3 Segfaults with `arc a -m2` and higher

These cannot be pinned on a single declaration. After the FFI fixes every tested method round-tripped except `-mppmd`, whose crash was in the C++ PPMd memory layout; the PPMd port fixed it (`669d2f9`, report §5.3).

Haskell-side defects, now fixed, that could have produced crashes or wild allocations before:
- The *Mem functions return byte counts or negative error codes as `int`. An error read as a huge positive size (e.g. `decompressed_size <- decompressMem ...` at ArhiveStructure.hs:402) is then used as a buffer length.
- `Get*Mem`/`GetDictionary`/`GetBlockSize` return `MemSize` = `size_t` (Compression/Common.h:109) but were read as CUInt. A value of 4 GiB truncates to 0, which is `aUNLIMITED_MEMORY` (Compression/CompressionLib.hs:385).
- TABI `Bool` was written as 4 bytes into a `long` (affects only the 7z/CELS/DLL paths; see section 4).

### 2.4 Archive format: file times (non-FFI)

On LP64 `FileTime = CTime` (FileInfo.hs:151) is 8 bytes. `archiveWriteDir` wrote the time list through the generic `instance Storable a => FastBufferData a` (ByteStream.hs:390), i.e. 8 bytes per file.

The format uses 4 bytes: 32-bit FreeArc, and unarc, which declares `ARRAY <XFILETIME> time` (Unarc/ArcStructure.h:497) and reads it with `buffer.read4 (total_files, &time)` (Unarc/ArcStructure.h:569), where XFILETIME is `time_t` (Unarc/ArcStructure.h:55).

A 64-bit build reads its own archives back fine, so the smoke tests could not catch this. But its archives were unreadable by 32-bit FreeArc and by unarc on any platform (unarc's `read4` always reads 4 bytes per time, Unarc/ArcStructure.h:173), and it would misparse the directory of any 32-bit archive.

**Fix:**
- `archiveWriteDir` writes `fileTimeToInt32 . fiTimeInternal` (ArhiveDirectory.hs:174) and `archiveReadDir` maps `int32ToFileTime` (ArhiveDirectory.hs:262).
- The helpers are in FileInfo.hs (FileInfo.hs:197, FileInfo.hs:201) and clamp to `[minBound::Int32, aMAXIMUM_POSSIBLE_FILETIME]`; the maximum is 2038-01-19 03:14:07 UTC (FileInfo.hs:153).
- `fiTimeCorrect` now also clamps times after 2038 (FileInfo.hs:192). With a 64-bit `time_t` they no longer wrap negative, which is what the old code relied on.

The other directory fields keep their width on every platform:
- `FileSize = Integer` (FileInfo.hs:149) uses the variable-length `FastBufferData Integer` instance (ByteStream.hs:420).
- `Bool` has its own instance (ByteStream.hs:467).
- `CRC = CUInt` (Compression.hs:257) is 4 bytes.

## 3. Declaration tables

Columns:
- **#**: row number in the declaration list.
- **line**: line of the `foreign` keyword in the Haskell file.
- **C prototype**: read from the cited file and line. System and Win32 functions show the documented prototype.
- **note**: FIXED rows start with the old declaration.

### Arc.hs

2 declarations: 2 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 1 | 264 | `export ccall haskell_FreeArcExecute :: TABI.C_FUNCTION` | `typedef TABI_RESULT_TYPE TABI_FUNCTION(TABI_ELEMENT*);` (Compression/_TABI/tabi.h:37) | DLL | OK | TABI export; `TABI.C_FUNCTION = Ptr ELEMENT -> IO CInt` (Compression/_TABI/TABI.hsc:130), `TABI_RESULT_TYPE` is `int` (Compression/_TABI/tabi.h:34) |
| 2 | 265 | `export ccall haskell_FreeArcOpenArchive :: TABI.C_FUNCTION` | `typedef TABI_RESULT_TYPE TABI_FUNCTION(TABI_ELEMENT*);` (Compression/_TABI/tabi.h:37) | DLL | OK | TABI export; `TABI.C_FUNCTION = Ptr ELEMENT -> IO CInt` (Compression/_TABI/TABI.hsc:130), `TABI_RESULT_TYPE` is `int` (Compression/_TABI/tabi.h:34) |

### ArcvProcessExtract.hs

2 declarations: 2 FIXED.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 3 | 357 | `import ccall unsafe "BeginCompressionThreadPriority" beginCompressionThreadPriority :: IO CInt` | `int BeginCompressionThreadPriority (void);` (Compression/Common.h:316) | all | **FIXED** | was: `beginCompressionThreadPriority :: IO Int`; C `int` result was read as a 64-bit Int (upper half of rax undefined) |
| 4 | 360 | `import ccall unsafe "EndCompressionThreadPriority" endCompressionThreadPriority :: CInt -> IO ()` | `void EndCompressionThreadPriority (int old_priority);` (Compression/Common.h:317) | all | **FIXED** | was: `endCompressionThreadPriority :: Int -> IO ()`; `int` argument |

### Arhive7zLib.hs

13 declarations: 1 FIXED, 12 OK. 7-Zip archive support through Client7z.cpp. All definitions in Client7z.cpp are `extern "C"`.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 5 | 545 | `import ccall safe "" c_szCheckType :: CWString -> IO CInt` | `extern "C" int c_szCheckType (wchar_t *arcType)` (Client7z.cpp:1568) | all | **FIXED** | was: `c_szCheckType :: CWString -> IO Int`; C `int` result was read as a 64-bit Int (upper half of rax undefined) |
| 6 | 546 | `import ccall safe "" c_szDefaultExtension :: CWString -> CWString -> Int32 -> SzErrMsg -> IO SzErrCode` | `extern "C" int c_szDefaultExtension (wchar_t *arcType, wchar_t *extension, UInt32 extensionSize, char *errmsg)` (Client7z.cpp:1576) | all | OK | Int32 for the `UInt32` buffer size (same width); the `int` result is read as SzErrCode = Int32 |
| 7 | 547 | `import ccall safe "" c_szFindFormatForArchiveName :: CWString -> CWString -> Int32 -> SzErrMsg -> IO SzErrCode` | `extern "C" int c_szFindFormatForArchiveName (wchar_t *arcname, wchar_t *arcType, UInt32 arcTypeSize, char *errmsg)` (Client7z.cpp:1606) | all | OK | Int32 for the `UInt32` buffer size (same width); the `int` result is read as SzErrCode = Int32 |
| 8 | 548 | `import ccall safe "" c_szOpenArchive :: TABI.C_FUNCTION` | `extern "C" int c_szOpenArchive (TABI_ELEMENT* params)` (Client7z.cpp:242) | all | OK | TABI function, see row 1 |
| 9 | 549 | `import ccall safe "" c_szArcClose :: SzArchive -> SzErrMsg -> IO SzErrCode` | `extern "C" UInt32 c_szArcClose (CArchiveLink &arc, char *errmsg)` (Client7z.cpp:276) | all | OK | SzArchive = Ptr () (`CArchiveLink&`); SzItem/SzProperty/SzErrCode = Int32 (Int32/PROPID/UInt32, 32-bit in p7zip); UInt32*/UInt64* outputs read as Ptr Int32/Ptr Int64 (same width) |
| 10 | 550 | `import ccall safe "" c_szArcItems :: SzArchive -> Ptr SzItem -> SzErrMsg -> IO SzErrCode` | `extern "C" UInt32 c_szArcItems (CArchiveLink &arc, UInt32 *value, char *errmsg)` (Client7z.cpp:292) | all | OK | SzArchive = Ptr () (`CArchiveLink&`); SzItem/SzProperty/SzErrCode = Int32 (Int32/PROPID/UInt32, 32-bit in p7zip); UInt32*/UInt64* outputs read as Ptr Int32/Ptr Int64 (same width) |
| 11 | 551 | `import ccall unsafe "" c_szArcGetInt64Property :: SzArchive -> SzItem -> SzProperty -> Ptr Int64 -> SzErrMsg -> IO SzErrCode` | `extern "C" UInt32 c_szArcGetInt64Property (CArchiveLink &arc, Int32 index, PROPID propID, UInt64 *value, char *errmsg)` (Client7z.cpp:309) | all | OK | SzArchive = Ptr () (`CArchiveLink&`); SzItem/SzProperty/SzErrCode = Int32 (Int32/PROPID/UInt32, 32-bit in p7zip); UInt32*/UInt64* outputs read as Ptr Int32/Ptr Int64 (same width) |
| 12 | 552 | `import ccall unsafe "" c_szArcGetTimeProperty :: SzArchive -> SzItem -> SzProperty -> Ptr Int32 -> SzErrMsg -> IO SzErrCode` | `extern "C" UInt32 c_szArcGetTimeProperty (CArchiveLink &arc, Int32 index, PROPID propID, UInt32 *value, char *errmsg)` (Client7z.cpp:395) | all | OK | SzArchive = Ptr () (`CArchiveLink&`); SzItem/SzProperty/SzErrCode = Int32 (Int32/PROPID/UInt32, 32-bit in p7zip); UInt32*/UInt64* outputs read as Ptr Int32/Ptr Int64 (same width) |
| 13 | 553 | `import ccall unsafe "" c_szArcGetBoolProperty :: SzArchive -> SzItem -> SzProperty -> Ptr Int32 -> SzErrMsg -> IO SzErrCode` | `extern "C" UInt32 c_szArcGetBoolProperty (CArchiveLink &arc, Int32 index, PROPID propID, UInt32 *value, char *errmsg)` (Client7z.cpp:331) | all | OK | SzArchive = Ptr () (`CArchiveLink&`); SzItem/SzProperty/SzErrCode = Int32 (Int32/PROPID/UInt32, 32-bit in p7zip); UInt32*/UInt64* outputs read as Ptr Int32/Ptr Int64 (same width) |
| 14 | 554 | `import ccall unsafe "" c_szArcGetStrProperty :: SzArchive -> SzItem -> SzProperty -> CWString -> Int32 -> SzErrMsg -> IO SzErrCode` | `extern "C" UInt32 c_szArcGetStrProperty (CArchiveLink &arc, Int32 index, PROPID propID, wchar_t *value, UInt32 valueSize, char *errmsg)` (Client7z.cpp:356) | all | OK | Int32 for the `UInt32` buffer size (same width); SzArchive = Ptr () (`CArchiveLink&`); SzItem/SzProperty/SzErrCode = Int32 (Int32/PROPID/UInt32, 32-bit in p7zip); UInt32*/UInt64* outputs read as Ptr Int32/Ptr Int64 (same width) |
| 15 | 555 | `import ccall safe "" c_szExtract :: TABI.C_FUNCTION` | `extern "C" int c_szExtract (TABI_ELEMENT* params)` (Client7z.cpp:1208) | all | OK | TABI function, see row 1 |
| 16 | 556 | `import ccall safe "" c_szCompress :: TABI.C_FUNCTION` | `extern "C" int c_szCompress (TABI_ELEMENT* params)` (Client7z.cpp:1470) | all | OK | TABI function, see row 1 |
| 17 | 557 | `import ccall unsafe "" c_szSetBreakFlag :: CInt -> IO ()` | `extern "C" void c_szSetBreakFlag (int flag)` (Client7z.cpp:99) | all | OK |  |

### ArhiveFileList.hs

4 declarations: 4 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 18 | 615 | `import ccall safe "Compression/MM/C_MM.h" detect_datatype :: Ptr CChar -> CInt -> Ptr CChar -> IO ()` | `void detect_datatype (BYTE *buf, int bufsize, char *type);` (Compression/MM/mmdet.h:14) | all | OK |  |
| 19 | 618 | `import ccall safe "Compression/MM/C_MM.h" detect_mm_bytes :: CInt -> CInt -> IO CInt` | `int detect_mm_bytes (int mode, int filesize);` (Compression/MM/mmdet.h:8) | all | OK |  |
| 20 | 621 | `import ccall safe "Compression/MM/C_MM.h" detect_mm :: CInt -> Ptr CChar -> CInt -> IO CInt` | `int detect_mm (int mode, void *buf, int bufsize);` (Compression/MM/mmdet.h:10) | all | OK |  |
| 21 | 624 | `import ccall safe "Compression/MM/C_MM.h" detect_mm_header :: CInt -> Ptr CChar -> CInt -> IO CInt` | `int detect_mm_header (int mode, void *buf, int bufsize);` (Compression/MM/mmdet.h:12) | all | OK |  |

### CUI.hs

5 declarations: 5 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 22 | 201 | `import ccall unsafe "conio.h getch" c_getch :: IO CInt` | `int getch(void);` (MSVCRT conio.h, old name of `_getch`) | Win | OK | Windows only |
| 23 | 265 | `import ccall safe "Environment.h EnvSetConsoleTitle" c_SetConsoleTitle :: TString -> IO ()` | `void EnvSetConsoleTitle (CFILENAME title);` (Compression/Common.h:808) | all | OK |  |
| 24 | 269 | `import ccall safe "Environment.h EnvResetConsoleTitle" resetConsoleTitle :: IO ()` | `void EnvResetConsoleTitle (void);` (Compression/Common.h:810) | all | OK |  |
| 25 | 277 | `import ccall safe "Compression/External/C_External.h SynchronizeConio_Enter" c_SynchronizeConio_Enter :: IO ()` | `void SynchronizeConio_Enter (void);` (Compression/External/C_External.h:8) | all | OK |  |
| 26 | 279 | `import ccall safe "Compression/External/C_External.h SynchronizeConio_Leave" c_SynchronizeConio_Leave :: IO ()` | `void SynchronizeConio_Leave (void);` (Compression/External/C_External.h:9) | all | OK |  |

### Charsets.hs

6 declarations: 6 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 27 | 85 | `import stdcall unsafe "windows.h GetCommandLineW" getCommandLineW :: LPTSTR` | `LPWSTR WINAPI GetCommandLineW(void);` (Win32 winbase.h) | Win | OK | `stdcall`, Windows only |
| 28 | 88 | `import stdcall unsafe "windows.h CommandLineToArgvW" commandLineToArgvW :: LPCWSTR -> Ptr CInt -> IO (Ptr LPWSTR)` | `LPWSTR* WINAPI CommandLineToArgvW(LPCWSTR lpCmdLine, int *pNumArgs);` (Win32 shellapi.h) | Win | OK | `stdcall`, Windows only |
| 29 | 292 | `import stdcall unsafe "winuser.h CharToOemBuffW" c_WideToOemBuff :: CWString -> CString -> DWORD -> IO Bool` | `BOOL WINAPI CharToOemBuffW(LPCWSTR lpszSrc, LPSTR lpszDst, DWORD cchDstLength);` (Win32 winuser.h) | Win | OK | `stdcall`, Windows only; `Bool` result is read as a machine word: fine on Win32 (BOOL = int = word); a 64-bit target would need CInt |
| 30 | 295 | `import stdcall unsafe "winuser.h OemToCharBuffW" c_OemToWideBuff :: CString -> CWString -> DWORD -> IO Bool` | `BOOL WINAPI OemToCharBuffW(LPCSTR lpszSrc, LPWSTR lpszDst, DWORD cchDstLength);` (Win32 winuser.h) | Win | OK | `stdcall`, Windows only; `Bool` result is read as a machine word: fine on Win32 (BOOL = int = word); a 64-bit target would need CInt |
| 31 | 298 | `import stdcall unsafe "winuser.h OemToCharBuffA" c_OemToAnsiBuff :: CString -> CString -> DWORD -> IO Bool` | `BOOL WINAPI OemToCharBuffA(LPCSTR lpszSrc, LPSTR lpszDst, DWORD cchDstLength);` (Win32 winuser.h) | Win | OK | `stdcall`, Windows only; `Bool` result is read as a machine word: fine on Win32 (BOOL = int = word); a 64-bit target would need CInt |
| 32 | 301 | `import stdcall unsafe "winuser.h CharToOemBuffA" c_AnsiToOemBuff :: CString -> CString -> DWORD -> IO Bool` | `BOOL WINAPI CharToOemBuffA(LPCSTR lpszSrc, LPSTR lpszDst, DWORD cchDstLength);` (Win32 winuser.h) | Win | OK | `stdcall`, Windows only; `Bool` result is read as a machine word: fine on Win32 (BOOL = int = word); a 64-bit target would need CInt |

### Compression.hs

1 declaration: 1 FIXED.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 33 | 269 | `import ccall safe "Environment.h UpdateCRC" c_UpdateCRC :: Ptr CChar -> CSize -> CRC -> IO CRC` | `uint32 UpdateCRC (const void *Addr, size_t Size, uint32 StartCRC);` (Compression/Compression.h:274) | all | **FIXED** | was: `c_UpdateCRC :: Ptr CChar -> CUInt -> CRC -> IO CRC`; `size_t Size` was passed as CUInt |

### Encryption.hs

1 declaration: 1 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 34 | 162 | `import ccall unsafe "Environment.h systemRandomData" systemRandomData :: Ptr CChar -> CInt -> IO CInt` | `int systemRandomData (void *buf, int len);` (Compression/Common.h:1153) | all | OK |  |

### Errors.hs

3 declarations: 1 FIXED, 1 OK, 1 N/A.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 35 | 70 | `--foreign import "&errCounter" :: Ptr Int` | — (no C symbol `errCounter` exists) | comment | N/A (commented) | commented out; there is no such C variable |
| 36 | 548 | `import ccall unsafe "stdlib.h exit" c_exit :: CInt -> IO ()` | `void exit(int status);` (stdlib.h) | all | **FIXED** | was: `exit :: Int -> IO ()`; `int` argument; `exit :: Int -> IO ()` wrapper keeps the old API |
| 37 | 555 | `import ccall unsafe "PowerOffComputer" powerOffComputer :: IO ()` | `int PowerOffComputer();` (Environment.h:16) | all | OK | C returns `int`, Haskell `IO ()`: the result is ignored, which is ABI-safe |

### FileManUtils.hs

1 declaration: 1 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 38 | 227 | `import ccall safe "Environment.h GuiGetFileType" c_GuiGetFileType :: CWString -> CWString -> IO ()` | `void GuiGetFileType (TCHAR *ext, TCHAR *buf);` (Environment.h:35) | GUI | OK | GUI build only; implemented only under FREEARC_WIN (GuiEnvironment.cpp:103), so a Linux GUI build would need a stub (TCHAR is `char` on Unix but Haskell passes CWString) |

### Files.hs

35 declarations: 4 FIXED, 31 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 39 | 189 | `import ccall unsafe "Environment.h GetExeName" c_GetExeName :: CWFilePath -> CInt -> IO CWFilePath` | `CFILENAME GetExeName (CFILENAME buf, int bufsize);` (Environment.h:11) | Win | OK |  |
| 40 | 201 | `import ccall unsafe "MyGetAppUserDataDirectory" c_MyGetAppUserDataDirectory :: CWString -> IO CInt` | `int MyGetAppUserDataDirectory (CFILENAME buf);` (Environment.h:12) | Win | OK |  |
| 41 | 205 | `import stdcall unsafe "SHGetFolderPathW" c_SHGetFolderPath :: Ptr () -> CInt -> Ptr () -> CInt -> CWString -> IO CInt` | `HRESULT WINAPI SHGetFolderPathW(HWND hwnd, int csidl, HANDLE hToken, DWORD dwFlags, LPWSTR pszPath);` (Win32 shlobj.h) | Win | OK | `stdcall`, Windows only |
| 42 | 229 | `import ccall unsafe "Environment.h GetExeName" c_GetExeName :: CFilePath -> CInt -> IO CFilePath` | `CFILENAME GetExeName (CFILENAME buf, int bufsize);` (Environment.h:11) | Unix | OK |  |
| 43 | 242 | `import ccall safe "Environment.h GetTempDir" c_GetTempDir :: IO CFilePath` | `CFILENAME GetTempDir (void);` (Compression/Common.h:319) | all | OK |  |
| 44 | 248 | `import ccall safe "Environment.h SetTempDir" c_SetTempDir :: CFilePath -> IO ()` | `void SetTempDir (CFILENAME dir);` (Compression/Common.h:318) | all | OK |  |
| 45 | 273 | `import ccall safe "Environment.h RunFile" c_RunFile :: CFilePath -> CFilePath -> CInt -> IO ()` | `void RunFile (CFILENAME filename, CFILENAME curdir, int wait_finish);` (Compression/Common.h:314) | all | OK |  |
| 46 | 276 | `import ccall safe "Environment.h RunCommand" c_RunCommand :: CFilePath -> CFilePath -> CInt -> Ptr () -> Ptr () -> IO ()` | `int RunCommand (CFILENAME command, CFILENAME curdir, int wait_finish, SIMPLE_CALLBACK *callback, void *auxdata);` (Compression/Common.h:313) | all | OK | C returns `int`, Haskell `IO ()`: the result is ignored, which is ABI-safe; callback and its parameter passed as `Ptr ()` |
| 47 | 314 | `import ccall unsafe "Environment.h RegistryDeleteTree" c_RegistryDeleteTree :: PKEY -> LPCTSTR -> IO ErrCode` | `DWORD RegistryDeleteTree(HKEY hStartKey, LPTSTR pKeyName);` (Environment.h:28) | Win | OK |  |
| 48 | 332 | `import ccall unsafe "putenv" c_putenv :: CString -> IO CInt` | `int putenv(char *string);` (POSIX stdlib.h) | Unix | OK |  |
| 49 | 339 | `import stdcall unsafe "windows.h GetCurrentThreadId" getOsThreadId :: IO DWORD` | `DWORD WINAPI GetCurrentThreadId(void);` (Win32 processthreadsapi.h) | Win | OK | `stdcall`, Windows only |
| 50 | 342 | `import ccall unsafe "pthread.h pthread_self" getOsThreadId :: IO CULong` | `pthread_t pthread_self(void);` (POSIX pthread.h; glibc: typedef unsigned long int pthread_t) | Unix | **FIXED** | was: `getOsThreadId :: IO Int` (stdcall); `stdcall` -> `ccall` (GHC x86_64 rejects stdcall) and `Int` -> `CULong` |
| 51 | 352 | `import ccall unsafe "Environment.h GetOSDisplayString" getOSDisplayString :: Ptr CChar -> IO ()` | `void GetOSDisplayString(char* buf);` (Environment.h:17) | Win | OK |  |
| 52 | 359 | `import ccall unsafe "Environment.h" myCreateMutex :: Ptr CChar -> IO HANDLE` | `HANDLE myCreateMutex (char* name);` (Environment.h:22) | Win | OK |  |
| 53 | 360 | `import ccall unsafe "Environment.h" myCloseMutex :: HANDLE -> IO ()` | `void myCloseMutex (HANDLE hMutex);` (Environment.h:23) | Win | OK |  |
| 54 | 361 | `import ccall safe "Environment.h" myWaitMutex :: HANDLE -> IO ()` | `void myWaitMutex (HANDLE hMutex);` (Environment.h:24) | Win | OK |  |
| 55 | 362 | `import ccall unsafe "Environment.h" myGrabMutex :: HANDLE -> IO ()` | `void myGrabMutex (HANDLE hMutex);` (Environment.h:25) | Win | OK |  |
| 56 | 363 | `import ccall unsafe "Environment.h" myReleaseMutex :: HANDLE -> IO ()` | `void myReleaseMutex (HANDLE hMutex);` (Environment.h:26) | Win | OK |  |
| 57 | 396 | `import stdcall unsafe "windows.h GetDriveTypeA" c_GetDriveType :: LPCSTR -> IO CInt` | `UINT WINAPI GetDriveTypeA(LPCSTR lpRootPathName);` (Win32 fileapi.h) | Win | OK | `stdcall`, Windows only |
| 58 | 466 | `import stdcall unsafe "GetFullPathNameW" c_myGetFullPathName :: CWString -> CInt -> CWString -> Ptr CWString -> IO CInt` | `DWORD WINAPI GetFullPathNameW(LPCWSTR lpFileName, DWORD nBufferLength, LPWSTR lpBuffer, LPWSTR *lpFilePart);` (Win32 fileapi.h) | Win | OK | `stdcall`, Windows only |
| 59 | 478 | `import ccall unsafe "realpath" c_realpath :: CString -> CString -> IO CString` | `char *realpath(const char *path, char *resolved_path);` (POSIX stdlib.h) | Unix | OK |  |
| 60 | 486 | `import ccall unsafe "Environment.h long_path_size" c_long_path_size :: CInt` | `int long_path_size (void);` (Environment.h:9) | all | OK | pure import of a function whose value is constant during the run |
| 61 | 508 | `import ccall unsafe "Environment.h SetFileDateTime" c_SetFileDateTime :: CFilePath -> CTime -> IO ()` | `void SetFileDateTime (CFILENAME Filename, time_t t);` (Compression/Common.h:311) | all | OK | CTime = time_t (64-bit on LP64, matching) |
| 62 | 527 | `import ccall unsafe "Environment.h FormatDateTime" c_FormatDateTime :: CString -> CInt -> CTime -> IO ()` | `void FormatDateTime (char *buf, int bufsize, time_t t);` (Environment.h:10) | all | OK | CTime = time_t (64-bit on LP64, matching) |
| 63 | 642 | `import ccall safe "URL.h" url_setup_proxy :: Ptr CChar -> IO ()` | `void url_setup_proxy (char *_proxy);` (URL.h:37) | all | OK |  |
| 64 | 643 | `import ccall safe "URL.h" url_setup_bypass_list :: Ptr CChar -> IO ()` | `void url_setup_bypass_list (char *_bypass_list);` (URL.h:38) | all | OK |  |
| 65 | 644 | `import ccall safe "URL.h" url_open :: Ptr CChar -> IO URL` | `URL* url_open (char *_url);` (URL.h:39) | all | OK |  |
| 66 | 645 | `import ccall safe "URL.h" url_exists :: Ptr CChar -> IO CInt` | `int url_exists(char *_url);` (URL.h:40) | all | OK |  |
| 67 | 646 | `import ccall safe "URL.h" url_pos :: URL -> IO Int64` | `int64 url_pos (URL *url);` (URL.h:42) | all | OK | Int64 = int64 |
| 68 | 647 | `import ccall safe "URL.h" url_size :: URL -> IO Int64` | `int64 url_size (URL *url);` (URL.h:41) | all | OK | Int64 = int64 |
| 69 | 648 | `import ccall safe "URL.h" url_seek :: URL -> Int64 -> IO ()` | `void url_seek (URL *url, int64 newpos);` (URL.h:43) | all | OK | Int64 = int64 |
| 70 | 649 | `import ccall safe "URL.h url_read" c_url_read :: URL -> Ptr a -> CInt -> IO CInt` | `int url_read (URL *url, char *buf, int size);` (URL.h:44) | all | **FIXED** | was: `url_read :: URL -> Ptr a -> Int -> IO Int`; renamed `c_url_read`; `url_read :: URL -> Ptr a -> Int -> IO Int` wrapper keeps the old API |
| 71 | 650 | `import ccall safe "URL.h" url_close :: URL -> IO ()` | `void url_close (URL *url);` (URL.h:46) | all | OK |  |
| 72 | 789 | `import ccall unsafe "string.h" memset :: Ptr a -> CInt -> CSize -> IO ()` | `void *memset(void *s, int c, size_t n);` (string.h) | all | **FIXED** | was: `memset :: Ptr a -> Int -> CSize -> IO ()`; the `int c` fill byte was declared as Int; the `void*` result is ignored, which is ABI-safe |
| 73 | 792 | `import ccall unsafe "Environment.h memxor" c_memxor :: Ptr a -> Ptr a -> CUInt -> IO ()` | `void memxor (char *dest, char *src, uint size);` (Environment.h:18) | all | **FIXED** | was: `memxor :: Ptr a -> Ptr a -> Int -> IO ()`; renamed `c_memxor`; `memxor :: Ptr a -> Ptr a -> Int -> IO ()` wrapper keeps the old API; `uint` = unsigned int |

### GUI.hs

3 declarations: 3 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 74 | 1127 | `import ccall safe "Environment.h BrowseForFolder" c_BrowseForFolder :: CFilePath -> CFilePath -> CFilePath -> IO CInt` | `int BrowseForFolder(TCHAR *prompt, TCHAR *in_filename, TCHAR *out_filename);` (Environment.h:32) | GUI/Win | OK |  |
| 75 | 1128 | `import ccall safe "Environment.h BrowseForFile" c_BrowseForFile :: CFilePath -> CFilePath -> CFilePath -> CFilePath -> IO CInt` | `int BrowseForFile(TCHAR *prompt, TCHAR *filters, TCHAR *in_filename, TCHAR *out_filename);` (Environment.h:33) | GUI/Win | OK |  |
| 76 | 1136 | `import ccall safe "Environment.h GuiFormatDateTime" c_GuiFormatDateTime :: CTime -> CString -> CInt -> CString -> CString -> IO ()` | `void GuiFormatDateTime (time_t t, char *buf, int bufsize, char *date_format, char *time_format);` (Environment.h:34) | GUI/Win | OK | CTime = time_t (64-bit on LP64, matching) |

### Options.hs

5 declarations: 5 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 77 | 995 | `import ccall unsafe "Environment.h GetProcessorsCount" getProcessorsCount :: CInt` | `int GetProcessorsCount (void);` (Compression/Common.h:310) | all | OK | pure import of a function whose value is constant during the run |
| 78 | 999 | `import ccall unsafe "Environment.h GetPhysicalMemory" getPhysicalMemory :: Word64` | `uint64 GetPhysicalMemory (void);` (Compression/Common.h:308) | all | OK | pure import of a function whose value is constant during the run |
| 79 | 1003 | `import ccall unsafe "Environment.h GetMaxBlockToAlloc" getMaxBlockToAlloc :: IO CUInt` | `unsigned GetMaxBlockToAlloc (void);` (Environment.h:13) | all | OK | `unsigned` = CUInt, already correct (the C side cannot report more than 4 GiB-1) |
| 80 | 1007 | `import ccall unsafe "Environment.h GetAvailablePhysicalMemory" getAvailablePhysicalMemory :: IO Word64` | `uint64 GetAvailablePhysicalMemory (void);` (Compression/Common.h:309) | all | OK |  |
| 81 | 1011 | `import ccall safe "Environment.h TestMalloc" testMalloc :: IO ()` | `void TestMalloc (void);` (Environment.h:15) | all | OK |  |

### UI.hs

1 declaration: 1 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 82 | 276 | `import ccall unsafe "Common.h GetCPUTime" myGetCPUTime :: IO Double` | `double GetCPUTime (void);` (Compression/Common.h:814) | all | OK | `Double` has the same representation as CDouble |

### UIBase.hs

8 declarations: 8 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 83 | 382 | `import ccall safe "Compression/Common.h Taskbar_SetWindowProgressValue" taskbar_SetWindowProgressValue :: Ptr () -> Word64 -> Word64 -> IO ()` | `void Taskbar_SetWindowProgressValue (HWND hwnd, uint64 ullCompleted, uint64 ullTotal);` (Compression/Common.h:1043) (Win); `void Taskbar_SetWindowProgressValue (void *hwnd, uint64 ullCompleted, uint64 ullTotal);` (Compression/Common.h:1045) (Unix stub) | all | OK | the Unix stub (added in `669d2f9`) is required because UIBase.hs imports this unconditionally |
| 84 | 385 | `import ccall safe "Compression/Common.h Taskbar_SetProgressValue" taskbar_SetProgressValue :: Word64 -> Word64 -> IO ()` | `void Taskbar_SetProgressValue (uint64 ullCompleted, uint64 ullTotal);` (Compression/Common.h:1047) | all | OK |  |
| 85 | 389 | `import ccall safe "Compression/Common.h Taskbar_Normal" taskbar_Normal :: IO ()` | `void Taskbar_Normal();` (Compression/Common.h:1048) | all | OK |  |
| 86 | 393 | `import ccall safe "Compression/Common.h Taskbar_Error" taskbar_Error :: IO ()` | `void Taskbar_Error ();` (Compression/Common.h:1049) | all | OK |  |
| 87 | 397 | `import ccall safe "Compression/Common.h Taskbar_Pause" taskbar_Pause :: IO ()` | `void Taskbar_Pause ();` (Compression/Common.h:1050) | all | OK |  |
| 88 | 401 | `import ccall safe "Compression/Common.h Taskbar_Resume" taskbar_Resume :: IO ()` | `void Taskbar_Resume();` (Compression/Common.h:1051) | all | OK |  |
| 89 | 405 | `import ccall safe "Compression/Common.h Taskbar_Done" taskbar_Done :: IO ()` | `void Taskbar_Done ();` (Compression/Common.h:1052) | all | OK |  |
| 90 | 410 | `import ccall safe "Compression/Common.h FindWindowHandleByTitle" findWindowHandleByTitle :: Ptr CChar -> IO (Ptr ())` | `HWND FindWindowHandleByTitle (char *title);` (Compression/Common.h:1042) | Win | OK |  |

### UTF8Z.hs

2 declarations: 2 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 91 | 85 | `import ccall unsafe strcmp :: ByteArray# -> ByteArray# -> IO CInt` | `int strcmp(const char *s1, const char *s2);` (string.h) | all | OK | `ByteArray#` arguments are fine in `unsafe` calls (the GC cannot move them during the call) |
| 92 | 88 | `import ccall unsafe strcasecmp :: ByteArray# -> ByteArray# -> IO CInt` | `int strcasecmp(const char *s1, const char *s2);` (strings.h) | all | OK | `ByteArray#` arguments are fine in `unsafe` calls (the GC cannot move them during the call) |

### Win32Files.hs

35 declarations: 35 OK. Compiled only on Windows (Files.hs imports it under FREEARC_WIN). Struct sizes/fields come from the C accessors in Environment.cpp, nothing is hard-coded.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 93 | 52 | `import ccall unsafe "Win32Files.h _waccess" c_waccess :: CWFilePath -> CMode -> IO Int` | `int _waccess(const wchar_t *path, int mode);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 94 | 60 | `import ccall unsafe "Win32Files.h _wchmod" c_wchmod :: CWFilePath -> CMode -> IO Int` | `int _wchmod(const wchar_t *filename, int pmode);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 95 | 68 | `import ccall unsafe "Win32Files.h _wunlink" c_wunlink :: CWFilePath -> IO Int` | `int _wunlink(const wchar_t *filename);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 96 | 77 | `import ccall unsafe "Win32Files.h _wrename" c_wrename :: CWFilePath -> CWFilePath -> IO Int` | `int _wrename(const wchar_t *oldname, const wchar_t *newname);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 97 | 85 | `import ccall unsafe "Win32Files.h _wcreat" c_wcreat :: CWFilePath -> Int -> IO FD` | `int _wcreat(const wchar_t *filename, int pmode);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 98 | 93 | `import ccall safe "Win32Files.h _wopen" c_wopen :: CWFilePath -> CInt -> CMode -> IO FD` | `int _wopen(const wchar_t *filename, int oflag, ... /* int pmode */);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 99 | 99 | `import ccall safe "Win32Files.h _close" c_close :: FD -> IO Int` | `int _close(int fd);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 100 | 105 | `import ccall safe "Win32Files.h _read" c_read :: FD -> Ptr a -> Int -> IO Int` | `int _read(int fd, void *buffer, unsigned int count);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 101 | 111 | `import ccall safe "Win32Files.h _write" c_write :: FD -> Ptr a -> Int -> IO Int` | `int _write(int fd, const void *buffer, unsigned int count);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 102 | 117 | `import ccall unsafe "Win32Files.h _telli64" c_telli64 :: FD -> IO CWFileOffset` | `__int64 _telli64(int fd);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit; CWFileOffset = Int64 = __int64 |
| 103 | 123 | `import ccall unsafe "Win32Files.h _lseeki64" c_lseeki64 :: FD -> CWFileOffset -> CInt -> IO CWFileOffset` | `__int64 _lseeki64(int fd, __int64 offset, int origin);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit; CWFileOffset = Int64 = __int64 |
| 104 | 129 | `import ccall safe "Win32Files.h _filelengthi64" c_filelengthi64 :: FD -> IO CWFileOffset` | `__int64 _filelengthi64(int fd);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit; CWFileOffset = Int64 = __int64 |
| 105 | 137 | `import ccall unsafe "Win32Files.h _wmkdir" c_wmkdir :: CWFilePath -> IO CInt` | `int _wmkdir(const wchar_t *dirname);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 106 | 145 | `import ccall unsafe "Win32Files.h _wrmdir" c_wrmdir :: CWFilePath -> IO CInt` | `int _wrmdir(const wchar_t *dirname);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 107 | 152 | `import ccall unsafe "Win32Files.h __w_find_sizeof" w_find_sizeof :: Int` | `extern "C" HsInt __w_find_sizeof ( void )` (Environment.cpp:270) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit; the C accessor returns HsInt |
| 108 | 153 | `import ccall unsafe "Win32Files.h __w_find_time_create" w_find_time_create :: Ptr CWFindData -> IO CTime` | `extern "C" time_t __w_find_time_create ( struct _wfinddatai64_t* st )` (Environment.cpp:272) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 109 | 154 | `import ccall unsafe "Win32Files.h __w_find_time_access" w_find_time_access :: Ptr CWFindData -> IO CTime` | `extern "C" time_t __w_find_time_access ( struct _wfinddatai64_t* st )` (Environment.cpp:273) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 110 | 155 | `import ccall unsafe "Win32Files.h __w_find_time_write" w_find_time_write :: Ptr CWFindData -> IO CTime` | `extern "C" time_t __w_find_time_write ( struct _wfinddatai64_t* st )` (Environment.cpp:274) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 111 | 156 | `import ccall unsafe "Win32Files.h __w_find_attrib" c_w_find_attrib :: Ptr CWFindData -> IO Word` | `extern "C" unsigned __w_find_attrib ( struct _wfinddatai64_t* st )` (Environment.cpp:271) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 112 | 157 | `import ccall unsafe "Win32Files.h __w_find_size" c_w_find_size :: Ptr CWFindData -> IO CWFileOffset` | `extern "C" __int64 __w_find_size ( struct _wfinddatai64_t* st )` (Environment.cpp:275) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit; CWFileOffset = Int64 = __int64 |
| 113 | 158 | `import ccall unsafe "Win32Files.h __w_find_name" c_w_find_name :: Ptr CWFindData -> IO CWFilePath` | `extern "C" wchar_t* __w_find_name ( struct _wfinddatai64_t* st )` (Environment.cpp:276) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 114 | 176 | `import ccall unsafe "Win32Files.h _wfindfirsti64" c_wfindfirsti64 :: CWFilePath -> Ptr CWFindData -> IO Int` | `intptr_t _wfindfirsti64(const wchar_t *filespec, struct _wfinddatai64_t *fileinfo);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit; the `intptr_t` find handle is held as Int (a Win64 build would need CIntPtr) |
| 115 | 188 | `import ccall unsafe "Win32Files.h _wfindnexti64" c_wfindnexti64 :: Int -> Ptr CWFindData -> IO Int` | `int _wfindnexti64(intptr_t handle, struct _wfinddatai64_t *fileinfo);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit; the `intptr_t` find handle is held as Int (a Win64 build would need CIntPtr) |
| 116 | 195 | `import ccall unsafe "Win32Files.h _findclose" c_findclose :: Int -> IO Int` | `int _findclose(intptr_t handle);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit; the `intptr_t` find handle is held as Int (a Win64 build would need CIntPtr) |
| 117 | 213 | `import ccall unsafe "Win32Files.h __w_stat_sizeof" wst_sizeof :: Int` | `extern "C" HsInt __w_stat_sizeof ( void )` (Environment.cpp:278) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit; the C accessor returns HsInt |
| 118 | 214 | `import ccall unsafe "Win32Files.h __w_stat_mode" wst_mode :: Ptr CWStat -> IO CMode` | `extern "C" unsigned short __w_stat_mode ( struct _stati64* st )` (Environment.cpp:279) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 119 | 215 | `import ccall unsafe "Win32Files.h __w_stat_ctime" wst_ctime :: Ptr CWStat -> IO CTime` | `extern "C" time_t __w_stat_ctime ( struct _stati64* st )` (Environment.cpp:280) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 120 | 216 | `import ccall unsafe "Win32Files.h __w_stat_atime" wst_atime :: Ptr CWStat -> IO CTime` | `extern "C" time_t __w_stat_atime ( struct _stati64* st )` (Environment.cpp:281) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 121 | 217 | `import ccall unsafe "Win32Files.h __w_stat_mtime" wst_mtime :: Ptr CWStat -> IO CTime` | `extern "C" time_t __w_stat_mtime ( struct _stati64* st )` (Environment.cpp:282) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 122 | 218 | `import ccall unsafe "Win32Files.h __w_stat_size" c_wst_size :: Ptr CWStat -> IO CWFileOffset` | `extern "C" __int64 __w_stat_size ( struct _stati64* st )` (Environment.cpp:283) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit; CWFileOffset = Int64 = __int64 |
| 123 | 225 | `import ccall unsafe "Win32Files.h _fstati64" c_fstati64 :: FD -> Ptr CWStat -> IO Int` | `int _fstati64(int fd, struct _stati64 *buffer);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 124 | 233 | `import ccall unsafe "Win32Files.h _wstati64" c_wstati64 :: CWFilePath -> Ptr CWStat -> IO Int` | `int _wstati64(const wchar_t *path, struct _stati64 *buffer);` (MSVCRT) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 125 | 273 | `import ccall unsafe "HsBase.h __hscore_seek_cur" sEEK_CUR :: CInt` | `int __hscore_seek_cur(void);` (GHC base include/HsBase.h (inline wrapper for SEEK_*)) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 126 | 274 | `import ccall unsafe "HsBase.h __hscore_seek_set" sEEK_SET :: CInt` | `int __hscore_seek_set(void);` (GHC base include/HsBase.h (inline wrapper for SEEK_*)) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |
| 127 | 275 | `import ccall unsafe "HsBase.h __hscore_seek_end" sEEK_END :: CInt` | `int __hscore_seek_end(void);` (GHC base include/HsBase.h (inline wrapper for SEEK_*)) | Win | OK | Windows only (Win32Files.hs); OK on 32-bit Windows, where Int, int and intptr_t are all 32-bit |

### HsLua/tests/HsLuaMain.hs

2 declarations: 2 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 128 | 16 | `export ccall hs_lua_c_func :: Lua.LuaState -> IO CInt` | `typedef int (*lua_CFunction) (lua_State *L);` (HsLua/src/lua.h:52) | test | OK | test program only |
| 129 | 17 | `import ccall "&hs_lua_c_func" hs_lua_c_func_addr :: F.FunPtr Lua.LuaCFunction` | `typedef int (*lua_CFunction) (lua_State *L);` (HsLua/src/lua.h:52) | test | OK | address of the Haskell export (`&` import), used as a lua_CFunction |

### HsLua/src/Scripting/Lua.hs

82 declarations: 9 FIXED, 71 OK, 2 N/A. Bundled HsLua 0.3. lua_State* = `newtype LuaState (Ptr ())`; LuaNumber = CDouble; LuaInteger = CPtrdiff; size_t = CSize after the fix.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 130 | 275 | `import ccall "lua.h lua_close" c_lua_close :: LuaState -> IO ()` | `LUA_API void (lua_close) (lua_State *L);` (HsLua/src/lua.h:111) | all | OK |  |
| 131 | 276 | `import ccall "lua.h lua_newstate" c_lua_newstate :: FunPtr LuaAlloc -> Ptr () -> IO LuaState` | `LUA_API lua_State *(lua_newstate) (lua_Alloc f, void *ud);` (HsLua/src/lua.h:110) | all | **FIXED** | fixed through `type LuaAlloc`: was `Ptr () -> Ptr () -> CInt -> CInt -> IO (Ptr ())`, now `Ptr () -> Ptr () -> CSize -> CSize -> IO (Ptr ())`; latent (not used by FreeArc) |
| 132 | 277 | `import ccall "lua.h lua_newthread" c_lua_newthread :: LuaState -> IO LuaState` | `LUA_API lua_State *(lua_newthread) (lua_State *L);` (HsLua/src/lua.h:112) | all | OK |  |
| 133 | 278 | `import ccall "lua.h lua_atpanic" c_lua_atpanic :: LuaState -> FunPtr LuaCFunction -> IO (FunPtr LuaCFunction)` | `LUA_API lua_CFunction (lua_atpanic) (lua_State *L, lua_CFunction panicf);` (HsLua/src/lua.h:114) | all | OK |  |
| 134 | 281 | `import ccall "lua.h lua_gettop" c_lua_gettop :: LuaState -> IO CInt` | `LUA_API int (lua_gettop) (lua_State *L);` (HsLua/src/lua.h:120) | all | OK |  |
| 135 | 282 | `import ccall "lua.h lua_settop" c_lua_settop :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_settop) (lua_State *L, int idx);` (HsLua/src/lua.h:121) | all | OK |  |
| 136 | 283 | `import ccall "lua.h lua_pushvalue" c_lua_pushvalue :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_pushvalue) (lua_State *L, int idx);` (HsLua/src/lua.h:122) | all | OK |  |
| 137 | 284 | `import ccall "lua.h lua_remove" c_lua_remove :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_remove) (lua_State *L, int idx);` (HsLua/src/lua.h:123) | all | OK |  |
| 138 | 285 | `import ccall "lua.h lua_insert" c_lua_insert :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_insert) (lua_State *L, int idx);` (HsLua/src/lua.h:124) | all | OK |  |
| 139 | 286 | `import ccall "lua.h lua_replace" c_lua_replace :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_replace) (lua_State *L, int idx);` (HsLua/src/lua.h:125) | all | OK |  |
| 140 | 287 | `import ccall "lua.h lua_checkstack" c_lua_checkstack :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_checkstack) (lua_State *L, int sz);` (HsLua/src/lua.h:126) | all | OK |  |
| 141 | 288 | `import ccall "lua.h lua_xmove" c_lua_xmove :: LuaState -> LuaState -> CInt -> IO ()` | `LUA_API void (lua_xmove) (lua_State *from, lua_State *to, int n);` (HsLua/src/lua.h:128) | all | OK |  |
| 142 | 291 | `import ccall "lua.h lua_isnumber" c_lua_isnumber :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_isnumber) (lua_State *L, int idx);` (HsLua/src/lua.h:135) | all | OK |  |
| 143 | 292 | `import ccall "lua.h lua_isstring" c_lua_isstring :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_isstring) (lua_State *L, int idx);` (HsLua/src/lua.h:136) | all | OK |  |
| 144 | 293 | `import ccall "lua.h lua_iscfunction" c_lua_iscfunction :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_iscfunction) (lua_State *L, int idx);` (HsLua/src/lua.h:137) | all | OK |  |
| 145 | 294 | `import ccall "lua.h lua_isuserdata" c_lua_isuserdata :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_isuserdata) (lua_State *L, int idx);` (HsLua/src/lua.h:138) | all | OK |  |
| 146 | 295 | `import ccall "lua.h lua_type" c_lua_type :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_type) (lua_State *L, int idx);` (HsLua/src/lua.h:139) | all | OK |  |
| 147 | 296 | `import ccall "lua.h lua_typename" c_lua_typename :: LuaState -> CInt -> IO (Ptr CChar)` | `LUA_API const char *(lua_typename) (lua_State *L, int tp);` (HsLua/src/lua.h:140) | all | OK |  |
| 148 | 298 | `import ccall "lua.h lua_equal" c_lua_equal :: LuaState -> CInt -> CInt -> IO CInt` | `LUA_API int (lua_equal) (lua_State *L, int idx1, int idx2);` (HsLua/src/lua.h:142) | all | OK |  |
| 149 | 299 | `import ccall "lua.h lua_rawequal" c_lua_rawequal :: LuaState -> CInt -> CInt -> IO CInt` | `LUA_API int (lua_rawequal) (lua_State *L, int idx1, int idx2);` (HsLua/src/lua.h:143) | all | OK |  |
| 150 | 300 | `import ccall "lua.h lua_lessthan" c_lua_lessthan :: LuaState -> CInt -> CInt -> IO CInt` | `LUA_API int (lua_lessthan) (lua_State *L, int idx1, int idx2);` (HsLua/src/lua.h:144) | all | OK |  |
| 151 | 302 | `import ccall "lua.h lua_tonumber" c_lua_tonumber :: LuaState -> CInt -> IO LuaNumber` | `LUA_API lua_Number (lua_tonumber) (lua_State *L, int idx);` (HsLua/src/lua.h:146) | all | OK | LuaNumber = CDouble (HsLua/src/Scripting/Lua.hs:212; HsLua/src/luaconf.h:504) |
| 152 | 303 | `import ccall "lua.h lua_tointeger" c_lua_tointeger :: LuaState -> CInt -> IO LuaInteger` | `LUA_API lua_Integer (lua_tointeger) (lua_State *L, int idx);` (HsLua/src/lua.h:147) | all | OK | LuaInteger = CPtrdiff (HsLua/src/Scripting/Lua.hs:209; HsLua/src/luaconf.h:143) |
| 153 | 304 | `import ccall "lua.h lua_toboolean" c_lua_toboolean :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_toboolean) (lua_State *L, int idx);` (HsLua/src/lua.h:148) | all | OK |  |
| 154 | 305 | `import ccall "lua.h lua_tolstring" c_lua_tolstring :: LuaState -> CInt -> Ptr CSize -> IO (Ptr CChar)` | `LUA_API const char *(lua_tolstring) (lua_State *L, int idx, size_t *len);` (HsLua/src/lua.h:149) | all | **FIXED** | was: `c_lua_tolstring :: LuaState -> CInt -> Ptr CInt -> IO (Ptr CChar)`; `size_t *len`; latent, because the only caller `tostring` (HsLua/src/Scripting/Lua.hs:494) passes nullPtr |
| 155 | 306 | `import ccall "lua.h lua_objlen" c_lua_objlen :: LuaState -> CInt -> IO CSize` | `LUA_API size_t (lua_objlen) (lua_State *L, int idx);` (HsLua/src/lua.h:150) | all | **FIXED** | was: `c_lua_objlen :: LuaState -> CInt -> IO CInt`; `size_t` result; was latent for lengths < 2 GiB, since GHC narrows a CInt result to the low 32 bits |
| 156 | 307 | `import ccall "lua.h lua_tocfunction" c_lua_tocfunction :: LuaState -> CInt -> IO (FunPtr LuaCFunction)` | `LUA_API lua_CFunction (lua_tocfunction) (lua_State *L, int idx);` (HsLua/src/lua.h:151) | all | OK |  |
| 157 | 308 | `import ccall "lua.h lua_touserdata" c_lua_touserdata :: LuaState -> CInt -> IO (Ptr a)` | `LUA_API void *(lua_touserdata) (lua_State *L, int idx);` (HsLua/src/lua.h:152) | all | OK |  |
| 158 | 309 | `import ccall "lua.h lua_tothread" c_lua_tothread :: LuaState -> CInt -> IO LuaState` | `LUA_API lua_State *(lua_tothread) (lua_State *L, int idx);` (HsLua/src/lua.h:153) | all | OK |  |
| 159 | 310 | `import ccall "lua.h lua_topointer" c_lua_topointer :: LuaState -> CInt -> IO (Ptr ())` | `LUA_API const void *(lua_topointer) (lua_State *L, int idx);` (HsLua/src/lua.h:154) | all | OK |  |
| 160 | 313 | `import ccall "lua.h lua_pushnil" c_lua_pushnil :: LuaState -> IO ()` | `LUA_API void (lua_pushnil) (lua_State *L);` (HsLua/src/lua.h:160) | all | OK |  |
| 161 | 314 | `import ccall "lua.h lua_pushnumber" c_lua_pushnumber :: LuaState -> LuaNumber -> IO ()` | `LUA_API void (lua_pushnumber) (lua_State *L, lua_Number n);` (HsLua/src/lua.h:161) | all | OK | LuaNumber = CDouble (HsLua/src/Scripting/Lua.hs:212; HsLua/src/luaconf.h:504) |
| 162 | 315 | `import ccall "lua.h lua_pushinteger" c_lua_pushinteger :: LuaState -> LuaInteger -> IO ()` | `LUA_API void (lua_pushinteger) (lua_State *L, lua_Integer n);` (HsLua/src/lua.h:162) | all | OK | LuaInteger = CPtrdiff (HsLua/src/Scripting/Lua.hs:209; HsLua/src/luaconf.h:143) |
| 163 | 316 | `import ccall "lua.h lua_pushlstring" c_lua_pushlstring :: LuaState -> Ptr CChar -> CSize -> IO ()` | `LUA_API void (lua_pushlstring) (lua_State *L, const char *s, size_t l);` (HsLua/src/lua.h:163) | all | **FIXED** | was: `c_lua_pushlstring :: LuaState -> Ptr CChar -> CInt -> IO ()`; `size_t` argument; a CInt argument leaves the upper half of the 64-bit register unspecified by the ABI |
| 164 | 317 | `import ccall "lua.h lua_pushstring" c_lua_pushstring :: LuaState -> Ptr CChar -> IO ()` | `LUA_API void (lua_pushstring) (lua_State *L, const char *s);` (HsLua/src/lua.h:164) | all | OK |  |
| 165 | 323 | `import ccall "lua.h lua_pushcclosure" c_lua_pushcclosure :: LuaState -> FunPtr LuaCFunction -> CInt -> IO ()` | `LUA_API void (lua_pushcclosure) (lua_State *L, lua_CFunction fn, int n);` (HsLua/src/lua.h:168) | all | OK |  |
| 166 | 324 | `import ccall "lua.h lua_pushboolean" c_lua_pushboolean :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_pushboolean) (lua_State *L, int b);` (HsLua/src/lua.h:169) | all | OK |  |
| 167 | 325 | `import ccall "lua.h lua_pushlightuserdata" c_lua_pushlightuserdata :: LuaState -> Ptr a -> IO ()` | `LUA_API void (lua_pushlightuserdata) (lua_State *L, void *p);` (HsLua/src/lua.h:170) | all | OK |  |
| 168 | 326 | `import ccall "lua.h lua_pushthread" c_lua_pushthread :: LuaState -> IO CInt` | `LUA_API int (lua_pushthread) (lua_State *L);` (HsLua/src/lua.h:171) | all | OK |  |
| 169 | 329 | `import ccall "lua.h lua_gettable" c_lua_gettable :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_gettable) (lua_State *L, int idx);` (HsLua/src/lua.h:177) | all | OK |  |
| 170 | 330 | `import ccall "lua.h lua_getfield" c_lua_getfield :: LuaState -> CInt -> Ptr CChar -> IO ()` | `LUA_API void (lua_getfield) (lua_State *L, int idx, const char *k);` (HsLua/src/lua.h:178) | all | OK |  |
| 171 | 331 | `import ccall "lua.h lua_rawget" c_lua_rawget :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_rawget) (lua_State *L, int idx);` (HsLua/src/lua.h:179) | all | OK |  |
| 172 | 332 | `import ccall "lua.h lua_rawgeti" c_lua_rawgeti :: LuaState -> CInt -> CInt -> IO ()` | `LUA_API void (lua_rawgeti) (lua_State *L, int idx, int n);` (HsLua/src/lua.h:180) | all | OK |  |
| 173 | 333 | `import ccall "lua.h lua_createtable" c_lua_createtable :: LuaState -> CInt -> CInt -> IO ()` | `LUA_API void (lua_createtable) (lua_State *L, int narr, int nrec);` (HsLua/src/lua.h:181) | all | OK |  |
| 174 | 334 | `import ccall "lua.h lua_newuserdata" c_lua_newuserdata :: LuaState -> CSize -> IO (Ptr ())` | `LUA_API void *(lua_newuserdata) (lua_State *L, size_t sz);` (HsLua/src/lua.h:182) | all | **FIXED** | was: `c_lua_newuserdata :: LuaState -> CInt -> IO (Ptr ())`; `size_t` argument; a CInt argument leaves the upper half of the 64-bit register unspecified by the ABI |
| 175 | 335 | `import ccall "lua.h lua_getmetatable" c_lua_getmetatable :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_getmetatable) (lua_State *L, int objindex);` (HsLua/src/lua.h:183) | all | OK |  |
| 176 | 336 | `import ccall "lua.h lua_getfenv" c_lua_getfenv :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_getfenv) (lua_State *L, int idx);` (HsLua/src/lua.h:184) | all | OK |  |
| 177 | 337 | `import ccall "lua.h lua_getupvalue" c_lua_getupvalue :: LuaState -> CInt -> CInt -> IO (Ptr CChar)` | `LUA_API const char *lua_getupvalue (lua_State *L, int funcindex, int n);` (HsLua/src/lua.h:334) | all | OK |  |
| 178 | 338 | `import ccall "lua.h lua_setupvalue" c_lua_setupvalue :: LuaState -> CInt -> CInt -> IO (Ptr CChar)` | `LUA_API const char *lua_setupvalue (lua_State *L, int funcindex, int n);` (HsLua/src/lua.h:335) | all | OK |  |
| 179 | 341 | `import ccall "lua.h lua_settable" c_lua_settable :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_settable) (lua_State *L, int idx);` (HsLua/src/lua.h:190) | all | OK |  |
| 180 | 342 | `import ccall "lua.h lua_setfield" c_lua_setfield :: LuaState -> CInt -> Ptr CChar -> IO ()` | `LUA_API void (lua_setfield) (lua_State *L, int idx, const char *k);` (HsLua/src/lua.h:191) | all | OK |  |
| 181 | 343 | `import ccall "lua.h lua_rawset" c_lua_rawset :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_rawset) (lua_State *L, int idx);` (HsLua/src/lua.h:192) | all | OK |  |
| 182 | 344 | `import ccall "lua.h lua_rawseti" c_lua_rawseti :: LuaState -> CInt -> CInt -> IO ()` | `LUA_API void (lua_rawseti) (lua_State *L, int idx, int n);` (HsLua/src/lua.h:193) | all | OK |  |
| 183 | 345 | `import ccall "lua.h lua_setmetatable" c_lua_setmetatable :: LuaState -> CInt -> IO ()` | `LUA_API int (lua_setmetatable) (lua_State *L, int objindex);` (HsLua/src/lua.h:194) | all | OK | C returns `int`, Haskell `IO ()`: the result is ignored, which is ABI-safe |
| 184 | 346 | `import ccall "lua.h lua_setfenv" c_lua_setfenv :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_setfenv) (lua_State *L, int idx);` (HsLua/src/lua.h:195) | all | OK |  |
| 185 | 349 | `import ccall "lua.h lua_call" c_lua_call :: LuaState -> CInt -> CInt -> IO ()` | `LUA_API void (lua_call) (lua_State *L, int nargs, int nresults);` (HsLua/src/lua.h:201) | all | OK |  |
| 186 | 350 | `import ccall "lua.h lua_pcall" c_lua_pcall :: LuaState -> CInt -> CInt -> CInt -> IO CInt` | `LUA_API int (lua_pcall) (lua_State *L, int nargs, int nresults, int errfunc);` (HsLua/src/lua.h:202) | all | OK |  |
| 187 | 351 | `import ccall "lua.h lua_cpcall" c_lua_cpcall :: LuaState -> FunPtr LuaCFunction -> Ptr a -> IO CInt` | `LUA_API int (lua_cpcall) (lua_State *L, lua_CFunction func, void *ud);` (HsLua/src/lua.h:203) | all | OK |  |
| 188 | 353 | `import ccall "lua.h lua_load" c_lua_load :: LuaState -> FunPtr LuaReader -> Ptr () -> Ptr CChar -> IO CInt` | `LUA_API int (lua_load) (lua_State *L, lua_Reader reader, void *dt, const char *chunkname);` (HsLua/src/lua.h:204-205) | all | **FIXED** | fixed through `type LuaReader`: was `Ptr () -> Ptr () -> Ptr CInt -> IO (Ptr CChar)`, now `Ptr () -> Ptr () -> Ptr CSize -> IO (Ptr CChar)`; the `size_t *size` out-parameter is the root cause of the Lua "attempt to call a nil value" error (section 2.2) |
| 189 | 355 | `import ccall "lua.h lua_dump" c_lua_dump :: LuaState -> FunPtr LuaWriter -> Ptr () -> IO ()` | `LUA_API int (lua_dump) (lua_State *L, lua_Writer writer, void *data);` (HsLua/src/lua.h:207) | all | **FIXED** | fixed through `type LuaWriter`: was `LuaState -> Ptr CChar -> CInt -> Ptr () -> IO CInt`, now `LuaState -> Ptr CChar -> CSize -> Ptr () -> IO CInt`; C returns `int`, Haskell `IO ()`: the result is ignored, which is ABI-safe; latent (not used by FreeArc) |
| 190 | 357 | `import ccall "lua.h lua_yield" c_lua_yield :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_yield) (lua_State *L, int nresults);` (HsLua/src/lua.h:213) | all | OK |  |
| 191 | 358 | `import ccall "lua.h lua_resume" c_lua_resume :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_resume) (lua_State *L, int narg);` (HsLua/src/lua.h:214) | all | OK |  |
| 192 | 359 | `import ccall "lua.h lua_status" c_lua_status :: LuaState -> IO CInt` | `LUA_API int (lua_status) (lua_State *L);` (HsLua/src/lua.h:215) | all | OK |  |
| 193 | 361 | `import ccall "lua.h lua_gc" c_lua_gc :: LuaState -> CInt -> CInt -> IO CInt` | `LUA_API int (lua_gc) (lua_State *L, int what, int data);` (HsLua/src/lua.h:230) | all | OK |  |
| 194 | 363 | `import ccall "lua.h lua_error" c_lua_error :: LuaState -> IO CInt` | `LUA_API int (lua_error) (lua_State *L);` (HsLua/src/lua.h:237) | all | OK |  |
| 195 | 365 | `import ccall "lua.h lua_next" c_lua_next :: LuaState -> CInt -> IO CInt` | `LUA_API int (lua_next) (lua_State *L, int idx);` (HsLua/src/lua.h:239) | all | OK |  |
| 196 | 367 | `import ccall "lua.h lua_concat" c_lua_concat :: LuaState -> CInt -> IO ()` | `LUA_API void (lua_concat) (lua_State *L, int n);` (HsLua/src/lua.h:241) | all | OK |  |
| 197 | 369 | `import ccall "lualib.h luaL_openlibs" c_luaL_openlibs :: LuaState -> IO ()` | `LUALIB_API void (luaL_openlibs) (lua_State *L);` (HsLua/src/lualib.h:44) | all | OK |  |
| 198 | 370 | `import ccall "lauxlib.h luaL_newstate" c_luaL_newstate :: IO LuaState` | `LUALIB_API lua_State *(luaL_newstate) (void);` (HsLua/src/lauxlib.h:82) | all | OK |  |
| 199 | 371 | `import ccall "lauxlib.h luaL_newmetatable" c_luaL_newmetatable :: LuaState -> Ptr CChar -> IO CInt` | `LUALIB_API int (luaL_newmetatable) (lua_State *L, const char *tname);` (HsLua/src/lauxlib.h:65) | all | OK |  |
| 200 | 372 | `import ccall "lauxlib.h luaL_argerror" c_luaL_argerror :: LuaState -> CInt -> Ptr CChar -> IO CInt` | `LUALIB_API int (luaL_argerror) (lua_State *L, int numarg, const char *extramsg);` (HsLua/src/lauxlib.h:49) | all | OK |  |
| 201 | 374 | `import ccall "ntrljmp.h lua_neutralize_longjmp" c_lua_neutralize_longjmp :: LuaState -> IO CInt` | `LUAI_FUNC int lua_neutralize_longjmp(lua_State *state);` (HsLua/src/ntrljmp.h:17) | all | OK |  |
| 202 | 375 | `import ccall "ntrljmp.h &lua_neutralize_longjmp" c_lua_neutralize_longjmp_addr :: FunPtr (LuaState -> IO CInt)` | `LUAI_FUNC int lua_neutralize_longjmp(lua_State *state);` (HsLua/src/ntrljmp.h:17) | all | OK | address of the C function (`&` import) |
| 203 | 470 | `export ccall "hslua_alloc" hslua_alloc :: Ptr () -> Ptr () -> CInt -> CInt -> IO (Ptr ())` | `typedef void * (*lua_Alloc) (void *ud, void *ptr, size_t osize, size_t nsize);` (HsLua/src/lua.h:66) | comment | N/A (commented) | inside the `{- ... -}` block at Lua.hs:464-486; if re-enabled, sizes must be CSize (the LuaAlloc synonym already is) |
| 204 | 471 | `import ccall "&hslua_alloc" hslua_alloc_addr :: FunPtr LuaAlloc` | `typedef void * (*lua_Alloc) (void *ud, void *ptr, size_t osize, size_t nsize);` (HsLua/src/lua.h:66) | comment | N/A (commented) | inside the `{- ... -}` block at Lua.hs:464-486; if re-enabled, sizes must be CSize (the LuaAlloc synonym already is) |
| 205 | 568 | `import ccall "wrapper" mkStringWriter :: LuaWriter -> IO (FunPtr LuaWriter)` | `typedef int (*lua_Writer) (lua_State *L, const void* p, size_t sz, void* ud);` (HsLua/src/lua.h:60) | all | **FIXED** | fixed through `type LuaWriter`: was `LuaState -> Ptr CChar -> CInt -> Ptr () -> IO CInt`, now `LuaState -> Ptr CChar -> CSize -> Ptr () -> IO CInt`; latent (not used by FreeArc) |
| 206 | 645 | `import ccall "wrapper" mkStringReader :: LuaReader -> IO (FunPtr LuaReader)` | `typedef const char * (*lua_Reader) (lua_State *L, void *ud, size_t *sz);` (HsLua/src/lua.h:58) | all | **FIXED** | fixed through `type LuaReader`: was `Ptr () -> Ptr () -> Ptr CInt -> IO (Ptr CChar)`, now `Ptr () -> Ptr () -> Ptr CSize -> IO (Ptr CChar)`; the `size_t *size` out-parameter is the root cause of the Lua "attempt to call a nil value" error (section 2.2) |
| 207 | 996 | `import ccall "wrapper" mkWrapper :: LuaCFunction -> IO (FunPtr LuaCFunction)` | `typedef int (*lua_CFunction) (lua_State *L);` (HsLua/src/lua.h:52) | all | OK | Haskell function used as a lua_CFunction |
| 208 | 1078 | `export ccall hsmethod__gc :: LuaState -> IO CInt` | `typedef int (*lua_CFunction) (lua_State *L);` (HsLua/src/lua.h:52) | all | OK | Haskell function used as a lua_CFunction |
| 209 | 1079 | `import ccall "&hsmethod__gc" hsmethod__gc_addr :: FunPtr LuaCFunction` | `typedef int (*lua_CFunction) (lua_State *L);` (HsLua/src/lua.h:52) | all | OK | address of the Haskell export (`&` import), used as a lua_CFunction |
| 210 | 1081 | `export ccall hsmethod__call :: LuaState -> IO CInt` | `extern int hsmethod__call( lua_State *state );` (HsLua/src/ntrljmp.c:16) | all | OK | Haskell function used as a lua_CFunction; declared in C as `extern` and called from C |
| 211 | 1082 | `import ccall "&hsmethod__call" hsmethod__call_addr :: FunPtr LuaCFunction` | `extern int hsmethod__call( lua_State *state );` (HsLua/src/ntrljmp.c:16) | all | OK | address of the Haskell export (`&` import), used as a lua_CFunction |

### Compression/CompressionLib.hs

42 declarations: 29 FIXED, 5 OK, 8 N/A. Rows 212-253 are in the `#else` branch of `#ifdef FREEARC_CELS`, i.e. the normal build. CMethod = CString, VoidPtr = Ptr (); MemSize is `size_t` in C (Compression/Common.h:109) but stays `type MemSize = CUInt` on the Haskell side (Compression/CompressionLib.hs:382), converted at the boundary.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 212 | 214 | `import ccall threadsafe "Compression.h Compress" c_compress :: CMethod -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO CInt` | `int Compress (char *method, CALLBACK_FUNC *callback, void *auxdata);` (Compression/Compression.h:351) | all/non-CELS | **FIXED** | was: `c_compress :: CMethod -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int`; C `int` result was read as a 64-bit Int, so negative error codes arrived as large positive numbers (-9 as 4294967287, which defeated the checks at ArcvProcessExtract.hs:265 and ArcvProcessExtract.hs:274) |
| 213 | 218 | `import ccall threadsafe "Compression.h Decompress" c_decompress :: CMethod -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO CInt` | `int Decompress (char *method, CALLBACK_FUNC *callback, void *auxdata);` (Compression/Compression.h:341) | all/non-CELS | **FIXED** | was: `c_decompress :: CMethod -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int`; C `int` result was read as a 64-bit Int, so negative error codes arrived as large positive numbers (-9 as 4294967287, which defeated the checks at ArcvProcessExtract.hs:265 and ArcvProcessExtract.hs:274) |
| 214 | 222 | `import ccall threadsafe "Compression.h CompressWithHeader" c_CompressWithHeader :: CMethod -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO CInt` | `int CompressWithHeader (char *method, CALLBACK_FUNC *callback, void *auxdata);` (Compression/Compression.h:353) | all/non-CELS | **FIXED** | was: `c_CompressWithHeader :: CMethod -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int`; C `int` result was read as a 64-bit Int, so negative error codes arrived as large positive numbers (-9 as 4294967287, which defeated the checks at ArcvProcessExtract.hs:265 and ArcvProcessExtract.hs:274) |
| 215 | 226 | `import ccall threadsafe "Compression.h DecompressWithHeader" c_DecompressWithHeader :: FunPtr CALLBACK_FUNC -> VoidPtr -> IO CInt` | `int DecompressWithHeader (CALLBACK_FUNC *callback, void *auxdata);` (Compression/Compression.h:343) | all/non-CELS | **FIXED** | was: `c_DecompressWithHeader :: FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int`; C `int` result was read as a 64-bit Int, so negative error codes arrived as large positive numbers (-9 as 4294967287, which defeated the checks at ArcvProcessExtract.hs:265 and ArcvProcessExtract.hs:274) |
| 216 | 235 | `import ccall threadsafe "Compression.h CompressMem" c_CompressMem :: CMethod -> Ptr CChar -> CInt -> Ptr CChar -> CInt -> IO CInt` | `int CompressMem (char *method, void *input, int inputSize, void *output, int outputSize);` (Compression/Compression.h:356) | all/non-CELS | **FIXED** | was: `c_CompressMem :: CMethod -> Ptr CChar -> Int -> Ptr CChar -> Int -> IO Int`; C `int` result (output size or negative error code) was read as a 64-bit Int, so an error code became a huge positive size (e.g. `decompressMem` at ArhiveStructure.hs:402); `int` size arguments |
| 217 | 239 | `import ccall threadsafe "Compression.h DecompressMem" c_DecompressMem :: CMethod -> Ptr CChar -> CInt -> Ptr CChar -> CInt -> IO CInt` | `int DecompressMem (char *method, void *input, int inputSize, void *output, int outputSize);` (Compression/Compression.h:346) | all/non-CELS | **FIXED** | was: `c_DecompressMem :: CMethod -> Ptr CChar -> Int -> Ptr CChar -> Int -> IO Int`; C `int` result (output size or negative error code) was read as a 64-bit Int, so an error code became a huge positive size (e.g. `decompressMem` at ArhiveStructure.hs:402); `int` size arguments |
| 218 | 243 | `import ccall threadsafe "Compression.h CompressMemWithHeader" c_CompressMemWithHeader :: CMethod -> Ptr CChar -> CInt -> Ptr CChar -> CInt -> IO CInt` | `int CompressMemWithHeader (char *method, void *input, int inputSize, void *output, int outputSize);` (Compression/Compression.h:357) | all/non-CELS | **FIXED** | was: `c_CompressMemWithHeader :: CMethod -> Ptr CChar -> Int -> Ptr CChar -> Int -> IO Int`; C `int` result (output size or negative error code) was read as a 64-bit Int, so an error code became a huge positive size (e.g. `decompressMem` at ArhiveStructure.hs:402); `int` size arguments |
| 219 | 247 | `import ccall threadsafe "Compression.h DecompressMemWithHeader" c_DecompressMemWithHeader :: Ptr CChar -> CInt -> Ptr CChar -> CInt -> IO CInt` | `int DecompressMemWithHeader (void *input, int inputSize, void *output, int outputSize);` (Compression/Compression.h:347) | all/non-CELS | **FIXED** | was: `c_DecompressMemWithHeader :: Ptr CChar -> Int -> Ptr CChar -> Int -> IO Int`; C `int` result (output size or negative error code) was read as a 64-bit Int, so an error code became a huge positive size (e.g. `decompressMem` at ArhiveStructure.hs:402); `int` size arguments |
| 220 | 256 | `import ccall unsafe "Compression.h GetCompressionThreads" c_GetCompressionThreads :: IO CInt` | `int __cdecl GetCompressionThreads (void);` (Compression/Compression.h:300) | all/non-CELS | **FIXED** | was: `getCompressionThreads :: IO Int`; renamed `c_*`; Int wrappers keep the public names |
| 221 | 258 | `import ccall unsafe "Compression.h SetCompressionThreads" c_SetCompressionThreads :: CInt -> IO ()` | `void __cdecl SetCompressionThreads (int threads);` (Compression/Compression.h:301) | all/non-CELS | **FIXED** | was: `setCompressionThreads :: Int -> IO ()`; renamed `c_*`; Int wrappers keep the public names |
| 222 | 269 | `import ccall unsafe "Compression.h Set_debug_mode" c_Set_debug_mode :: CInt -> IO ()` | `void __cdecl Set_debug_mode (int n);` (Compression/Compression.h:315) | all/non-CELS | **FIXED** | was: `setDebugMode :: Int -> IO ()`; renamed `c_*`; Int wrappers keep the public names |
| 223 | 276 | `import ccall unsafe "Compression.h ClearExternalCompressorsTable" clearExternalCompressorsTable :: IO ()` | `void ClearExternalCompressorsTable (void);` (Compression/Compression.h:468) | all/non-CELS | OK |  |
| 224 | 280 | `import ccall unsafe "External/C_External.h AddExternalCompressor" c_AddExternalCompressor :: CString -> IO CInt` | `int AddExternalCompressor (char *params);` (Compression/External/C_External.h:5) | all/non-CELS | **FIXED** | was: `c_AddExternalCompressor :: CString -> IO Int`; `int` result; `addExternalCompressor :: String -> IO Int` wrapper |
| 225 | 284 | `import ccall unsafe "Compression.h CanonizeCompressionMethod" c_CanonizeCompressionMethod :: CMethod -> CMethod -> CInt -> IO CInt` | `int CanonizeCompressionMethod (char *in_method, char *out_method, int purify);` (Compression/Compression.h:383) | all/non-CELS | **FIXED** | was: `c_CanonizeCompressionMethod :: CMethod -> CMethod -> Int -> IO Int`; `int` argument and result |
| 226 | 287 | `import ccall unsafe "Compression.h CompressionService" c_CompressionService :: CMethod -> CString -> CInt -> VoidPtr -> FunPtr CALLBACK_FUNC -> IO CInt` | `int CompressionService (char *method, char *what, DEFAULT(int param,0), DEFAULT(void *data,NULL), DEFAULT(CALLBACK_FUNC *callback,NULL));` (Compression/Compression.h:292) | all/non-CELS | OK | already used CInt |
| 227 | 290 | `import ccall unsafe "Compression.h compressionLib_cleanup" compressionLib_cleanup :: IO ()` | `void compressionLib_cleanup (void);` (Compression/Compression.h:331) | all/non-CELS | OK |  |
| 228 | 295 | `import ccall unsafe "Compression.h GetCompressionMem" c_GetCompressionMem :: CMethod -> IO CSize` | `MemSize GetCompressionMem (char *method);` (Compression/Compression.h:359) | all/non-CELS | **FIXED** | was: `c_GetCompressionMem :: CMethod -> IO MemSize`; MemSize = size_t (Compression/Common.h:109) was read as CUInt (truncated, 4 GiB -> 0 = aUNLIMITED_MEMORY, Compression/CompressionLib.hs:385); now CSize, saturated by fromCMemSize at maxBound::CUInt = MEMSIZE_MAX (Compression/Common.h:111) |
| 229 | 296 | `import ccall unsafe "Compression.h GetDecompressionMem" c_GetDecompressionMem :: CMethod -> IO CSize` | `MemSize GetDecompressionMem (char *method);` (Compression/Compression.h:377) | all/non-CELS | **FIXED** | was: `c_GetDecompressionMem :: CMethod -> IO MemSize`; MemSize = size_t (Compression/Common.h:109) was read as CUInt (truncated, 4 GiB -> 0 = aUNLIMITED_MEMORY, Compression/CompressionLib.hs:385); now CSize, saturated by fromCMemSize at maxBound::CUInt = MEMSIZE_MAX (Compression/Common.h:111) |
| 230 | 297 | `import ccall unsafe "Compression.h GetMinCompressionMem" c_GetMinCompressionMem :: CMethod -> IO CSize` | `MemSize GetMinCompressionMem (char *method);` (Compression/Compression.h:360) | all/non-CELS | **FIXED** | was: `c_GetMinCompressionMem :: CMethod -> IO MemSize`; MemSize = size_t (Compression/Common.h:109) was read as CUInt (truncated, 4 GiB -> 0 = aUNLIMITED_MEMORY, Compression/CompressionLib.hs:385); now CSize, saturated by fromCMemSize at maxBound::CUInt = MEMSIZE_MAX (Compression/Common.h:111) |
| 231 | 298 | `import ccall unsafe "Compression.h GetMinDecompressionMem" c_GetMinDecompressionMem :: CMethod -> IO CSize` | `MemSize GetMinDecompressionMem (char *method);` (Compression/Compression.h:361) | all/non-CELS | **FIXED** | was: `c_GetMinDecompressionMem :: CMethod -> IO MemSize`; MemSize = size_t (Compression/Common.h:109) was read as CUInt (truncated, 4 GiB -> 0 = aUNLIMITED_MEMORY, Compression/CompressionLib.hs:385); now CSize, saturated by fromCMemSize at maxBound::CUInt = MEMSIZE_MAX (Compression/Common.h:111) |
| 232 | 299 | `import ccall unsafe "Compression.h GetDictionary" c_GetDictionary :: CMethod -> IO CSize` | `MemSize GetDictionary (char *method);` (Compression/Compression.h:375) | all/non-CELS | **FIXED** | was: `c_GetDictionary :: CMethod -> IO MemSize`; MemSize = size_t (Compression/Common.h:109) was read as CUInt (truncated, 4 GiB -> 0 = aUNLIMITED_MEMORY, Compression/CompressionLib.hs:385); now CSize, saturated by fromCMemSize at maxBound::CUInt = MEMSIZE_MAX (Compression/Common.h:111) |
| 233 | 300 | `import ccall unsafe "Compression.h GetBlockSize" c_GetBlockSize :: CMethod -> IO CSize` | `MemSize GetBlockSize (char *method);` (Compression/Compression.h:376) | all/non-CELS | **FIXED** | was: `c_GetBlockSize :: CMethod -> IO MemSize`; MemSize = size_t (Compression/Common.h:109) was read as CUInt (truncated, 4 GiB -> 0 = aUNLIMITED_MEMORY, Compression/CompressionLib.hs:385); now CSize, saturated by fromCMemSize at maxBound::CUInt = MEMSIZE_MAX (Compression/Common.h:111) |
| 234 | 303 | `import ccall unsafe "Compression.h SetCompressionMem" c_SetCompressionMem :: CMethod -> CSize -> CMethod -> IO CInt` | `int SetCompressionMem (char *in_method, MemSize mem, char *out_method);` (Compression/Compression.h:364) | all/non-CELS | **FIXED** | was: `c_SetCompressionMem :: CMethod -> MemSize -> CMethod -> IO Int`; `MemSize` (size_t) argument via toCMemSize; the `int` result is now CInt |
| 235 | 304 | `import ccall unsafe "Compression.h SetDecompressionMem" c_SetDecompressionMem :: CMethod -> CSize -> CMethod -> IO CInt` | `int SetDecompressionMem (char *in_method, MemSize mem, char *out_method);` (Compression/Compression.h:378) | all/non-CELS | **FIXED** | was: `c_SetDecompressionMem :: CMethod -> MemSize -> CMethod -> IO Int`; `MemSize` (size_t) argument via toCMemSize; the `int` result is now CInt |
| 236 | 305 | `import ccall unsafe "Compression.h SetMinDecompressionMem" c_SetMinDecompressionMem :: CMethod -> CSize -> CMethod -> IO CInt` | `int SetMinDecompressionMem (char *in_method, MemSize mem, char *out_method);` (Compression/Compression.h:365) | all/non-CELS | **FIXED** | was: `c_SetMinDecompressionMem :: CMethod -> MemSize -> CMethod -> IO Int`; `MemSize` (size_t) argument via toCMemSize; the `int` result is now CInt |
| 237 | 306 | `import ccall unsafe "Compression.h SetDictionary" c_SetDictionary :: CMethod -> CSize -> CMethod -> IO CInt` | `int SetDictionary (char *in_method, MemSize dict, char *out_method);` (Compression/Compression.h:366) | all/non-CELS | **FIXED** | was: `c_SetDictionary :: CMethod -> MemSize -> CMethod -> IO Int`; `MemSize` (size_t) argument via toCMemSize; the `int` result is now CInt |
| 238 | 307 | `import ccall unsafe "Compression.h SetBlockSize" c_SetBlockSize :: CMethod -> CSize -> CMethod -> IO CInt` | `int SetBlockSize (char *in_method, MemSize bs, char *out_method);` (Compression/Compression.h:367) | all/non-CELS | **FIXED** | was: `c_SetBlockSize :: CMethod -> MemSize -> CMethod -> IO Int`; `MemSize` (size_t) argument via toCMemSize; the `int` result is now CInt |
| 239 | 310 | `import ccall unsafe "Compression.h LimitCompressionMem" c_LimitCompressionMem :: CMethod -> CSize -> CMethod -> IO CInt` | `int LimitCompressionMem (char *in_method, MemSize mem, char *out_method);` (Compression/Compression.h:370) | all/non-CELS | **FIXED** | was: `c_LimitCompressionMem :: CMethod -> MemSize -> CMethod -> IO Int`; `MemSize` (size_t) argument via toCMemSize; the `int` result is now CInt |
| 240 | 311 | `import ccall unsafe "Compression.h LimitDecompressionMem" c_LimitDecompressionMem :: CMethod -> CSize -> CMethod -> IO CInt` | `int LimitDecompressionMem (char *in_method, MemSize mem, char *out_method);` (Compression/Compression.h:379) | all/non-CELS | **FIXED** | was: `c_LimitDecompressionMem :: CMethod -> MemSize -> CMethod -> IO Int`; `MemSize` (size_t) argument via toCMemSize; the `int` result is now CInt |
| 241 | 312 | `import ccall unsafe "Compression.h LimitMinDecompressionMem" c_LimitMinDecompressionMem :: CMethod -> CSize -> CMethod -> IO CInt` | `int LimitMinDecompressionMem (char *in_method, MemSize mem, char *out_method);` (Compression/Compression.h:371) | all/non-CELS | **FIXED** | was: `c_LimitMinDecompressionMem :: CMethod -> MemSize -> CMethod -> IO Int`; `MemSize` (size_t) argument via toCMemSize; the `int` result is now CInt |
| 242 | 313 | `import ccall unsafe "Compression.h LimitDictionary" c_LimitDictionary :: CMethod -> CSize -> CMethod -> IO CInt` | `int LimitDictionary (char *in_method, MemSize dict, char *out_method);` (Compression/Compression.h:372) | all/non-CELS | **FIXED** | was: `c_LimitDictionary :: CMethod -> MemSize -> CMethod -> IO Int`; `MemSize` (size_t) argument via toCMemSize; the `int` result is now CInt |
| 243 | 314 | `import ccall unsafe "Compression.h LimitBlockSize" c_LimitBlockSize :: CMethod -> CSize -> CMethod -> IO CInt` | `int LimitBlockSize (char *in_method, MemSize bs, char *out_method);` (Compression/Compression.h:373) | all/non-CELS | **FIXED** | was: `c_LimitBlockSize :: CMethod -> MemSize -> CMethod -> IO Int`; `MemSize` (size_t) argument via toCMemSize; the `int` result is now CInt |
| 244 | 323 | `import ccall threadsafe "PPMD/C_PPMD.h ppmd_compress" ppmd_compress :: Int -> Int -> Int -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int` | — (`ppmd_compress` no longer exists; `int ppmd_compress2 (int ENCODE, int order, MemSize mem, int MRMethod, MemSize chunk, CALLBACK_FUNC *callback, void *auxdata);` (Compression/PPMD/C_PPMD.h:3)) | dead | N/A (dead `#if 0`) | inside `#if 0` |
| 245 | 327 | `import ccall threadsafe "PPMD/C_PPMD.h ppmd_decompress" ppmd_decompress :: Int -> Int -> Int -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int` | — (`ppmd_decompress` no longer exists; `int ppmd_decompress2 (int ENCODE, int order, MemSize mem, int MRMethod, MemSize chunk, CALLBACK_FUNC *callback, void *auxdata);` (Compression/PPMD/C_PPMD.h:4)) | dead | N/A (dead `#if 0`) | inside `#if 0` |
| 246 | 331 | `import ccall threadsafe "LZP/C_LZP.h lzp_compress" lzp_compress :: Int -> Int -> Int -> Int -> Int -> Int -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int` | `int lzp_compress (MemSize BlockSize, int MinCompression, int MinMatchLen, int HashSizeLog, int Barrier, int SmallestLen, CALLBACK_FUNC *callback, void *auxdata);` (Compression/LZP/C_LZP.h:3) | dead | N/A (dead `#if 0`) | inside `#if 0` |
| 247 | 335 | `import ccall threadsafe "LZP/C_LZP.h lzp_decompress" lzp_decompress :: Int -> Int -> Int -> Int -> Int -> Int -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int` | `int lzp_decompress (MemSize BlockSize, int MinCompression, int MinMatchLen, int HashSizeLog, int Barrier, int SmallestLen, CALLBACK_FUNC *callback, void *auxdata);` (Compression/LZP/C_LZP.h:4) | dead | N/A (dead `#if 0`) | inside `#if 0` |
| 248 | 339 | `import ccall threadsafe "LZMA/C_LZMA.h lzma_compress" lzma_compress :: Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int` | — (no prototype anywhere in the C sources) | dead | N/A (dead `#if 0`) | inside `#if 0` |
| 249 | 343 | `import ccall threadsafe "LZMA/C_LZMA.h lzma_decompress" lzma_decompress :: Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int` | — (no prototype anywhere in the C sources) | dead | N/A (dead `#if 0`) | inside `#if 0` |
| 250 | 347 | `import ccall threadsafe "GRZip/C_GRZip.h grzip_compress" grzip_compress :: Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int` | — (no prototype anywhere in the C sources) | dead | N/A (dead `#if 0`) | inside `#if 0` |
| 251 | 351 | `import ccall threadsafe "GRZip/C_GRZip.h grzip_decompress" grzip_decompress:: Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> FunPtr CALLBACK_FUNC -> VoidPtr -> IO Int` | — (no prototype anywhere in the C sources) | dead | N/A (dead `#if 0`) | inside `#if 0` |
| 252 | 361 | `import ccall "Compression.h &" compress_all_at_once :: Ptr CInt` | `extern int compress_all_at_once;` (Compression/Compression.h:304) | all/non-CELS | OK | `extern int` variable imported by address |
| 253 | 365 | `import ccall threadsafe "wrapper" mkCALL_BACK :: CALLBACK_FUNC -> IO (FunPtr CALLBACK_FUNC)` | `typedef int CALLBACK_FUNC (const char *what, void *data, int size, void *auxdata);` (Compression/Compression.h:57) | all/non-CELS | OK | "wrapper" for CALLBACK_FUNC; the Haskell synonym `CString -> Ptr CChar -> CInt -> VoidPtr -> IO CInt` (Compression/CompressionLib.hs:364) matches |

### Compression/EncryptionLib.hs

6 declarations: 6 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 254 | 39 | `import ccall unsafe "Compression.h Pbkdf2Hmac" c_Pbkdf2Hmac :: Ptr CChar -> CInt -> Ptr CChar -> CInt -> CInt -> Ptr CChar -> CInt -> IO ()` | `void Pbkdf2Hmac (const BYTE *pwd, int pwdSize, const BYTE *salt, int saltSize, int numIterations, BYTE *key, int keySize);` (Compression/Compression.h:590-591) | all | OK |  |
| 255 | 43 | `import ccall unsafe "Compression.h fortuna_size" prng_size :: CInt` | `int fortuna_size (void);` (Compression/Compression.h:594) | all | OK | pure import of a function whose value is constant during the run |
| 256 | 45 | `import ccall unsafe "Compression.h fortuna_start" prng_start :: Ptr CChar -> IO CInt` | `int fortuna_start(prng_state *prng);` (Compression/_Encryption/headers/tomcrypt_prng.h:147) | all | OK | `prng_state *` passed as Ptr CChar to a buffer of `fortuna_size()` bytes |
| 257 | 47 | `import ccall unsafe "Compression.h fortuna_add_entropy" prng_add_entropy :: Ptr CChar -> CULong -> Ptr CChar -> IO CInt` | `int fortuna_add_entropy(const unsigned char *in, unsigned long inlen, prng_state *prng);` (Compression/_Encryption/headers/tomcrypt_prng.h:148) | all | OK | `unsigned long` = CULong |
| 258 | 49 | `import ccall unsafe "Compression.h fortuna_ready" prng_ready :: Ptr CChar -> IO CInt` | `int fortuna_ready(prng_state *prng);` (Compression/_Encryption/headers/tomcrypt_prng.h:149) | all | OK | `prng_state *` passed as Ptr CChar to a buffer of `fortuna_size()` bytes |
| 259 | 51 | `import ccall unsafe "Compression.h fortuna_read" prng_read :: Ptr CChar -> CULong -> Ptr CChar -> IO CULong` | `unsigned long fortuna_read(unsigned char *out, unsigned long outlen, prng_state *prng);` (Compression/_Encryption/headers/tomcrypt_prng.h:150) | all | OK | `unsigned long` = CULong |

### Compression/HsCELS.hs

7 declarations: 3 FIXED, 4 OK. CELS build only (not part of the Linux or Windows console arc).

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 260 | 142 | `import ccall safe "Compression.h CELS_Call" server :: TABI.C_FUNCTION` | `int CELS_Call (TABI_ELEMENT* params);` (Compression/CELS.h:117) | CELS | OK | TABI function, see row 1 |
| 261 | 147 | `import ccall unsafe "Compression.h GetCompressionThreads" c_GetCompressionThreads :: IO CInt` | `int __cdecl GetCompressionThreads (void);` (Compression/Compression.h:300) | CELS | **FIXED** | was: `getCompressionThreads :: IO Int`; renamed `c_*`; Int wrappers keep the public names |
| 262 | 149 | `import ccall unsafe "Compression.h SetCompressionThreads" c_SetCompressionThreads :: CInt -> IO ()` | `void __cdecl SetCompressionThreads (int threads);` (Compression/Compression.h:301) | CELS | **FIXED** | was: `setCompressionThreads :: Int -> IO ()`; renamed `c_*`; Int wrappers keep the public names |
| 263 | 160 | `import ccall unsafe "Compression.h ClearExternalCompressorsTable" clearExternalCompressorsTable :: IO ()` | `void ClearExternalCompressorsTable (void);` (Compression/Compression.h:468) | CELS | OK |  |
| 264 | 164 | `import ccall unsafe "External/C_External.h AddExternalCompressor" c_AddExternalCompressor :: CString -> IO CInt` | `int AddExternalCompressor (char *params);` (Compression/External/C_External.h:5) | CELS | **FIXED** | was: `c_AddExternalCompressor :: CString -> IO Int`; `int` result; `addExternalCompressor :: String -> IO Int` wrapper |
| 265 | 167 | `import ccall unsafe "Compression.h compressionLib_cleanup" compressionLib_cleanup :: IO ()` | `void compressionLib_cleanup (void);` (Compression/Compression.h:331) | CELS | OK |  |
| 266 | 171 | `import ccall "Compression.h &" compress_all_at_once :: Ptr CInt` | `extern int compress_all_at_once;` (Compression/Compression.h:304) | CELS | OK | `extern int` variable imported by address |

### Compression/_TABI/TABI.hsc

3 declarations: 2 OK, 1 N/A.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 267 | 131 | `import ccall safe "wrapper" mkFUNCTION_WRAPPER :: C_FUNCTION -> IO (FunPtr C_FUNCTION)` | `typedef TABI_RESULT_TYPE TABI_FUNCTION(TABI_ELEMENT*);` (Compression/_TABI/tabi.h:37) | all | OK | TABI function, see row 1 |
| 268 | 133 | `import ccall "dynamic" mkFUNCTION_DYNAMIC :: FunPtr C_FUNCTION -> C_FUNCTION` | `typedef TABI_RESULT_TYPE TABI_FUNCTION(TABI_ELEMENT*);` (Compression/_TABI/tabi.h:37) | all | OK | TABI function, see row 1 |
| 269 | 165 | `--foreign import ccall safe "tabi_dump" -- dump_n :: Ptr ELEMENT -> Int -> IO ()` | `void tabi_dump(TABI_ELEMENT *params, int n=0)` (Compression/CELS.cpp:165) | comment | N/A (commented) | commented out (the C function also has an `int n` parameter) |

### Compression/_TABI/Examples/hs-example.hs

1 declaration: 1 OK.

| # | line | Haskell declaration | C prototype (file:line) | scope | verdict | note |
|---|---|---|---|---|---|---|
| 270 | 11 | `import ccall safe "" server :: TABI.C_FUNCTION` | `int server (TABI_ELEMENT* params)` (Compression/_TABI/Examples/cpp-server.cpp:7) | example | OK | TABI function, see row 1 |

## 4. Other 64-bit issues found and fixed

1. **File times in the archive directory**: see section 2.4. This is the only on-disk format issue found; the fix restores the original 4-byte layout.
2. **TABI `Bool`**: `TABI_VALUE.bool_value` is a C `long` (Compression/_TABI/tabi.h:22), and the C getter reads a `long` (Compression/_TABI/tabi.h:80).
   - `instance Value Bool` (Compression/_TABI/TABI.hsc:39) poked and peeked it as Int32.
   - On LP64 the upper 4 bytes were left as garbage, so a Haskell `False` could read as true in C.
   - It now uses `Ptr CLong`. Windows is unchanged, since `long` is 32-bit there.
3. **MemSize at the C boundary**: `type MemSize = CUInt` stays as it is for the rest of the Haskell code (Compression/CompressionLib.hs:382).
   - CompressionLib converts at the FFI boundary with `toCMemSize` (Compression/CompressionLib.hs:388) and `fromCMemSize` (Compression/CompressionLib.hs:392).
   - `fromCMemSize` saturates at `maxBound::CUInt`, which equals the C `MEMSIZE_MAX = UINT_MAX` (Compression/Common.h:111), instead of wrapping around.
4. **`int` -> CInt** (and `unsigned` -> CUInt) in 33 imports, 30 of them in the Linux build (section 2.1), with Int wrappers that keep the public API.
5. **`pthread_self`**: `stdcall` -> `ccall` and `IO Int` -> `IO CULong`.
6. **`UpdateCRC`**: the `size_t` length was passed as CUInt.
7. **HsLua `size_t`**: see section 2.2.

## 5. Checked and OK (no change needed)

- **`stdcall`**: every `stdcall` import is Windows-only (10 declarations: Charsets.hs:85, Charsets.hs:88, Charsets.hs:292, Charsets.hs:295, Charsets.hs:298, Charsets.hs:301, Files.hs:205, Files.hs:339, Files.hs:396, Files.hs:466). On Unix everything is `ccall`.
- **Archive serialisation** (ByteStream.hs, ArhiveStructure.hs, ArhiveDirectory.hs, the footer and ArcRecover):
  - The signature and version are Word32 (ArhiveStructure.hs:36, Options.hs:345).
  - Sizes, positions and counts use the variable-length Integer encoding.
  - CRCs are CUInt (e.g. ArhiveStructure.hs:69).
  - No `Int`, `CLong` or `CTime` value reaches the archive except the file times fixed above.
- **CRC and hash code**: CRC arithmetic is done on CUInt (`aINIT_CRC = 0xffffffff :: CRC`). No reliance on 32-bit `Int` overflow, no `.&. 0xFFFFFFFF` masks on Int, and no `sizeOf (undefined::Int)` in on-disk layouts.
- **Compression callback**: the `peek`s of C-supplied data use `Ptr Int64` (`int64`) and `Ptr CDouble` (`double`), e.g. ArcvProcessExtract.hs:197 and ArcvProcessExtract.hs:238.
- **Encryption**: the PRNG state is allocated with `fortuna_size()`; `unsigned long` lengths are CULong; Pbkdf2Hmac sizes are CInt.
- **TABI marshalling** (Compression/_TABI/TABI.hsc):
  - Int, Integer, CUInt, Int32, Word32, Int64 and Word64 are poked as Int64 into `long long int_number`.
  - Double goes through CDouble; strings, pointers and functions are pointer-sized.
  - The element stride is `#{size TABI_ELEMENT}`.
  - `C_FUNCTION = Ptr ELEMENT -> IO CInt` matches `typedef int TABI_RESULT_TYPE`.
- **Win32Files.hs**: struct sizes and fields come from the C accessors (`__w_find_sizeof`, `__w_stat_*`), not hard-coded offsets.
- **Unix `stat`**: done through `System.Posix.Internals` (`sizeof_stat`, `st_mode`, `st_size`, `st_mtime`), so the layout comes from GHC's own C shims.
- **Size clipping**: `clipToMaxInt`/`clipToMaxMemSize` clip Integer sizes to the Haskell type's bounds and need no change.
- **`c_CompressionService`** already used CInt.

## 6. Suspected but not confirmed

1. **`-mppmd` segfault**: suspected to be in the C++ PPMd structures; confirmed and fixed later by the PPMd port (`669d2f9`). No Haskell declaration is involved: `ppmd_compress`/`ppmd_decompress` are only in `#if 0`, and PPMD is reached through `Compress`/`Decompress`.
2. **C++ 64-bit risks** seen while reading prototypes, not verified:
   - pointer differences and `size_t` values stored in `int`
   - `MemSize` is `size_t` but `MEMSIZE_MAX` is `UINT_MAX` (Compression/Common.h:109, Compression/Common.h:111), so memory sizes of 4 GiB or more cannot be expressed end to end
   - `GetMaxBlockToAlloc` returns `unsigned` (Environment.h:13)
   - any `long` used in C-side on-disk structures (8 bytes on LP64) would change the format; worth a grep on the C side
3. **Win64** (not a current target): Win32Files.hs and Charsets.hs would need CInt/CUInt/CIntPtr instead of Int/Bool results, plus a check of the `time_t` width.
4. **GUI on Linux**: `GuiGetFileType` (FileManUtils.hs) is implemented only under FREEARC_WIN (GuiEnvironment.cpp:103). A Linux GUI build would need a stub, and the import passes CWString while TCHAR is `char` on Unix.
5. **7-Zip interface** (Arhive7zLib.hs <-> Client7z.cpp): audited statically only, not exercised at runtime.
6. **`hslua_alloc`** (commented out, HsLua/src/Scripting/Lua.hs:464-486) still uses CInt sizes. It must use CSize if re-enabled.
7. **Pre-existing CELS-only compile errors** (not 64-bit related):
   - ArcvProcessExtract.hs:179 uses `TABI.dump`, but TABI.hsc comments out its export and definition (Compression/_TABI/TABI.hsc:8, Compression/_TABI/TABI.hsc:164).
   - Cmdline.hs:343 uses `CompressionLib.setDebugMode`, which HsCELS.hs does not define.
8. **Archives written by a 64-bit build without the FileTime fix** have 8-byte times. Neither the fixed build nor any 32-bit FreeArc/unarc can read them. No released FreeArc version writes them; only test archives made during the port did.

## 7. C-side changes and suggested verification

**No C changes are required by this audit** (NEEDS-C-CHANGE = 0). The Unix stub of `Taskbar_SetWindowProgressValue` (Compression/Common.h:1045, added in `669d2f9`) must stay, because UIBase.hs imports it unconditionally.

Suggested tests:
1. **Archive format**: create archives with the 64-bit build and list/extract them with a 32-bit or Windows FreeArc and with unarc, and the other way round. Compare file dates. Also read an old 32-bit archive with the 64-bit build.
2. **2038 clamp**: a file with an mtime after 2038 should be stored as 2038-01-19 03:14:07 UTC.
3. **Methods**: `-mppmd` after the PPMD port, then the `-m1`..`-m5`/`-mx` matrix on text-heavy input.
4. **Lua**: put an `arc.test.lua` containing `onCommandStart(function(p) print("lua ok") end)` into `~/.FreeArc/` or `/etc/FreeArc/` (the Unix `configFilePlaces`) and run any command; it should print `lua ok` and no "attempt to call a nil value".
5. **7-Zip**: `arc l x.7z` and `arc x x.7z`.
6. **Large memory**: `-lc`/`-ld` of 4gb or more, to exercise `fromCMemSize` saturation.

Tests 1-3 were run in the final verification (see the report): byte comparison and cross-reading against the 32-bit reference, the timestamp checks in smoke-all.sh including dates after 2038, and the method matrix. Tests 4-6 were not run as separate tests; 7-Zip archives need a separately installed `7z.so` (report §8).
