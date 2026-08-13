# Porting FreeArc to Modern Systems (GCC 13 / C++14+)

This document captures the key technical findings, compiler error resolutions, and architectural changes required to compile FreeArc's optimized C++ core (`unarc` and the compression libraries) on modern operating systems (Ubuntu 24.04, Debian 12+) using contemporary compilers (GCC 13/14).

---

## 1. Build System Modernization

### Legacy Issue:
The original codebase relied on platform-specific Makefile scripts (`unix-common.mak` and nested `makefile`s) that hardcoded ancient 32-bit x86 target flags (`-march=i486 -mtune=pentiumpro`). These caused compilation failures on modern 64-bit systems.

### Modern Resolution:
Replaced the entire legacy build hierarchy with a modern, clean, unified `CMakeLists.txt` in the root of the project.
*   Enforces `CMAKE_CXX_STANDARD 14`.
*   Includes global modern definitions (`FREEARC_UNIX`, `_FILE_OFFSET_BITS=64`, etc.).
*   Automatically resolves header paths (`Compression/`, `7zip/CPP/myWindows`, `Compression/_Encryption/headers`).
*   Compiles `unarc` as a single unified target containing the core app logic, all compression filters, and the encryption subsystems.

---

## 2. Insecure / Removed APIs (`gets`)

### Legacy Issue:
In `Unarc/CUI.h`, the program used `gets()` to capture user input for password and overwrite confirmations:
```cpp
char answer[256]; gets (answer);
```
`gets()` was deprecated in C++11 and completely removed in C++14/17 because it does not bounds-check input, leading to buffer overflow vulnerabilities. Modern GCC compilers throw a hard error on finding `gets()`.

### Modern Resolution:
Refactored `Unarc/CUI.h` to use standard, safe `fgets()` bounded to the buffer size:
```cpp
char answer[256]; fgets(answer, sizeof(answer), stdin);
```

---

## 3. Inline Assembly & Architecture Restrictions

### Legacy Issue:
The bundled encryption library (`libtomcrypt` inside `Compression/_Encryption/`) compiled with generic inline assembly routines. On modern 64-bit G++ compilers, legacy x86 assembly instructions (such as `rorl` in `tomcrypt_macros.h`) fail constraint checks and trigger compilation errors:
```
error: impossible constraint in 'asm'
```

### Modern Resolution:
Passed `LTC_NO_ASM` as a global compiler definition. This tells `libtomcrypt` to bypass raw inline assembly blocks in favor of standard, optimized C bitwise shifting, which modern compilers (GCC 13+) can automatically inline and vectorize anyway.

---

## 4. Single-Translation-Unit Duplications

### Legacy Issue:
In FreeArc's encryption layer, the primary implementation file `Compression/_Encryption/C_Encryption.cpp` uses inline includes to pull in all other cipher/hash modules (`#include "ciphers/blowfish.c"`, etc.) directly into a single translation unit.
If the build system compiles those `.c` files individually as separate targets, the linker will throw `multiple definition of ...` errors during linking.

### Modern Resolution:
Configured the `CMakeLists.txt` so that only `C_Encryption.cpp` is compiled. All dependent files (such as `aes.c`, `blowfish.c`, `twofish.c`, `sha512.c`) are treated as headers/inline units and are bypassed in the global file lists, avoiding linker symbol collisions.

---

## 5. Missing / Incomplete Header Guards

### Legacy Issue:
*   Some third-party files (like `aes_tab.c`) do not include their master configuration headers, causing missing type definitions (such as `ulong32`).
*   Some cipher-specific configurations (`tomcrypt_custom.h`) enabled tables like `LTC_TWOFISH_TABLES` and `LTC_SHA384` whose underlying C implementations (`twofish_tab.c` and `sha384.c`) are not present in the code distribution.

### Modern Resolution:
*   Prepended `#include "tomcrypt.h"` to `aes_tab.c`.
*   Commented out `#define LTC_TWOFISH_TABLES` and `#define LTC_SHA384` in `tomcrypt_custom.h` to let the ciphers fall back to runtime-computed states.
